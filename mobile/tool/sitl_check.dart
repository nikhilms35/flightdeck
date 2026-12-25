// End-to-end check of the MAVLink stack against ArduPilot SITL, without a phone.
//
//   arducopter --model + --defaults copter.parm --serial0 udpclient:127.0.0.1:14550 ...
//   dart run tool/sitl_check.dart
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flightdeck_mobile/core/analyzer.dart';
import 'package:flightdeck_mobile/core/dataflash.dart';
import 'package:flightdeck_mobile/core/transport.dart';
import 'package:flightdeck_mobile/core/vehicle.dart';

var failures = 0;
void check(bool ok, String what) {
  stdout.writeln('${ok ? 'PASS' : 'FAIL'}  $what');
  if (!ok) failures++;
}

Future<bool> waitFor(bool Function() cond, Duration timeout) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (cond()) return true;
    await Future.delayed(const Duration(milliseconds: 100));
  }
  return cond();
}

Future<void> main() async {
  final v = Vehicle();
  await v.connect(await UdpTransport.open(localPort: 14550));
  final st = v.state;

  check(await waitFor(() => st.connected, const Duration(seconds: 15)), 'heartbeat received');
  check(v.firmware.key == 'copter', 'firmware detected as ArduCopter (got ${v.firmware.name})');
  stdout.writeln('      mode=${st.mode} target=${v.targetSys}/${v.targetComp}');

  check(await waitFor(() => st.battV > 0, const Duration(seconds: 10)), 'SYS_STATUS battery ${st.battV} V');
  check(await waitFor(() => st.gpsFix >= 3 && st.lat != null, const Duration(seconds: 30)),
      'GPS fix ${st.gpsFix}, ${st.sats} sats, pos ${st.lat}, ${st.lon}');
  check(await waitFor(() => st.rcCount > 0, const Duration(seconds: 10)), 'RC_CHANNELS (${st.rcCount} ch)');
  check(await waitFor(() => st.homeLat != null, const Duration(seconds: 30)), 'home position ${st.homeLat}, ${st.homeLon}');

  // Mode change round trip: ACK and the heartbeat both have to agree.
  var r = await v.setMode('LOITER');
  check(r == 0, 'set LOITER acked (${kMavResult[r] ?? r})');
  check(await waitFor(() => st.mode == 'LOITER', const Duration(seconds: 3)), 'heartbeat shows LOITER (${st.mode})');
  r = await v.setMode('STABILIZE');
  check(r == 0 && await waitFor(() => st.mode == 'STABILIZE', const Duration(seconds: 3)), 'back to STABILIZE');

  // Arm: SITL needs ~20-40 s for the EKF before pre-arm checks pass.
  var armed = false;
  final end = DateTime.now().add(const Duration(seconds: 90));
  while (DateTime.now().isBefore(end)) {
    r = await v.arm(true);
    if (r == 0) {
      armed = true;
      break;
    }
    await Future.delayed(const Duration(seconds: 3));
  }
  check(armed, 'arm accepted');
  check(await waitFor(() => st.armed, const Duration(seconds: 3)), 'heartbeat shows armed');
  r = await v.arm(false);
  check(r == 0 && await waitFor(() => !st.armed, const Duration(seconds: 3)), 'disarm');

  // Full parameter download.
  final sw = Stopwatch()..start();
  await v.fetchParams();
  check(v.paramCount > 500 && v.paramsReceived == v.paramCount,
      'params ${v.paramsReceived}/${v.paramCount} in ${sw.elapsedMilliseconds} ms');
  check(v.params['FRAME_CLASS'] != null, 'FRAME_CLASS = ${v.params['FRAME_CLASS']}');

  // Parameter write with read-back.
  final oldRtl = v.params['RTL_ALT_M'] ?? 15;
  final oldTimer = v.params['BATT_LOW_TIMER'] ?? 10;
  final failed = await v.writeParams({'RTL_ALT_M': 20.0, 'BATT_LOW_TIMER': 7.0});
  check(failed.isEmpty && v.params['RTL_ALT_M'] == 20.0, 'write RTL_ALT_M $oldRtl -> ${v.params['RTL_ALT_M']} (failed: $failed)');
  check(v.params['BATT_LOW_TIMER'] == 7.0, 'write BATT_LOW_TIMER = ${v.params['BATT_LOW_TIMER']}');
  check((await v.writeParams({'BATT_LOW_TIMER': oldTimer})).isEmpty, 'restore BATT_LOW_TIMER');

  // Return to me: take off, fly away, move home to a "phone" ~60 m north-east, RTL, check it lands there.
  final home0 = (st.homeLat!, st.homeLon!);
  final phone = (home0.$1 + 0.0004, home0.$2 + 0.0004);
  check(await v.setMode('GUIDED') == 0, 'GUIDED');
  var armedG = false;
  // GUIDED also needs the EKF to be using GPS, ~40 s after boot, so allow up to a minute.
  for (var i = 0; i < 30 && !armedG; i++) {
    armedG = await v.arm(true) == 0;
    if (!armedG) await Future.delayed(const Duration(seconds: 2));
  }
  check(armedG, 'armed in GUIDED');
  check(await v.command(22, [0, 0, 0, 0, 0, 0, 15]) == 0, 'takeoff to 15 m');
  check(await waitFor(() => st.altRel > 12, const Duration(seconds: 30)), 'climbed (${st.altRel.toStringAsFixed(1)} m)');
  // Fly here: GUIDED goto 40 m north at 15 m.
  final target = (home0.$1 + 0.00036, home0.$2);
  v.guidedGoto(target.$1, target.$2, 15);
  double dist() {
    final dy = (st.lat! - target.$1) * 111320, dx = (st.lon! - target.$2) * 111320 * 0.814;
    return (dx * dx + dy * dy) < 0 ? 0 : math.sqrt(dx * dx + dy * dy);
  }
  check(await waitFor(() => dist() < 3, const Duration(seconds: 40)), 'fly here: reached the point (${dist().toStringAsFixed(1)} m off)');
  final err = await v.returnTo(phone.$1, phone.$2);
  check(err == null, 'returnTo accepted (${err ?? 'ok'})');
  check(await waitFor(() => st.homeLat != null && (st.homeLat! - phone.$1).abs() < 1e-6, const Duration(seconds: 5)),
      'HOME_POSITION moved to phone (${st.homeLat}, ${st.homeLon})');
  check(st.mode == 'RTL', 'mode RTL (${st.mode})');
  check(await waitFor(() => !st.armed, const Duration(seconds: 120)), 'landed and disarmed');
  final d = st.distHome() ?? 999;
  check(d < 3, 'landed ${d.toStringAsFixed(1)} m from the phone spot');

  // Mission write / read round trip.
  final h = (st.homeLat!, st.homeLon!);
  final plan = [
    MissionItem(16, h.$1, h.$2, 0),
    MissionItem(22, 0, 0, 10),
    MissionItem(16, h.$1 + 0.0003, h.$2, 12),
    MissionItem(19, h.$1 + 0.0003, h.$2 + 0.0003, 15, p1: 5),
    MissionItem(16, h.$1, h.$2 + 0.0003, 20),
    MissionItem(20, 0, 0, 0),
  ];
  final up = await v.uploadMission(plan);
  check(up.startsWith('Mission written'), 'mission upload: $up');
  final down = await v.downloadMission(onError: (e) => stdout.writeln('      $e'));
  check(down != null && down.length == plan.length, 'mission download ${down?.length} items');
  if (down != null && down.length == plan.length) {
    var same = true;
    for (var i = 1; i < plan.length; i++) {
      final a = plan[i], b = down[i];
      if (a.cmd != b.cmd || (a.lat - b.lat).abs() > 1e-6 || (a.lon - b.lon).abs() > 1e-6 || (a.alt - b.alt).abs() > 0.01 || a.p1 != b.p1) {
        same = false;
        stdout.writeln('      item $i differs: ${a.cmd}/${a.lat}/${a.lon}/${a.alt} vs ${b.cmd}/${b.lat}/${b.lon}/${b.alt}');
      }
    }
    check(same, 'downloaded mission matches what was written');
  }

  // Accelerometer calibration starts and asks for the first position.
  final pos = Completer<int>();
  final sub = v.rawMessages.listen((m) {
    if (m.name == 'COMMAND_LONG' && m['command'] == kCmdAccelCalVehiclePos && !pos.isCompleted) pos.complete((m['param1'] as num).toInt());
  });
  final ar = await v.accelCalStart();
  final first = await pos.future.timeout(const Duration(seconds: 10), onTimeout: () => -1);
  await sub.cancel();
  check(ar == 0 && first == 1, 'accel cal started, asks for position $first (${kAccelPositions[first]})');
  final rb = await v.reboot(); // abandons the calibration
  check(rb == 0, 'reboot accepted (${kMavResult[rb] ?? rb})');
  await Future.delayed(const Duration(seconds: 3));
  check(await waitFor(() => st.connected, const Duration(seconds: 40)), 'reboot: link back');

  // Onboard logs: list, download the smallest, parse and analyse it.
  final logs = await v.listLogs();
  check(logs.isNotEmpty, 'log list: ${logs.length} logs');
  if (logs.isNotEmpty) {
    final small = (logs.where((l) => l.size > 0).toList()..sort((a, b) => a.size.compareTo(b.size))).first;
    final sw = Stopwatch()..start();
    final data = await v.downloadLog(small.id, small.size);
    check(data != null && data.length == small.size,
        'downloaded log ${small.id} (${small.size} bytes) in ${sw.elapsedMilliseconds} ms');
    if (data != null) {
      final d = parseDataflash(data);
      final r = analyze(d);
      check(d.msgs.isNotEmpty, 'parsed log: ${d.msgs.length} message types, ${d.params.length} params, verdict ${r.verdict}');
    }
  }

  check(v.messages.isNotEmpty, 'STATUSTEXT received (${v.messages.length}), e.g. "${v.messages.firstOrNull?.text}"');
  check(v.crcErrors == 0, 'no CRC errors (${v.crcErrors})');

  await v.dispose();
  stdout.writeln(failures == 0 ? '\nALL PASSED' : '\n$failures FAILED');
  exit(failures == 0 ? 0 : 1);
}

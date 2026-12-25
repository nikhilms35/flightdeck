/// The vehicle connection: MAVLink state, commands and parameters. Mirrors the desktop flightdeck/link.py.
/// Pure Dart (no Flutter imports) so it can be exercised against SITL from a plain `dart run`.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import '../mavlink/codec.dart';
import 'firmware.dart';
import 'transport.dart';

const int kMavTypeGcs = 6;
const int kAutopilotInvalid = 8;
const int kModeFlagSafetyArmed = 128;
const int kCmdDoSetMode = 176;
const int kCmdArmDisarm = 400;
const int kCmdGetHomePosition = 410;
const int kCmdDoSetHome = 179;
const int kFrameGlobal = 0;
const int kParamTypeReal32 = 9;
const int kCmdPreflightCalibration = 241;
const int kCmdPreflightReboot = 246;
const int kCmdMotorTest = 209;
const int kCmdTakeoff = 22;
const int kCmdAccelCalVehiclePos = 42429;
const int kCmdStartMagCal = 42424;
const int kCmdAcceptMagCal = 42425;
const int kCmdCancelMagCal = 42426;
const int kFrameGlobalInt = 5;
const int kFrameGlobalRelAltInt = 6;
const int kFrameGlobalRelAlt = 3;

/// Accelerometer calibration positions asked for by ArduPilot (ACCELCAL_VEHICLE_POS).
const Map<int, String> kAccelPositions = {
  1: 'Level',
  2: 'On its LEFT side',
  3: 'On its RIGHT side',
  4: 'Nose DOWN',
  5: 'Nose UP',
  6: 'Upside down (on its back)',
  16777215: 'Success',
  16777216: 'Failed',
};

/// SYS_STATUS sensor bits shown on Setup.
const Map<String, int> kSensorBits = {
  'Gyro': 1,
  'Accel': 2,
  'Compass': 4,
  'Baro': 8,
  'GPS': 32,
  'RC': 65536,
  'Logging': 16777216,
  'Battery': 33554432,
};

class MissionItem {
  int cmd;
  double lat, lon, alt;
  double p1, p2, p3, p4;
  int frame; // MAV_FRAME: what the altitude is measured from
  MissionItem(this.cmd, this.lat, this.lon, this.alt,
      {this.p1 = 0, this.p2 = 0, this.p3 = 0, this.p4 = 0, this.frame = kFrameGlobalRelAltInt});

  /// Where the altitude is measured from, for the user. ArduPilot reports items that have no position (speed
  /// changes, return home…) as above sea level with altitude 0, which means nothing.
  String get altRef => switch (alt == 0 && lat == 0 && lon == 0 ? kFrameGlobalRelAltInt : frame) { 0 || 5 => 'above sea level', 10 || 11 => 'above terrain', _ => 'above home' };
  MissionItem copy() => MissionItem(cmd, lat, lon, alt, p1: p1, p2: p2, p3: p3, p4: p4, frame: frame);
}

/// PX4 puts the raw bytes of integer parameters in the float field; these convert to and from the number.
double paramDecode(double value, int type) {
  final b = ByteData(4)..setFloat32(0, value, Endian.little);
  return switch (type) {
    1 => b.getUint8(0).toDouble(),
    2 => b.getInt8(0).toDouble(),
    3 => b.getUint16(0, Endian.little).toDouble(),
    4 => b.getInt16(0, Endian.little).toDouble(),
    5 => b.getUint32(0, Endian.little).toDouble(),
    6 => b.getInt32(0, Endian.little).toDouble(),
    _ => value,
  };
}

double paramEncode(double value, int type) {
  if (type < 1 || type > 6) return value;
  final b = ByteData(4), n = value.round();
  switch (type) {
    case 1 || 2:
      b.setInt8(0, n);
    case 3 || 4:
      b.setInt16(0, n, Endian.little);
    default:
      b.setInt32(0, n, Endian.little);
  }
  return b.getFloat32(0, Endian.little);
}

class LogEntry {
  final int id, size, timeUtc;
  LogEntry(this.id, this.size, this.timeUtc);
}

/// Collects decoded messages of some types so a request/response exchange can wait for them in order.
class _Inbox {
  final _q = Queue<MavMessage>();
  final Set<String> types;
  late final StreamSubscription _sub;
  Completer<void>? _wake;
  _Inbox(Stream<MavMessage> s, this.types) {
    _sub = s.listen((m) {
      if (!types.contains(m.name)) return;
      _q.add(m);
      final w = _wake;
      if (w != null && !w.isCompleted) w.complete();
    });
  }

  /// Next message, or null after [timeout].
  Future<MavMessage?> next(Duration timeout) async {
    if (_q.isNotEmpty) return _q.removeFirst();
    _wake = Completer<void>();
    await Future.any([_wake!.future, Future.delayed(timeout)]);
    return _q.isNotEmpty ? _q.removeFirst() : null;
  }

  Future<void> close() => _sub.cancel();
}

/// MAV_RESULT names, for messages to the user.
const Map<int, String> kMavResult = {
  0: 'accepted',
  1: 'temporarily rejected',
  2: 'denied',
  3: 'unsupported',
  4: 'failed',
  5: 'in progress',
  6: 'cancelled',
};

class StatusLine {
  final DateTime time;
  final int severity; // MAV_SEVERITY: 0 emergency .. 7 debug
  final String text;
  StatusLine(this.time, this.severity, this.text);
}

class VehicleState {
  bool connected = false;
  DateTime? lastHeartbeat;
  bool armed = false;
  String mode = '—';
  int systemStatus = 0;
  double roll = 0, pitch = 0, yaw = 0;
  double groundspeed = 0, airspeed = 0, climb = 0, altRel = 0, altMsl = 0;
  int heading = 0, throttle = 0;
  double? lat, lon, homeLat, homeLon, homeAltMsl;
  double? gpiAltMsl; // GLOBAL_POSITION_INT alt (AMSL), m
  int gpsFix = 0, sats = 0;
  double hdop = 99.99;
  double battV = 0, battA = -1;
  int battPct = -1, battMah = -1;
  int cells = 0; // battery cell count worked out from the voltage, 0 = no battery

  /// Rounding down would make a low 4S pack look like a full 3S, so round up, and keep the highest count seen
  /// since the battery was plugged in (a pack only sags from there).
  void setVoltage(double volts) {
    battV = volts;
    cells = volts > 5 ? math.max(cells, (volts / 4.25).ceil()) : 0;
  }

  int rcRssi = 255, rcCount = 0;
  List<int> rc = List.filled(16, 0);
  double vibeX = 0, vibeY = 0, vibeZ = 0;
  List<int> clip = [0, 0, 0];
  List<int> servo = List.filled(8, 0);
  int sensorsPresent = 0, sensorsHealth = 0;
  int missionSeq = -1;

  (bool, bool) sensor(String name) {
    final b = kSensorBits[name]!;
    return ((sensorsPresent & b) != 0, (sensorsHealth & b) != 0);
  }
  int? telemRssi, telemRemRssi;
  final Map<String, DateTime> prearm = {};

  double? distHome() {
    if (lat == null || lon == null || homeLat == null || homeLon == null) return null;
    const r = 6371000.0;
    final p1 = lat! * math.pi / 180, p2 = homeLat! * math.pi / 180;
    final dp = p2 - p1, dl = (homeLon! - lon!) * math.pi / 180;
    final a = math.pow(math.sin(dp / 2), 2) + math.cos(p1) * math.cos(p2) * math.pow(math.sin(dl / 2), 2);
    return 2 * r * math.asin(math.sqrt(a));
  }
}

class Vehicle {
  VehicleState state = VehicleState();
  final List<StatusLine> messages = [];
  final Map<String, double> params = {};
  final Map<String, int> paramTypes = {};
  int paramCount = 0;
  final Set<int> _paramSeen = {};
  bool paramsLoading = false;

  Firmware? detected;
  Firmware? override;
  Firmware get firmware => override ?? detected ?? copter;
  String status = 'Not connected';

  Transport? _t;
  StreamSubscription? _sub;
  Timer? _tick;
  final _parser = MavParser();
  final _enc = MavEncoder();
  int? targetSys;
  int targetComp = 1;
  final _acks = <int, Completer<int>>{};
  var _lastRetry = DateTime.fromMillisecondsSinceEpoch(0);
  var _lastAttitude = DateTime.fromMillisecondsSinceEpoch(0);

  final _changes = StreamController<void>.broadcast();
  final _msgs = StreamController<MavMessage>.broadcast();
  bool _dirty = false;

  /// Fires (at most ~10 times a second) whenever state, messages or params change.
  Stream<void> get changes => _changes.stream;

  /// Every decoded message, for tests and tools.
  Stream<MavMessage> get rawMessages => _msgs.stream;

  bool get isOpen => _t != null;
  String get transportLabel => _t?.label ?? '';
  int get crcErrors => _parser.crcErrors;

  void _changed() => _dirty = true;

  Future<void> connect(Transport t) async {
    await disconnect();
    // This may be a different vehicle: don't show the last one's position, home or parameters.
    state = VehicleState();
    detected = null;
    params.clear();
    paramTypes.clear();
    _paramSeen.clear();
    paramCount = 0;
    _t = t;
    status = 'Waiting for heartbeat on ${t.label}';
    _sub = t.data.listen(_onData, onError: (e) {
      status = 'Link error: $e';
      _changed();
    });
    var lastGcsHb = DateTime.fromMillisecondsSinceEpoch(0);
    _tick = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final now = DateTime.now();
      if (now.difference(lastGcsHb).inMilliseconds >= 1000) {
        lastGcsHb = now;
        _send('HEARTBEAT', {'type': kMavTypeGcs, 'autopilot': kAutopilotInvalid, 'mavlink_version': 3});
      }
      // On a lossy link the one-off requests made at connect can be lost: repeat them until answered.
      if (state.connected && now.difference(_lastRetry).inMilliseconds >= 3000) {
        _lastRetry = now;
        if (now.difference(_lastAttitude).inMilliseconds > 3000) _requestStreams();
        if (state.homeLat == null) command(kCmdGetHomePosition, const [], wait: false);
      }
      final hb = state.lastHeartbeat;
      if (state.connected && hb != null && now.difference(hb).inSeconds >= 4) {
        state.connected = false;
        status = 'Link lost — waiting for heartbeat';
        _changed();
      }
      if (_dirty) {
        _dirty = false;
        _changes.add(null);
      }
    });
    _changed();
  }

  Future<void> disconnect() async {
    _tick?.cancel();
    _tick = null;
    await _sub?.cancel();
    _sub = null;
    await _t?.close();
    _t = null;
    state.connected = false;
    targetSys = null;
    status = 'Not connected';
    _changed();
    _changes.add(null);
  }

  void _send(String name, Map<String, dynamic> f) {
    final t = _t;
    if (t == null) return;
    t.send(_enc.encode(name, f));
  }

  void _onData(Uint8List data) {
    for (final m in _parser.feed(data)) {
      _handle(m);
      _msgs.add(m);
    }
  }

  void _handle(MavMessage m) {
    final st = state;
    if (m.name == 'HEARTBEAT') {
      final type = m['type'] as int, ap = m['autopilot'] as int;
      // Ignore other ground stations, radios, gimbals and the like.
      if (type == kMavTypeGcs || ap == kAutopilotInvalid) return;
      if (targetSys == null) {
        targetSys = m.sysId;
        targetComp = m.compId;
        final fw = detectFirmware(ap, type);
        if (fw != null) {
          detected = fw;
        } else {
          _addStatus(4, 'FlightDeck doesn\'t fully support this vehicle (autopilot $ap, type $type). '
              'Treating it as ${firmware.name}.');
        }
        _requestStreams();
        command(kCmdGetHomePosition, const [], wait: false);
      }
      if (m.sysId != targetSys || m.compId != targetComp) return;
      st.lastHeartbeat = DateTime.now();
      if (!st.connected) {
        st.connected = true;
        status = 'Connected · ${_t?.label ?? ''}';
      }
      st.armed = ((m['base_mode'] as int) & kModeFlagSafetyArmed) != 0;
      st.mode = firmware.modeName(m['base_mode'] as int, m['custom_mode'] as int);
      st.systemStatus = m['system_status'] as int;
      _changed();
      return;
    }
    if (targetSys != null && m.sysId != targetSys) return;
    switch (m.name) {
      case 'ATTITUDE':
        _lastAttitude = DateTime.now();
        st.roll = (m['roll'] as num).toDouble();
        st.pitch = (m['pitch'] as num).toDouble();
        st.yaw = (m['yaw'] as num).toDouble();
      case 'VFR_HUD':
        st.groundspeed = (m['groundspeed'] as num).toDouble();
        st.airspeed = (m['airspeed'] as num).toDouble();
        st.climb = (m['climb'] as num).toDouble();
        st.heading = m['heading'] as int;
        st.throttle = m['throttle'] as int;
        st.altMsl = (m['alt'] as num).toDouble();
      case 'GLOBAL_POSITION_INT':
        st.altRel = (m['relative_alt'] as int) / 1000.0;
        st.gpiAltMsl = (m['alt'] as int) / 1000.0;
        final lat = m['lat'] as int, lon = m['lon'] as int;
        if (lat != 0 || lon != 0) {
          st.lat = lat / 1e7;
          st.lon = lon / 1e7;
        }
      case 'GPS_RAW_INT':
        st.gpsFix = m['fix_type'] as int;
        st.sats = m['satellites_visible'] as int;
        final eph = m['eph'] as int;
        st.hdop = eph != 65535 ? eph / 100.0 : 99.99;
        if (st.lat == null && st.gpsFix >= 3) {
          st.lat = (m['lat'] as int) / 1e7;
          st.lon = (m['lon'] as int) / 1e7;
        }
      case 'HOME_POSITION':
        st.homeLat = (m['latitude'] as int) / 1e7;
        st.homeLon = (m['longitude'] as int) / 1e7;
        st.homeAltMsl = (m['altitude'] as int) / 1000.0;
      case 'SYS_STATUS':
        st.sensorsPresent = m['onboard_control_sensors_present'] as int;
        st.sensorsHealth = m['onboard_control_sensors_health'] as int;
        final mv = m['voltage_battery'] as int;
        st.setVoltage(mv == 65535 ? 0 : mv / 1000.0);
        final a = m['current_battery'] as int;
        st.battA = a >= 0 ? a / 100.0 : -1;
        st.battPct = m['battery_remaining'] as int;
      case 'BATTERY_STATUS':
        if (m['id'] == 0 && (m['current_consumed'] as int) >= 0) st.battMah = m['current_consumed'] as int;
      case 'RC_CHANNELS':
        st.rc = [for (var i = 1; i <= 16; i++) m['chan${i}_raw'] as int];
        st.rcCount = m['chancount'] as int;
        st.rcRssi = m['rssi'] as int;
      case 'VIBRATION':
        st.vibeX = (m['vibration_x'] as num).toDouble();
        st.vibeY = (m['vibration_y'] as num).toDouble();
        st.vibeZ = (m['vibration_z'] as num).toDouble();
        st.clip = [m['clipping_0'] as int, m['clipping_1'] as int, m['clipping_2'] as int];
      case 'SERVO_OUTPUT_RAW':
        if ((m['port'] as int) == 0) st.servo = [for (var i = 1; i <= 8; i++) m['servo${i}_raw'] as int];
      case 'MISSION_CURRENT':
        st.missionSeq = m['seq'] as int;
      case 'RADIO_STATUS':
        st.telemRssi = m['rssi'] as int;
        st.telemRemRssi = m['remrssi'] as int;
      case 'STATUSTEXT':
        final text = (m['text'] as String).trim();
        if (text.startsWith('PreArm:')) st.prearm[text.substring(7).trim()] = DateTime.now();
        _addStatus(m['severity'] as int, text);
      case 'PARAM_VALUE':
        params[m['param_id'] as String] = _paramValue(m);
        paramTypes[m['param_id'] as String] = m['param_type'] as int;
        paramCount = m['param_count'] as int;
        final idx = m['param_index'] as int;
        if (idx < 65535) _paramSeen.add(idx);
      case 'COMMAND_ACK':
        final c = _acks.remove(m['command'] as int);
        if (c != null && !c.isCompleted) c.complete(m['result'] as int);
      default:
        return;
    }
    _changed();
  }

  bool get _bytewise => detected?.family == 'px4';

  double _paramValue(MavMessage m) {
    final x = (m['param_value'] as num).toDouble();
    return _bytewise ? paramDecode(x, m['param_type'] as int) : x;
  }

  void _addStatus(int severity, String text) {
    messages.add(StatusLine(DateTime.now(), severity, text));
    if (messages.length > 500) messages.removeRange(0, messages.length - 500);
    _changed();
  }

  void _requestStreams() {
    // Same rates as the desktop app. PX4 ignores these and streams by itself.
    const rates = {1: 2, 2: 2, 3: 5, 6: 4, 10: 15, 11: 5, 12: 2};
    for (final e in rates.entries) {
      _send('REQUEST_DATA_STREAM', {
        'target_system': targetSys,
        'target_component': targetComp,
        'req_stream_id': e.key,
        'req_message_rate': e.value,
        'start_stop': 1,
      });
    }
  }

  /// Sends COMMAND_LONG. Returns the MAV_RESULT, or -1 if the vehicle didn't answer after 4 tries.
  /// [done] lets a caller count the command as accepted when the vehicle's state shows it took effect,
  /// for when the ACK itself is lost on the way back.
  Future<int> command(int cmd, List<double> p, {bool wait = true, bool Function()? done}) async {
    if (targetSys == null) return -1;
    final f = <String, dynamic>{
      'target_system': targetSys,
      'target_component': targetComp,
      'command': cmd,
      'confirmation': 0,
    };
    for (var i = 0; i < 7; i++) {
      f['param${i + 1}'] = i < p.length ? p[i] : 0.0;
    }
    if (!wait) {
      _send('COMMAND_LONG', f);
      return 0;
    }
    for (var attempt = 0; attempt < 4; attempt++) {
      final c = Completer<int>();
      _acks[cmd] = c;
      f['confirmation'] = attempt;
      _send('COMMAND_LONG', f);
      final end = DateTime.now().add(const Duration(milliseconds: 1200));
      while (!c.isCompleted && DateTime.now().isBefore(end) && isOpen) {
        if (done != null && done()) {
          _acks.remove(cmd);
          return 0;
        }
        await Future.any([c.future, Future.delayed(const Duration(milliseconds: 100))]);
      }
      if (c.isCompleted) return c.future;
      _acks.remove(cmd);
    }
    return -1;
  }

  /// Sends COMMAND_INT (lat/lon as 1e7 integers, so no float rounding). Same retry and result rules as [command].
  Future<int> commandInt(int cmd, int frame, {List<double> p = const [], int x = 0, int y = 0, double z = 0}) async {
    if (targetSys == null) return -1;
    final f = <String, dynamic>{
      'target_system': targetSys,
      'target_component': targetComp,
      'frame': frame,
      'command': cmd,
      'current': 0,
      'autocontinue': 0,
      'x': x,
      'y': y,
      'z': z,
    };
    for (var i = 0; i < 4; i++) {
      f['param${i + 1}'] = i < p.length ? p[i] : 0.0;
    }
    for (var attempt = 0; attempt < 4; attempt++) {
      final c = Completer<int>();
      _acks[cmd] = c;
      _send('COMMAND_INT', f);
      final r = await Future.any<int?>([c.future, Future.delayed(const Duration(milliseconds: 1200), () => null)]);
      if (r != null) return r;
      _acks.remove(cmd);
      if (!isOpen) break;
    }
    return -1;
  }

  /// Moves home to [lat], [lon] at [altMsl] metres above sea level, then re-reads it.
  Future<int> setHome(double lat, double lon, double altMsl) async {
    final r = await commandInt(kCmdDoSetHome, kFrameGlobal,
        x: (lat * 1e7).round(), y: (lon * 1e7).round(), z: altMsl);
    if (r == 0) {
      state.homeLat = lat;
      state.homeLon = lon;
      state.homeAltMsl = altMsl;
      _changed();
      Future.delayed(const Duration(milliseconds: 800), () => command(kCmdGetHomePosition, const [], wait: false));
    }
    return r;
  }

  /// Altitude of the current home above sea level: from HOME_POSITION, or worked out from the vehicle's own
  /// AMSL and home-relative altitudes.
  double? get homeAltMsl => state.homeAltMsl ?? (state.gpiAltMsl != null ? state.gpiAltMsl! - state.altRel : null);

  /// Makes the vehicle fly home to a new spot (the phone): moves home there, keeping the current home altitude,
  /// then switches to the return mode. If it is already returning, it briefly switches to a hold mode first,
  /// because ArduPilot works out the return path only when the mode is entered.
  /// Returns null on success, or a reason.
  Future<String?> returnTo(double lat, double lon) async {
    final rtl = firmware.rtl;
    if (rtl == null) return '${firmware.name} has no return mode';
    final alt = homeAltMsl;
    if (alt == null) return 'the vehicle hasn\'t reported its altitude yet';
    var r = await setHome(lat, lon, alt);
    if (r != 0) return 'set home: ${r < 0 ? 'no answer from the vehicle' : kMavResult[r] ?? 'result $r'}';
    if (state.mode == rtl) {
      final hold = firmware.key == 'copter' ? 'BRAKE' : (firmware.key == 'plane' ? 'LOITER' : null);
      if (hold != null) await setMode(hold);
    }
    r = await setMode(rtl);
    if (r != 0) return 'switch to $rtl: ${r < 0 ? 'no answer from the vehicle' : kMavResult[r] ?? 'result $r'}';
    return null;
  }

  /// Writes one parameter and waits until the vehicle reports the new value back. True if it did.
  Future<bool> setParam(String name, double value, {int retries = 3}) async {
    if (targetSys == null) return false;
    final type = paramTypes[name] ?? kParamTypeReal32;
    bool matches(num got) {
      final g = got.toDouble();
      return (g - value).abs() <= math.max(1e-9, value.abs() * 1e-6);
    }

    for (var i = 0; i < retries && isOpen; i++) {
      final got = Completer<bool>();
      final sub = rawMessages.listen((m) {
        if (m.name == 'PARAM_VALUE' && m['param_id'] == name && !got.isCompleted) {
          if (matches(_paramValue(m))) got.complete(true);
        }
      });
      _send('PARAM_SET', {
        'target_system': targetSys,
        'target_component': targetComp,
        'param_id': name,
        'param_value': _bytewise ? paramEncode(value, type) : value,
        'param_type': type,
      });
      var ok = await Future.any<bool>([got.future, Future.delayed(const Duration(milliseconds: 1500), () => false)]);
      if (!ok) {
        // The echo may have been lost on a lossy link: ask for the value directly before resending.
        _send('PARAM_REQUEST_READ', {
          'target_system': targetSys,
          'target_component': targetComp,
          'param_id': name,
          'param_index': -1,
        });
        ok = await Future.any<bool>([got.future, Future.delayed(const Duration(milliseconds: 800), () => false)]);
      }
      await sub.cancel();
      if (ok) return true;
    }
    return false;
  }

  /// Writes several parameters one at a time. Returns the names that the vehicle did not confirm.
  Future<List<String>> writeParams(Map<String, double> values, {void Function(int done, int total)? progress}) async {
    final failed = <String>[];
    var n = 0;
    for (final e in values.entries) {
      if (!await setParam(e.key, e.value)) failed.add(e.key);
      progress?.call(++n, values.length);
    }
    return failed;
  }

  // ---------------- calibration, tests, reboot ----------------
  Future<int> reboot() => command(kCmdPreflightReboot, [1]);
  Future<int> accelCalStart() => command(kCmdPreflightCalibration, [0, 0, 0, 0, 1, 0, 0]);
  void accelCalConfirm(int pos) => command(kCmdAccelCalVehiclePos, [pos.toDouble()], wait: false);
  Future<int> levelCal() => command(kCmdPreflightCalibration, [0, 0, 0, 0, 2, 0, 0]);
  // mask 0 = all compasses, retry, autosave, no delay, no autoreboot
  Future<int> magCalStart() => command(kCmdStartMagCal, [0, 1, 1, 0, 0]);
  Future<int> magCalCancel() => command(kCmdCancelMagCal, [0]);

  /// Spins motor [motor] (1-based test order) at [pct] % for [seconds]; [count] > 0 runs that many in sequence.
  Future<int> motorTest(int motor, double pct, double seconds, {int count = 0}) =>
      command(kCmdMotorTest, [motor.toDouble(), 0, pct, seconds, count.toDouble(), 0]);

  // ---------------- guided ----------------
  /// Position-only target in GUIDED: fly / drive to [lat], [lon] at [altRel] metres above home.
  void guidedGoto(double lat, double lon, double altRel) {
    if (targetSys == null) return;
    _send('SET_POSITION_TARGET_GLOBAL_INT', {
      'time_boot_ms': 0,
      'target_system': targetSys,
      'target_component': targetComp,
      'coordinate_frame': kFrameGlobalRelAltInt,
      'type_mask': 0x0DF8, // ignore velocity, acceleration and yaw
      'lat_int': (lat * 1e7).round(),
      'lon_int': (lon * 1e7).round(),
      'alt': altRel,
    });
  }

  // ---------------- missions ----------------
  /// Writes a mission (item 0 is home). Returns a message for the user; [progress] gets (sent, total).
  Future<String> uploadMission(List<MissionItem> items, {void Function(int, int)? progress}) async {
    if (targetSys == null) return 'Not connected';
    final inbox = _Inbox(rawMessages, {'MISSION_REQUEST', 'MISSION_REQUEST_INT', 'MISSION_ACK'});
    try {
      final n = items.length;
      void sendCount() =>
          _send('MISSION_COUNT', {'target_system': targetSys, 'target_component': targetComp, 'count': n, 'mission_type': 0});
      sendCount();
      final sent = <int>{};
      var tries = 0;
      while (tries < 6 && isOpen) {
        final m = await inbox.next(const Duration(milliseconds: 2500));
        if (m == null) {
          tries++;
          if (sent.isEmpty) sendCount();
          continue;
        }
        if (m.name == 'MISSION_ACK') {
          final t = m['type'] as int;
          if (t == 0) return 'Mission written · ${n - 1} items';
          return 'Mission rejected (code $t)';
        }
        final seq = m['seq'] as int;
        if (seq >= n) continue;
        final it = items[seq];
        _send('MISSION_ITEM_INT', {
          'target_system': targetSys,
          'target_component': targetComp,
          'seq': seq,
          'frame': seq == 0 ? kFrameGlobalInt : it.frame,
          'command': it.cmd,
          'current': 0,
          'autocontinue': 1,
          'param1': it.p1,
          'param2': it.p2,
          'param3': it.p3,
          'param4': it.p4,
          'x': (it.lat * 1e7).round(),
          'y': (it.lon * 1e7).round(),
          'z': it.alt,
          'mission_type': 0,
        });
        sent.add(seq);
        tries = 0;
        progress?.call(sent.length, n);
      }
      return 'Upload timed out';
    } finally {
      await inbox.close();
    }
  }

  /// Reads the mission from the vehicle (item 0 is home). Null on failure, with [onError] told why.
  Future<List<MissionItem>?> downloadMission({void Function(int, int)? progress, void Function(String)? onError}) async {
    if (targetSys == null) return null;
    final inbox = _Inbox(rawMessages, {'MISSION_COUNT', 'MISSION_ITEM_INT'});
    try {
      int? count;
      for (var i = 0; i < 4 && count == null && isOpen; i++) {
        _send('MISSION_REQUEST_LIST', {'target_system': targetSys, 'target_component': targetComp, 'mission_type': 0});
        final end = DateTime.now().add(const Duration(seconds: 2));
        while (DateTime.now().isBefore(end)) {
          final m = await inbox.next(const Duration(milliseconds: 300));
          if (m?.name == 'MISSION_COUNT') {
            count = m!['count'] as int;
            break;
          }
        }
      }
      if (count == null) {
        onError?.call('No response to mission request');
        return null;
      }
      final items = <MissionItem>[];
      for (var seq = 0; seq < count; seq++) {
        MavMessage? got;
        for (var t = 0; t < 5 && got == null && isOpen; t++) {
          _send('MISSION_REQUEST_INT',
              {'target_system': targetSys, 'target_component': targetComp, 'seq': seq, 'mission_type': 0});
          final end = DateTime.now().add(const Duration(milliseconds: 1500));
          while (DateTime.now().isBefore(end)) {
            final m = await inbox.next(const Duration(milliseconds: 300));
            if (m != null && m.name == 'MISSION_ITEM_INT' && m['seq'] == seq) {
              got = m;
              break;
            }
          }
        }
        if (got == null) {
          onError?.call('Timed out at item $seq');
          return null;
        }
        items.add(MissionItem(got['command'] as int, (got['x'] as int) / 1e7, (got['y'] as int) / 1e7,
            (got['z'] as num).toDouble(),
            p1: (got['param1'] as num).toDouble(),
            p2: (got['param2'] as num).toDouble(),
            p3: (got['param3'] as num).toDouble(),
            p4: (got['param4'] as num).toDouble(),
            frame: got['frame'] as int));
        progress?.call(seq + 1, count);
      }
      _send('MISSION_ACK', {'target_system': targetSys, 'target_component': targetComp, 'type': 0, 'mission_type': 0});
      return items;
    } finally {
      await inbox.close();
    }
  }

  // ---------------- onboard logs ----------------
  Future<List<LogEntry>> listLogs() async {
    if (targetSys == null) return [];
    final inbox = _Inbox(rawMessages, {'LOG_ENTRY'});
    final logs = <int, LogEntry>{};
    try {
      _send('LOG_REQUEST_LIST', {'target_system': targetSys, 'target_component': targetComp, 'start': 0, 'end': 0xFFFF});
      var end = DateTime.now().add(const Duration(seconds: 4));
      while (DateTime.now().isBefore(end)) {
        final e = await inbox.next(const Duration(milliseconds: 300));
        if (e == null) continue;
        final total = e['num_logs'] as int;
        if (total == 0) break;
        logs[e['id'] as int] = LogEntry(e['id'] as int, e['size'] as int, e['time_utc'] as int);
        end = DateTime.now().add(const Duration(milliseconds: 1500));
        if (logs.length >= total) break;
      }
    } finally {
      await inbox.close();
    }
    return logs.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  }

  /// Downloads one log. Re-requests missing pieces (lossy links). Null if cancelled or incomplete.
  Future<Uint8List?> downloadLog(int id, int size, {void Function(int got, int total)? progress, bool Function()? cancelled}) async {
    if (targetSys == null) return null;
    const ch = 90;
    final buf = Uint8List(size);
    final nchunks = (size + ch - 1) ~/ ch;
    final got = <int>{};
    final inbox = _Inbox(rawMessages, {'LOG_DATA'});
    try {
      _send('LOG_REQUEST_DATA', {'target_system': targetSys, 'target_component': targetComp, 'id': id, 'ofs': 0, 'count': 0xFFFFFFFF});
      var lastRx = DateTime.now();
      var rounds = 0;
      var lastEmit = DateTime.fromMillisecondsSinceEpoch(0);
      while (got.length < nchunks && isOpen && !(cancelled?.call() ?? false)) {
        final d = await inbox.next(const Duration(milliseconds: 300));
        if (d != null && d['id'] == id) {
          lastRx = DateTime.now();
          final count = d['count'] as int;
          final ofs = d['ofs'] as int;
          if (count > 0 && ofs < size) {
            final data = (d['data'] as List).cast<num>();
            final n = math.min(count, size - ofs);
            for (var i = 0; i < n; i++) {
              buf[ofs + i] = data[i].toInt();
            }
            got.add(ofs ~/ ch);
          }
          if (DateTime.now().difference(lastEmit).inMilliseconds > 200) {
            lastEmit = DateTime.now();
            progress?.call(math.min(got.length * ch, size), size);
          }
          continue;
        }
        if (DateTime.now().difference(lastRx).inMilliseconds > 1000) {
          final missing = [for (var i = 0; i < nchunks; i++) if (!got.contains(i)) i];
          if (missing.isEmpty || rounds > 30) break;
          rounds++;
          final runs = <(int, int)>[];
          var start = missing.first, prev = missing.first;
          for (final i in missing.skip(1)) {
            if (i != prev + 1) {
              runs.add((start, prev));
              start = i;
            }
            prev = i;
          }
          runs.add((start, prev));
          for (final r in runs.take(20)) {
            _send('LOG_REQUEST_DATA', {
              'target_system': targetSys,
              'target_component': targetComp,
              'id': id,
              'ofs': r.$1 * ch,
              'count': (r.$2 - r.$1 + 1) * ch,
            });
          }
          lastRx = DateTime.now();
        }
      }
      _send('LOG_REQUEST_END', {'target_system': targetSys, 'target_component': targetComp});
      if (got.length < nchunks) return null;
      progress?.call(size, size);
      return buf;
    } finally {
      await inbox.close();
    }
  }

  void eraseLogs() => _send('LOG_ERASE', {'target_system': targetSys, 'target_component': targetComp});

  Future<int> setMode(String name) async {
    final p = firmware.setModeParams(name);
    if (p == null) return 3;
    return command(kCmdDoSetMode, p, done: () => state.mode == name);
  }

  Future<int> arm(bool arm, {bool force = false}) =>
      command(kCmdArmDisarm, [arm ? 1 : 0, force ? 21196 : 0], done: () => state.armed == arm);

  /// Downloads the full parameter list, re-requesting anything missed (lossy links such as ELRS drop some).
  Future<void> fetchParams({void Function(int got, int total)? progress}) async {
    if (targetSys == null || paramsLoading) return;
    paramsLoading = true;
    _paramSeen.clear();
    paramCount = 0;
    _changed();
    try {
      _send('PARAM_REQUEST_LIST', {'target_system': targetSys, 'target_component': targetComp});
      var lastN = -1;
      var lastChange = DateTime.now();
      // Give up only after several retry rounds in a row bring nothing new, so a lossy link that is still
      // making progress (ELRS can drop a third of the packets) gets the whole list.
      var stale = 0;
      var nAtRound = 0;
      while (isOpen) {
        await Future.delayed(const Duration(milliseconds: 250));
        final n = _paramSeen.length;
        if (n != lastN) {
          lastN = n;
          lastChange = DateTime.now();
          progress?.call(n, paramCount);
          _changed();
        }
        if (paramCount > 0 && n >= paramCount) break;
        final quiet = DateTime.now().difference(lastChange).inMilliseconds;
        if (quiet > (paramCount == 0 ? 1500 : 700)) {
          stale = n > nAtRound ? 0 : stale + 1;
          nAtRound = n;
          if (paramCount == 0) {
            if (stale > 3) break;
            _send('PARAM_REQUEST_LIST', {'target_system': targetSys, 'target_component': targetComp});
          } else {
            if (stale > 5) break;
            final missing = [for (var i = 0; i < paramCount; i++) if (!_paramSeen.contains(i)) i];
            for (final i in missing.take(40)) {
              _send('PARAM_REQUEST_READ', {
                'target_system': targetSys,
                'target_component': targetComp,
                'param_id': '',
                'param_index': i,
              });
            }
          }
          lastChange = DateTime.now();
        }
      }
    } finally {
      paramsLoading = false;
      _changed();
    }
  }

  int get paramsReceived => _paramSeen.length;

  Future<void> dispose() async {
    await disconnect();
    await _changes.close();
    await _msgs.close();
  }
}

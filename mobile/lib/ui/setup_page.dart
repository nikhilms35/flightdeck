/// Setup: frame, sensor calibration, radio, flight modes, motor test and direction, failsafes and geofence.
/// Mirrors the desktop flightdeck/pages/setup.py.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import '../mavlink/codec.dart';
import 'common.dart';
import 'param_meta.dart';
import 'theme.dart';
import 'widgets.dart';

class SetupPage extends StatelessWidget {
  final Vehicle v;
  const SetupPage(this.v, {super.key});

  static const _icons = {
    'Frame': Icons.grid_4x4,
    'Accelerometer': Icons.screen_rotation,
    'Compass': Icons.explore,
    'Radio': Icons.settings_remote,
    'Flight modes': Icons.toggle_on,
    'Motor test': Icons.rotate_right,
    'Motor direction': Icons.swap_horiz,
    'Battery & failsafe': Icons.battery_alert,
    'Geofence': Icons.fence,
  };

  Widget _builder(String name) => switch (name) {
        'Frame' => ParamsGate(v: v, child: _Frame(v)),
        'Accelerometer' => _Accel(v),
        'Compass' => ParamsGate(v: v, child: _Compass(v)),
        'Radio' => _Radio(v),
        'Flight modes' => ParamsGate(v: v, child: _Modes(v)),
        'Motor test' => ParamsGate(v: v, child: _MotorTest(v)),
        'Motor direction' => ParamsGate(v: v, child: _Direction(v)),
        'Battery & failsafe' => ParamsGate(v: v, child: _Failsafe(v)),
        'Geofence' => ParamsGate(v: v, child: _Fence(v)),
        _ => const SizedBox.shrink(),
      };

  @override
  Widget build(BuildContext context) => VehicleBuilder(
        v: v,
        builder: (context) {
          final fw = v.firmware;
          ensureMeta(fw.key);
          final st = v.state;
          return Scaffold(
            appBar: AppBar(title: const Text('Setup')),
            body: ListView(children: [
              if (st.connected && st.sensorsPresent != 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                  child: Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final s in kSensorBits.keys)
                      if (st.sensor(s).$1)
                        st.sensor(s).$2 ? Pill.ok(s, icon: Icons.check) : Pill.danger(s, icon: Icons.close),
                  ]),
                ),
              for (final name in fw.setupPages)
                ListTile(
                  leading: Icon(_icons[name], color: C.muted),
                  title: Text(name),
                  trailing: const Icon(Icons.chevron_right, color: C.faint),
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => Scaffold(appBar: AppBar(title: Text(name)), body: _builder(name)))),
                ),
              if (fw.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('${fw.name}: ${fw.notes}', style: const TextStyle(color: C.faint, fontSize: 12)),
                ),
            ]),
          );
        },
      );
}

int _pi(Vehicle v, String name, [int def = 0]) => (v.params[name] ?? def).round();

bool _need(BuildContext context, Vehicle v) {
  if (v.state.connected) return true;
  toast(context, 'Connect to the flight controller first', error: true);
  return false;
}

// ============================ frame ============================
class _Frame extends StatefulWidget {
  final Vehicle v;
  const _Frame(this.v);
  @override
  State<_Frame> createState() => _FrameState();
}

class _FrameState extends State<_Frame> {
  late int _fc = _pi(widget.v, 'FRAME_CLASS', 1);
  late int _ft = _pi(widget.v, 'FRAME_TYPE', 1);
  static const _classes = {1: 'Quad', 2: 'Hexa', 3: 'Octa', 4: 'OctaQuad (X8)', 5: 'Y6', 7: 'Tri', 12: 'Dodeca-hexa', 14: 'Deca'};
  static const _types = {
    1: 'X', 0: 'Plus (+)', 2: 'V', 3: 'H', 12: 'X, Betaflight motor order', 18: 'X, Betaflight order reversed',
    13: 'X, DJI motor order', 14: 'X, clockwise order', 10: 'Y6B', 11: 'Y6F',
  };

  @override
  Widget build(BuildContext context) {
    final ok = MotorLayout.supported(_fc, _ft);
    return Section(
      title: 'Frame',
      intro: 'Tell ArduCopter how many motors your multirotor has and how they are arranged. '
          'Most quads, including deadcat and stretched-X frames, use Quad + X.',
      children: [
        CardBox(title: 'Frame type', children: [
          Pick<int>(label: 'Class', value: _fc, items: _classes, onChanged: (x) => setState(() => _fc = x)),
          Pick<int>(label: 'Layout', value: _ft, items: _types, onChanged: (x) => setState(() => _ft = x)),
          const SizedBox(height: 8),
          if (ok)
            Center(child: MotorDiagram(frameClass: _fc, frameType: _ft))
          else
            const Text('No preview for this combination. Check the motor order diagram in the ArduPilot docs.',
                style: TextStyle(color: C.faint)),
          if (ok) Center(child: Text(MotorLayout.names[(_fc, _ft)]!, style: const TextStyle(color: C.muted))),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () => writeWithConfirm(context, widget.v, {'FRAME_CLASS': _fc.toDouble(), 'FRAME_TYPE': _ft.toDouble()},
                  reboot: true),
              child: const Text('Write & reboot'),
            ),
          ),
        ]),
        const Callout('After changing the frame the flight controller must reboot. Then run Motor test to confirm '
            'order and direction.'),
      ],
    );
  }
}

// ============================ accelerometer ============================
class _Accel extends StatefulWidget {
  final Vehicle v;
  const _Accel(this.v);
  @override
  State<_Accel> createState() => _AccelState();
}

class _AccelState extends State<_Accel> {
  StreamSubscription<MavMessage>? _sub;
  int? _pos;
  bool _running = false;
  String _prompt = 'Not started';
  late String _detail = 'Tap Start, then place the ${widget.v.firmware.vehicle} LEVEL on a flat surface.';

  @override
  void initState() {
    super.initState();
    _sub = widget.v.rawMessages.listen((m) {
      if (m.name == 'COMMAND_LONG' && m['command'] == kCmdAccelCalVehiclePos) {
        _onPos((m['param1'] as num).toInt());
      } else if (m.name == 'STATUSTEXT') {
        final t = (m['text'] as String).toLowerCase();
        if (t.contains('calibration successful') || t.contains('calibration failed') || t.contains('place vehicle')) {
          setState(() => _detail = m['text'] as String);
        }
      }
    });
  }

  void _onPos(int pos) {
    final veh = widget.v.firmware.vehicle;
    setState(() {
      if (pos == 16777215 || pos == 16777216) {
        final ok = pos == 16777215;
        _prompt = ok ? 'Calibration successful ✓' : 'Calibration failed ✗';
        _detail = ok ? 'Reboot the flight controller to apply.' : 'Try again — keep the $veh completely still in each position.';
        _pos = null;
        _running = false;
        return;
      }
      _pos = pos;
      _prompt = '$pos/6 · ${kAccelPositions[pos] ?? 'Position $pos'}';
      _detail = 'Place the $veh like this, hold still, then tap "Done — next position".';
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    return Section(
      title: 'Accelerometer',
      intro: 'Place the ${v.firmware.vehicle} in six positions when asked. Hold it still in each one.',
      children: [
        CardBox(title: '6-position calibration', children: [
          Text(_prompt, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(_detail, style: const TextStyle(color: C.muted)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(
              onPressed: _running
                  ? null
                  : () async {
                      if (!_need(context, v)) return;
                      setState(() {
                        _running = true;
                        _prompt = 'Starting…';
                      });
                      final r = await v.accelCalStart();
                      if (r != 0 && mounted) {
                        setState(() {
                          _running = false;
                          _prompt = 'Could not start (${r < 0 ? 'no answer' : kMavResult[r]})';
                        });
                      }
                    },
              child: const Text('Start calibration'),
            ),
            FilledButton.tonal(
              onPressed: _pos == null
                  ? null
                  : () {
                      v.accelCalConfirm(_pos!);
                      setState(() {
                        _pos = null;
                        _detail = 'Sampling… keep still.';
                      });
                    },
              child: const Text('Done — next position'),
            ),
          ]),
        ]),
        CardBox(title: 'Level trim', children: [
          const Text('If it drifts in a self-levelling mode, put it on a level surface and run a quick level calibration.',
              style: TextStyle(color: C.muted)),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () async {
                if (!_need(context, v)) return;
                final r = await v.levelCal();
                if (context.mounted) {
                  toast(context, r == 0 ? 'Level calibration done' : 'Level calibration: ${r < 0 ? 'no answer' : kMavResult[r]}',
                      error: r != 0, ok: r == 0);
                }
              },
              child: const Text('Calibrate level'),
            ),
          ),
        ]),
      ],
    );
  }
}

// ============================ compass ============================
class _Compass extends StatefulWidget {
  final Vehicle v;
  const _Compass(this.v);
  @override
  State<_Compass> createState() => _CompassState();
}

class _CompassState extends State<_Compass> {
  StreamSubscription<MavMessage>? _sub;
  final Map<int, int> _pct = {};
  final Map<int, (int, double)> _report = {};
  String _msg = '';

  @override
  void initState() {
    super.initState();
    _sub = widget.v.rawMessages.listen((m) {
      if (m.name == 'MAG_CAL_PROGRESS') {
        setState(() => _pct[m['compass_id'] as int] = m['completion_pct'] as int);
      } else if (m.name == 'MAG_CAL_REPORT') {
        setState(() => _report[m['compass_id'] as int] = (m['cal_status'] as int, (m['fitness'] as num).toDouble()));
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    final P = v.params;
    final comps = <String>[];
    for (final (i, sfx) in [(0, ''), (1, '2'), (2, '3')]) {
      final dev = (P['COMPASS_DEV_ID$sfx'] ?? 0).round();
      if (dev == 0) continue;
      final use = (P['COMPASS_USE$sfx'] ?? 1).round();
      final ext = (i == 0 && (P['COMPASS_EXTERNAL'] ?? 0).round() != 0) || ((dev >> 3) & 0x1F) != 0;
      comps.add('Compass ${i + 1}: id $dev${ext ? ' · external' : ''} · ${use != 0 ? 'in use' : 'not used'}');
    }
    const names = {4: 'success', 5: 'failed', 6: 'bad orientation', 7: 'bad radius'};
    final anyOk = _report.values.any((r) => r.$1 == 4);
    return Section(
      title: 'Compass',
      intro: 'Do this outdoors, away from cars, metal tables and laptops.',
      children: [
        Callout(comps.isEmpty ? 'No compass detected.' : comps.join('\n')),
        CardBox(title: 'Onboard calibration', children: [
          Text('Tap Start, then pick up the ${v.firmware.vehicle} and slowly rotate it so every side points at the ground '
              'once (roll it over, nose down, nose up, both sides). Keep going until all bars reach 100%.',
              style: const TextStyle(color: C.muted)),
          const SizedBox(height: 10),
          for (final e in (_pct.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                SizedBox(width: 90, child: Text('Compass ${e.key + 1}')),
                Expanded(child: LinearProgressIndicator(value: e.value / 100, color: C.accent, minHeight: 8)),
                SizedBox(width: 44, child: Text('${e.value}%', textAlign: TextAlign.right)),
              ]),
            ),
          for (final e in _report.entries)
            Text('● Compass ${e.key + 1}: ${names[e.value.$1] ?? e.value.$1} · fitness ${e.value.$2.toStringAsFixed(1)}',
                style: TextStyle(color: e.value.$1 == 4 ? C.ok : C.danger)),
          if (_msg.isNotEmpty) Text(_msg, style: const TextStyle(color: C.muted)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(
              onPressed: () async {
                if (!_need(context, v)) return;
                setState(() {
                  _pct.clear();
                  _report.clear();
                  _msg = 'Rotate the ${v.firmware.vehicle} now…';
                });
                final r = await v.magCalStart();
                if (r != 0 && mounted) setState(() => _msg = 'Could not start (${r < 0 ? 'no answer' : kMavResult[r]})');
              },
              child: const Text('Start'),
            ),
            OutlinedButton(
                onPressed: () {
                  v.magCalCancel();
                  setState(() => _msg = 'Cancelled');
                },
                child: const Text('Cancel')),
            if (anyOk)
              FilledButton.tonal(
                  onPressed: () async {
                    await v.reboot();
                    if (context.mounted) toast(context, 'Rebooting');
                  },
                  child: const Text('Reboot to apply')),
          ]),
        ]),
      ],
    );
  }
}

// ============================ radio ============================
class _Radio extends StatefulWidget {
  final Vehicle v;
  const _Radio(this.v);
  @override
  State<_Radio> createState() => _RadioState();
}

class _RadioState extends State<_Radio> {
  List<List<int>>? _cal; // [lo, hi] per channel while recording
  String _info = '1. Tap Start.  2. Move all sticks and switches to their full extents.  '
      '3. Centre the sticks, throttle LOW, then tap Save.';

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    const names = ['1 Roll', '2 Pitch', '3 Throttle', '4 Yaw'];
    return VehicleBuilder(
      v: v,
      builder: (context) {
        final st = v.state;
        if (_cal != null) {
          for (var i = 0; i < 12 && i < st.rcCount; i++) {
            final x = st.rc[i];
            if (x > 0) {
              _cal![i][0] = x < _cal![i][0] ? x : _cal![i][0];
              _cal![i][1] = x > _cal![i][1] ? x : _cal![i][1];
            }
          }
        }
        return Section(
          title: 'Radio',
          intro: 'Check every stick and switch moves the right bar. Then calibrate.',
          children: [
            if (st.connected && st.rcCount == 0)
              Callout(
                  'No receiver data. Check the receiver is bound (solid LED) and wired to a flight controller UART'
                  '${v.firmware.family == 'ardupilot' ? ', and that UART\'s SERIALn_PROTOCOL is 23 (RCIN).' : '.'}',
                  kind: CalloutKind.warn),
            CardBox(title: 'Channels', children: [
              for (var i = 0; i < 12; i++)
                ChannelBar(
                  i < 4 ? names[i] : '${i + 1} Aux',
                  i < st.rcCount ? st.rc[i] : 0,
                  lo: _cal != null ? _cal![i][0] : (v.params['RC${i + 1}_MIN']?.round()),
                  hi: _cal != null ? _cal![i][1] : (v.params['RC${i + 1}_MAX']?.round()),
                ),
            ]),
            CardBox(title: 'Calibration', children: [
              Text(_info, style: const TextStyle(color: C.muted)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                FilledButton(
                  onPressed: _cal != null
                      ? null
                      : () {
                          if (!_need(context, v)) return;
                          if (st.rcCount == 0) {
                            toast(context, 'No RC channels are coming from the receiver', error: true);
                            return;
                          }
                          setState(() {
                            _cal = [for (var i = 0; i < 12; i++) [9999, 0]];
                            _info = 'Recording… move every stick and switch to both ends, several times.';
                          });
                        },
                  child: const Text('Start'),
                ),
                FilledButton.tonal(onPressed: _cal == null ? null : () => _save(context), child: const Text('Save calibration')),
                if (_cal != null) TextButton(onPressed: () => setState(() => _cal = null), child: const Text('Cancel')),
              ]),
            ]),
          ],
        );
      },
    );
  }

  Future<void> _save(BuildContext context) async {
    final v = widget.v;
    final st = v.state;
    final ch = <String, double>{};
    for (var i = 0; i < 12; i++) {
      final lo = _cal![i][0], hi = _cal![i][1];
      if (hi - lo < 300) continue; // didn't move enough
      final trim = i != 2 ? st.rc[i] : lo;
      ch['RC${i + 1}_MIN'] = lo.toDouble();
      ch['RC${i + 1}_MAX'] = hi.toDouble();
      ch['RC${i + 1}_TRIM'] = trim.clamp(lo, hi).toDouble();
    }
    setState(() => _cal = null);
    if (ch.isEmpty) {
      setState(() => _info = 'No channel moved enough — nothing saved.');
      return;
    }
    final ok = await writeWithConfirm(context, v, ch, title: 'Save radio calibration (${ch.length ~/ 3} channels)?');
    if (mounted) setState(() => _info = ok ? 'Calibration saved.' : 'Not saved.');
  }
}

// ============================ flight modes ============================
class _Modes extends StatefulWidget {
  final Vehicle v;
  const _Modes(this.v);
  @override
  State<_Modes> createState() => _ModesState();
}

class _ModesState extends State<_Modes> {
  static const _ardu = [(900, 1230), (1231, 1360), (1361, 1490), (1491, 1620), (1621, 1749), (1750, 2100)];
  static const _px4 = [(900, 1166), (1167, 1333), (1334, 1500), (1501, 1666), (1667, 1833), (1834, 2100)];
  late int _ch;
  late List<int> _slots;

  Vehicle get v => widget.v;

  @override
  void initState() {
    super.initState();
    final ms = v.firmware.modeSwitch!;
    _ch = (v.params[ms.$1] ?? (v.firmware.isPx4 ? 0 : 5)).round();
    _slots = [for (var i = 1; i <= 6; i++) (v.params[ms.$2.replaceFirst('{}', '$i')] ?? 0).round()];
  }

  Map<int, String> get _options {
    final fixed = v.firmware.modeSwitch!.$3;
    if (fixed != null) return fixed;
    final names = v.firmware.modeNames();
    final num = {for (final e in v.firmware.modes.entries) e.value: e.key};
    return {for (final n in names) if (num[n] != null) num[n]!: n};
  }

  @override
  Widget build(BuildContext context) {
    final fw = v.firmware;
    final ms = fw.modeSwitch;
    if (ms == null) return const Center(child: Text('This vehicle has no mode switch.'));
    final ranges = fw.isPx4 ? _px4 : _ardu;
    final opts = _options;
    return VehicleBuilder(
      v: v,
      builder: (context) {
        final st = v.state;
        final pwm = _ch > 0 && st.rcCount >= _ch ? st.rc[_ch - 1] : 0;
        int? slot;
        if (pwm > 0) {
          slot = 5;
          for (var i = 0; i < 5; i++) {
            if (pwm <= ranges[i].$2) {
              slot = i;
              break;
            }
          }
        }
        return Section(
          title: 'Flight modes',
          intro: 'Pick a switch channel and assign a mode to each position. A 3-position switch hits slots 1, 4 and 6.'
              '${fw.isPx4 ? ' On PX4 the slots are approximate: they depend on your radio calibration.' : ''}',
          children: [
            CardBox(title: 'Mode switch', children: [
              Pick<int>(
                label: 'Switch channel',
                value: _ch,
                items: {if (fw.isPx4) 0: 'Not used', for (var i = 5; i <= 16; i++) i: 'Channel $i'},
                onChanged: (x) => setState(() => _ch = x),
              ),
              Text(
                pwm > 0
                    ? 'Channel $_ch: $pwm µs → ${opts[_slots[slot!]] ?? _slots[slot]}'
                    : (_ch > 0 ? 'Channel $_ch: no signal' : 'Mode switch not used'),
                style: const TextStyle(color: C.muted),
              ),
              const Divider(),
              for (var i = 0; i < 6; i++)
                Row(children: [
                  Icon(Icons.circle, size: 12, color: i == slot ? C.ok : C.border),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Mode ${i + 1}'),
                      Text(
                          i == 0
                              ? '<${ranges[0].$2} µs'
                              : i == 5
                                  ? '${ranges[5].$1}+ µs'
                                  : '${ranges[i].$1}–${ranges[i].$2} µs',
                          style: const TextStyle(color: C.faint, fontSize: 11)),
                    ]),
                  ),
                  DropdownButton<int>(
                    value: opts.containsKey(_slots[i]) ? _slots[i] : null,
                    hint: Text('${_slots[i]}'),
                    underline: const SizedBox.shrink(),
                    items: [for (final e in opts.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                    onChanged: (x) => setState(() => _slots[i] = x ?? _slots[i]),
                  ),
                ]),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () {
                    final ch = <String, double>{ms.$1: _ch.toDouble()};
                    for (var i = 0; i < 6; i++) {
                      ch[ms.$2.replaceFirst('{}', '${i + 1}')] = _slots[i].toDouble();
                    }
                    final missing = ch.keys.where((k) => !v.params.containsKey(k)).toList();
                    if (missing.isNotEmpty) {
                      toast(context, 'This vehicle doesn\'t have ${missing.join(', ')}', error: true);
                      return;
                    }
                    ch.removeWhere((k, x) => (v.params[k]! - x).abs() < 1e-6);
                    writeWithConfirm(context, v, ch);
                  },
                  child: const Text('Write modes'),
                ),
              ),
            ]),
            if (fw.suggested.isNotEmpty) Callout(fw.suggested),
          ],
        );
      },
    );
  }
}

// ============================ motor test ============================
class _MotorTest extends StatefulWidget {
  final Vehicle v;
  const _MotorTest(this.v);
  @override
  State<_MotorTest> createState() => _MotorTestState();
}

class _MotorTestState extends State<_MotorTest> {
  bool _propsOff = false;
  double _pct = 8, _sec = 2;
  String? _active;
  Timer? _t;

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _run(BuildContext context, int n, String? letter, {int count = 0}) async {
    final v = widget.v;
    if (!_need(context, v) || !_propsOff) return;
    if (v.state.armed) {
      toast(context, 'Disarm before running a motor test', error: true);
      return;
    }
    setState(() => _active = count > 0 ? null : letter);
    _t?.cancel();
    _t = Timer(Duration(milliseconds: (_sec * 1000 * (count > 0 ? count : 1)).round()), () {
      if (mounted) setState(() => _active = null);
    });
    final r = await v.motorTest(n, _pct, _sec, count: count);
    if (r != 0 && context.mounted) {
      toast(context, 'Motor test: ${r < 0 ? 'no answer' : kMavResult[r]}. Is the flight battery plugged in?', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    final fc = _pi(v, 'FRAME_CLASS', 1), ft = _pi(v, 'FRAME_TYPE', 1);
    final letters = MotorLayout.letters(fc, ft);
    final ok = MotorLayout.supported(fc, ft);
    return Section(
      title: 'Motor test',
      intro: 'Spins one motor at a time so you can check order and direction.',
      children: [
        const Callout('Remove all propellers before testing. Plug in the flight battery — motors do not spin on USB power alone.',
            kind: CalloutKind.danger),
        CardBox(title: 'Expected layout', children: [
          Center(child: MotorDiagram(frameClass: fc, frameType: ft, active: _active)),
          Text(
            ok
                ? '${MotorLayout.names[(fc, ft)]} · green = counter-clockwise, amber = clockwise, viewed from above. '
                    'Letters are the test order (clockwise from the front); M-numbers are the outputs. '
                    'If a motor spins the wrong way, fix it on Motor direction.'
                : 'This frame (class $fc, type $ft) has no diagram here. The test still runs motors A, B, C… in '
                    'ArduPilot\'s test order: compare with the motor order diagram for your frame in the ArduPilot docs.',
            style: const TextStyle(color: C.faint, fontSize: 12),
          ),
        ]),
        CardBox(title: 'Test', children: [
          CheckboxListTile(
            value: _propsOff,
            contentPadding: EdgeInsets.zero,
            title: const Text('I have removed all propellers'),
            onChanged: (x) => setState(() => _propsOff = x ?? false),
          ),
          Row(children: [
            const SizedBox(width: 80, child: Text('Throttle')),
            Expanded(
                child: Slider(value: _pct, min: 3, max: 30, divisions: 27, label: '${_pct.round()} %', onChanged: (x) => setState(() => _pct = x))),
            SizedBox(width: 44, child: Text('${_pct.round()} %')),
          ]),
          Row(children: [
            const SizedBox(width: 80, child: Text('Duration')),
            Expanded(
                child: Slider(value: _sec, min: 0.5, max: 5, divisions: 9, label: '${_sec.toStringAsFixed(1)} s', onChanged: (x) => setState(() => _sec = x))),
            SizedBox(width: 44, child: Text('${_sec.toStringAsFixed(1)} s')),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var i = 0; i < letters.length; i++)
              OutlinedButton(
                onPressed: _propsOff ? () => _run(context, i + 1, letters[i]) : null,
                child: Text('Motor ${letters[i]}'),
              ),
          ]),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _propsOff ? () => _run(context, 1, null, count: letters.length) : null,
            child: const Text('Test all in sequence'),
          ),
        ]),
      ],
    );
  }
}

// ============================ motor direction ============================
class _Direction extends StatefulWidget {
  final Vehicle v;
  const _Direction(this.v);
  @override
  State<_Direction> createState() => _DirectionState();
}

class _DirectionState extends State<_Direction> {
  bool _propsOff = false;
  String? _active;
  Map<String, bool>? _rev;

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    final fc = _pi(v, 'FRAME_CLASS', 1), ft = _pi(v, 'FRAME_TYPE', 1);
    final ok = MotorLayout.supported(fc, ft);
    final layout = MotorLayout.layout(fc, ft);
    final rv = _pi(v, 'SERVO_BLH_RVMASK');
    _rev ??= {for (final m in layout) m.$1: (rv & (1 << (m.$2 - 1))) != 0};
    final esc = _pi(v, 'SERVO_DSHOT_ESC'), pwm = _pi(v, 'MOT_PWM_TYPE');
    const pwmNames = {4: 'DShot150', 5: 'DShot300', 6: 'DShot600', 7: 'DShot1200'};
    const escNames = {
      0: 'not set (will set to BLHeli_S/Bluejay)', 1: 'BLHeli32/AM32', 2: 'BLHeli_S/Bluejay', 3: 'BLHeli32/AM32 EDT', 4: 'BLHeli_S/Bluejay EDT',
    };
    final revNow = [for (final m in layout) if ((rv & (1 << (m.$2 - 1))) != 0) m.$1];
    return Section(
      title: 'Motor direction',
      intro: 'Spin each motor, compare it with the diagram, and tick "Reverse" for any that turn the wrong way. '
          'Works with DShot — no wire swapping.',
      children: [
        const Callout('Remove all propellers. Plug in the flight battery to spin motors.', kind: CalloutKind.danger),
        CardBox(title: 'Correct direction (viewed from above)', children: [
          Center(child: MotorDiagram(frameClass: fc, frameType: ft, active: _active)),
          const Text('Green = counter-clockwise, amber = clockwise.', style: TextStyle(color: C.faint, fontSize: 12)),
        ]),
        if (!ok)
          Callout('Frame class $fc, type $ft isn\'t drawn here, so FlightDeck can\'t tell which output is which motor. '
              'Set SERVO_BLH_RVMASK on the Params page using the ArduPilot motor order diagram.', kind: CalloutKind.warn)
        else
          CardBox(title: 'Motors', children: [
            CheckboxListTile(
              value: _propsOff,
              contentPadding: EdgeInsets.zero,
              title: const Text('I have removed all propellers'),
              onChanged: (x) => setState(() => _propsOff = x ?? false),
            ),
            for (var i = 0; i < layout.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${layout[i].$1} · ${MotorLayout.positionName(layout[i].$3)} · output ${layout[i].$2}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(layout[i].$4 ? '↺ counter-clockwise' : '↻ clockwise', style: const TextStyle(color: C.muted, fontSize: 12)),
                    ]),
                  ),
                  OutlinedButton(
                    onPressed: _propsOff
                        ? () async {
                            if (!_need(context, v)) return;
                            if (v.state.armed) {
                              toast(context, 'Disarm before spinning motors', error: true);
                              return;
                            }
                            setState(() => _active = layout[i].$1);
                            Timer(const Duration(seconds: 2), () {
                              if (mounted) setState(() => _active = null);
                            });
                            await v.motorTest(i + 1, 8, 2);
                          }
                        : null,
                    child: const Text('Spin'),
                  ),
                  Checkbox(value: _rev![layout[i].$1], onChanged: (x) => setState(() => _rev![layout[i].$1] = x ?? false)),
                  const Text('Rev', style: TextStyle(fontSize: 12)),
                ]),
              ),
            const SizedBox(height: 6),
            Text(
                'Protocol: ${pwmNames[pwm] ?? 'not DShot'} · ESC type: ${escNames[esc] ?? esc} · '
                'Reversed now: ${revNow.isEmpty ? 'none' : revNow.join(', ')}',
                style: const TextStyle(color: C.muted, fontSize: 12)),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: () async {
                  if (!_need(context, v)) return;
                  if (v.state.armed) {
                    toast(context, 'Disarm first', error: true);
                    return;
                  }
                  if (pwm < 4) {
                    toast(context, 'Motor direction can only be set this way with DShot (MOT_PWM_TYPE 4–7). Set DShot first.',
                        error: true);
                    return;
                  }
                  final ours = layout.fold<int>(0, (a, m) => a | (1 << (m.$2 - 1)));
                  var mask = rv & ~ours;
                  for (final m in layout) {
                    if (_rev![m.$1]!) mask |= 1 << (m.$2 - 1);
                  }
                  final ch = <String, double>{'SERVO_BLH_RVMASK': mask.toDouble()};
                  if (esc == 0) ch['SERVO_DSHOT_ESC'] = 2;
                  final unRev = rv & ~mask & ours;
                  await writeWithConfirm(context, v, ch,
                      reboot: true,
                      extra: unRev != 0
                          ? 'You un-reversed a motor. After the reboot, unplug and replug the flight battery so the ESC goes back to its normal direction.'
                          : null);
                },
                child: const Text('Write & reboot'),
              ),
            ),
          ]),
        const Callout('How it works: ArduPilot tells the ESC to reverse the ticked motors every time it starts '
            '(SERVO_BLH_RVMASK). Nothing is written into the ESC itself. After un-ticking a motor, unplug and replug '
            'the battery — the ESC keeps the reversed direction until it loses power.'),
      ],
    );
  }
}

// ============================ battery & failsafe ============================
class _Failsafe extends StatelessWidget {
  final Vehicle v;
  const _Failsafe(this.v);

  @override
  Widget build(BuildContext context) => VehicleBuilder(
        v: v,
        builder: (context) {
          final st = v.state;
          final cells = st.battV > 5 ? (st.battV / 4.2).round() : 0;
          return Section(
            title: 'Battery & failsafe',
            intro: 'What the ${v.firmware.vehicle} does when the battery runs low or the radio link drops.',
            children: [
              Callout(!st.connected
                  ? 'Connect to see live battery readings.'
                  : cells > 0
                      ? 'Live: ${st.battV.toStringAsFixed(2)} V (${cells}S, ${(st.battV / cells).toStringAsFixed(2)} V/cell) · '
                          '${st.battA.toStringAsFixed(1)} A · ${st.battMah < 0 ? 0 : st.battMah} mAh used'
                      : 'No flight battery detected (running on USB).'),
              CardBox(title: 'Battery', children: [
                ParamForm(v: v, rows: const [
                  PRow('BATT_CAPACITY', 'Pack capacity'),
                  PRow('BATT_LOW_VOLT', 'Low voltage'),
                  PRow('BATT_CRT_VOLT', 'Critical voltage'),
                  PRow('BATT_ARM_VOLT', 'Minimum voltage to arm'),
                  PRow('BATT_LOW_TIMER', 'Seconds below low before acting'),
                  PRow('BATT_FS_VOLTSRC', 'Voltage used', options: {0: 'Raw voltage', 1: 'Sag-compensated voltage'}),
                ]),
              ]),
              CardBox(title: 'Failsafe actions', children: [
                ParamForm(v: v, rows: const [
                  PRow('BATT_FS_LOW_ACT', 'When low',
                      options: {0: 'Warn only', 1: 'Land', 2: 'Return home (RTL)', 3: 'SmartRTL→RTL→Land'}),
                  PRow('BATT_FS_CRT_ACT', 'When critical',
                      options: {0: 'Warn only', 1: 'Land', 2: 'Return home (RTL)', 3: 'SmartRTL→RTL→Land'}),
                  PRow('FS_THR_ENABLE', 'Radio signal lost'),
                  PRow('THR_FAILSAFE', 'Radio signal lost'),
                  PRow('FS_GCS_ENABLE', 'Ground station link lost'),
                  PRow('FS_SHORT_ACTN', 'Short failsafe action'),
                  PRow('FS_LONG_ACTN', 'Long failsafe action'),
                  PRow('FS_ACTION', 'Failsafe action'),
                ]),
              ]),
              const Callout('For a 4S LiPo, sensible values are low 14.0 V (3.5 V/cell) and critical 13.2 V (3.3 V/cell). '
                  'Under load a pack sags well below its resting voltage: if failsafes trigger early, use the sag-compensated '
                  'voltage or lower the thresholds a little. Returning home needs a GPS lock and a home position.'),
            ],
          );
        },
      );
}

// ============================ geofence ============================
class _Fence extends StatelessWidget {
  final Vehicle v;
  const _Fence(this.v);

  @override
  Widget build(BuildContext context) => Section(
        title: 'Geofence',
        intro: 'An invisible boundary around home. If the ${v.firmware.vehicle} goes outside it, the breach action brings it back.',
        children: [
          CardBox(title: 'Fence', children: [
            ParamForm(v: v, rows: const [
              PRow('FENCE_ENABLE', 'Fence', options: {0: 'Off', 1: 'On'}),
              PRow('FENCE_TYPE', 'Limits', options: {1: 'Max altitude', 2: 'Circle', 3: 'Max altitude + circle', 7: 'Altitude + circle + polygon'}),
              PRow('FENCE_RADIUS', 'Circle radius (m)'),
              PRow('FENCE_ALT_MAX', 'Max altitude (m)'),
              PRow('FENCE_MARGIN', 'Margin (m)'),
              PRow('FENCE_ACTION', 'When breached', options: {0: 'Report only', 1: 'RTL, else Land', 2: 'Land'}),
            ]),
          ]),
          const Callout('A sensible start for line-of-sight flying is a 150 m circle, 60 m max altitude and RTL on breach. '
              'With the fence on, arming needs a GPS fix. FENCE_TYPE is a bitmask: if the list doesn\'t show your combination, '
              'set it on the Params page.'),
        ],
      );
}

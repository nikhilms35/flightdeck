/// Tune: starting values from prop size and battery, rate PIDs, angle / acro, filters and notch, AutoTune and
/// motor output. Mirrors the desktop flightdeck/pages/tuning.py. Rows the vehicle doesn't have are hidden,
/// so renamed parameters in newer ArduCopter versions are listed under both names.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'common.dart';
import 'param_meta.dart';
import 'theme.dart';
import 'widgets.dart';

/// ArduPilot's "initial tuning parameters" formulas (same as Mission Planner's calculator).
Map<String, double> initialParams(double propIn, int cells, double? hover) {
  final gyro = math.max(20, (289.22 * math.pow(propIn, -0.838)).round()).toDouble();
  double r2(double x) => (x * 100).round() / 100;
  final out = <String, double>{
    'MOT_THST_EXPO': r2((0.15686 * math.log(propIn) + 0.23693).clamp(0.15, 0.80)),
    'INS_GYRO_FILTER': gyro,
    'ATC_RAT_RLL_FLTD': math.max(10, gyro / 2),
    'ATC_RAT_RLL_FLTT': math.max(10, gyro / 2),
    'ATC_RAT_PIT_FLTD': math.max(10, gyro / 2),
    'ATC_RAT_PIT_FLTT': math.max(10, gyro / 2),
    'ATC_RAT_YAW_FLTT': math.max(10, gyro / 2),
    'ATC_RAT_YAW_FLTE': 2,
    'INS_ACCEL_FILTER': 10,
    'MOT_BAT_VOLT_MAX': r2(4.2 * cells),
    'MOT_BAT_VOLT_MIN': r2(3.3 * cells),
    'ATC_THR_MIX_MAN': 0.1,
  };
  if (hover != null) {
    out['PSC_ACCZ_P'] = (hover * 1000).round() / 1000;
    out['PSC_ACCZ_I'] = (2 * hover * 1000).round() / 1000;
  }
  return out;
}

class TunePage extends StatelessWidget {
  final Vehicle v;
  const TunePage(this.v, {super.key});

  @override
  Widget build(BuildContext context) {
    ensureMeta(v.firmware.key);
    Widget gate(Widget w) => ParamsGate(v: v, child: w);
    return SubNavPage(title: 'Tune', pages: [
      ('Starting point', Icons.auto_fix_high, (_) => gate(_Initial(v))),
      ('Rate PIDs', Icons.show_chart, (_) => gate(_rates(v))),
      ('Angle & response', Icons.rotate_90_degrees_ccw, (_) => gate(_angle(v))),
      ('Filters & notch', Icons.graphic_eq, (_) => gate(_filters(v))),
      ('AutoTune', Icons.auto_awesome, (_) => gate(_AutoTune(v))),
      ('Motors & hover', Icons.speed, (_) => gate(_motors(v))),
    ]);
  }
}

class _Initial extends StatefulWidget {
  final Vehicle v;
  const _Initial(this.v);
  @override
  State<_Initial> createState() => _InitialState();
}

class _InitialState extends State<_Initial> {
  double _prop = 5;
  int _cells = 4;

  @override
  Widget build(BuildContext context) {
    final P = widget.v.params;
    final sug = initialParams(_prop, _cells, P['MOT_THST_HOVER']);
    final diff = {for (final e in sug.entries) if (P[e.key] != null && (P[e.key]! - e.value).abs() > 1e-3) e.key: e.value};
    return Section(
      title: 'Starting point for your quad',
      intro: 'ArduPilot\'s recommended first-flight values, calculated from prop size and battery. '
          'Do this before the first hover, then run AutoTune.',
      children: [
        CardBox(title: 'Your setup', children: [
          Row(children: [
            const SizedBox(width: 80, child: Text('Prop size')),
            Expanded(
                child: Slider(value: _prop, min: 2, max: 30, divisions: 56, label: '${_prop.toStringAsFixed(1)} in',
                    onChanged: (x) => setState(() => _prop = x))),
            SizedBox(width: 56, child: Text('${_prop.toStringAsFixed(1)} in')),
          ]),
          Row(children: [
            const SizedBox(width: 80, child: Text('Battery')),
            Expanded(
                child: Slider(value: _cells.toDouble(), min: 1, max: 14, divisions: 13, label: '${_cells}S',
                    onChanged: (x) => setState(() => _cells = x.round()))),
            SizedBox(width: 56, child: Text('$_cells S')),
          ]),
        ]),
        CardBox(title: 'Suggested changes', children: [
          for (final e in sug.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Expanded(child: Text(e.key, style: mono.copyWith(fontSize: 13))),
                SizedBox(
                    width: 70,
                    child: Text(P[e.key] == null ? '—' : fmtParam(P[e.key]!),
                        textAlign: TextAlign.right, style: mono.copyWith(fontSize: 13, color: C.muted))),
                const SizedBox(width: 8),
                SizedBox(
                    width: 70,
                    child: Text(fmtParam(e.value),
                        textAlign: TextAlign.right,
                        style: mono.copyWith(fontSize: 13, color: diff.containsKey(e.key) ? C.warn : C.text))),
              ]),
            ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: Text('${diff.length} differ from the drone', style: const TextStyle(color: C.faint, fontSize: 12))),
            FilledButton(
              onPressed: diff.isEmpty ? null : () => writeWithConfirm(context, widget.v, diff, title: 'Apply starting values?'),
              child: const Text('Apply'),
            ),
          ]),
        ]),
        const Callout('These are conservative starting values, not a finished tune. Hover in Stabilize first; if it '
            'oscillates, lower ATC_RAT_RLL_P / PIT_P by 25% before trying AutoTune.'),
      ],
    );
  }
}

Widget _rates(Vehicle v) => Section(
      title: 'Rate PIDs',
      intro: 'The inner loop that holds the drone\'s rotation rate. AutoTune sets these for you; edit by hand only for '
          'small adjustments.',
      children: [
        for (final (ax, name) in [('RLL', 'Roll'), ('PIT', 'Pitch'), ('YAW', 'Yaw')])
          CardBox(title: '$name rate', children: [
            ParamForm(v: v, rows: [
              PRow('ATC_RAT_${ax}_P', 'P'),
              PRow('ATC_RAT_${ax}_I', 'I'),
              PRow('ATC_RAT_${ax}_D', 'D'),
              PRow('ATC_RAT_${ax}_FF', 'Feed-forward'),
              PRow('ATC_RAT_${ax}_IMAX', 'I max'),
              PRow('ATC_RAT_${ax}_FLTT', 'Target filter (Hz)'),
              PRow('ATC_RAT_${ax}_FLTD', 'D filter (Hz)'),
              PRow('ATC_RAT_${ax}_FLTE', 'Error filter (Hz)'),
            ]),
          ]),
      ],
    );

Widget _angle(Vehicle v) => Section(
      title: 'Angle & response',
      intro: 'How strongly the drone levels itself, and how snappy stick input feels.',
      children: [
        CardBox(title: 'Angle controller', children: [
          ParamForm(v: v, rows: const [
            PRow('ATC_ANG_RLL_P', 'Roll angle P'),
            PRow('ATC_ANG_PIT_P', 'Pitch angle P'),
            PRow('ATC_ANG_YAW_P', 'Yaw angle P'),
            PRow('ATC_INPUT_TC', 'Stick response time'),
            PRow('ATC_ACCEL_R_MAX', 'Roll accel max'),
            PRow('ATC_ACCEL_P_MAX', 'Pitch accel max'),
            PRow('ATC_ACCEL_Y_MAX', 'Yaw accel max'),
            PRow('ANGLE_MAX', 'Max lean angle (cdeg)'),
            PRow('ATC_ANGLE_MAX', 'Max lean angle (deg)'),
          ]),
        ]),
        CardBox(title: 'Acro (rate mode)', children: [
          ParamForm(v: v, rows: const [
            PRow('ACRO_RP_RATE', 'Roll/pitch rate °/s'),
            PRow('ACRO_RP_RATE_TC', 'Roll/pitch rate time constant'),
            PRow('ACRO_Y_RATE', 'Yaw rate °/s'),
            PRow('ACRO_RP_EXPO', 'Roll/pitch expo'),
            PRow('ACRO_Y_EXPO', 'Yaw expo'),
            PRow('ACRO_TRAINER', 'Trainer', options: {0: 'Off', 1: 'Leveling', 2: 'Leveling + limited'}),
          ]),
        ]),
      ],
    );

Widget _filters(Vehicle v) => Section(
      title: 'Filters & harmonic notch',
      intro: 'The notch removes motor noise from the gyro. On a 5" quad it is the biggest single improvement. With '
          'bidirectional DShot, use ESC telemetry mode — it tracks motor RPM exactly.',
      children: [
        CardBox(title: 'Low-pass filters', children: [
          ParamForm(v: v, rows: const [
            PRow('INS_GYRO_FILTER', 'Gyro filter (Hz)'),
            PRow('INS_ACCEL_FILTER', 'Accel filter (Hz)'),
          ]),
        ]),
        CardBox(title: 'Harmonic notch', children: [
          ParamForm(v: v, rows: const [
            PRow('INS_HNTCH_ENABLE', 'Enable', options: {0: 'Off', 1: 'On (reboot, then reload)'}),
            PRow('INS_HNTCH_MODE', 'Tracking',
                options: {0: 'Fixed', 1: 'Throttle', 2: 'RPM sensor', 3: 'ESC telemetry (bidir DShot)', 4: 'In-flight FFT'}),
            PRow('INS_HNTCH_FREQ', 'Base frequency (Hz)'),
            PRow('INS_HNTCH_BW', 'Bandwidth (Hz)'),
            PRow('INS_HNTCH_REF', 'Reference'),
            PRow('INS_HNTCH_ATT', 'Attenuation (dB)'),
            PRow('INS_HNTCH_HMNCS', 'Harmonics (bitmask)'),
            PRow('INS_HNTCH_OPTS', 'Options (bitmask)'),
          ]),
        ]),
        const Callout('To use ESC-telemetry tracking: set SERVO_BLH_BDMASK = 15 (motors 1–4) and SERVO_BLH_POLES = your '
            'motor\'s magnet poles (usually 14), make sure the ESC runs Bluejay/BLHeli_32, reboot, then set mode 3, '
            'frequency ≈ 80 Hz and bandwidth ≈ 40 Hz as a start.'),
      ],
    );

class _AutoTune extends StatefulWidget {
  final Vehicle v;
  const _AutoTune(this.v);
  @override
  State<_AutoTune> createState() => _AutoTuneState();
}

class _AutoTuneState extends State<_AutoTune> {
  int _ch = 7;

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    final cur = [for (var i = 6; i <= 16; i++) if ((v.params['RC${i}_OPTION'] ?? 0).round() == 17) i];
    return Section(
      title: 'AutoTune',
      intro: 'The drone tunes itself in flight with a series of small twitches on each axis.',
      children: [
        CardBox(title: 'Settings', children: [
          ParamForm(v: v, rows: const [
            PRow('AUTOTUNE_AXES', 'Axes', options: {7: 'Roll + pitch + yaw', 3: 'Roll + pitch', 1: 'Roll', 2: 'Pitch', 4: 'Yaw'}),
            PRow('AUTOTUNE_AGGR', 'Aggressiveness (0.05–0.10)'),
          ]),
        ]),
        CardBox(title: 'Switch', children: [
          Text(cur.isEmpty ? 'No channel has AutoTune yet.' : 'AutoTune is on channel ${cur.join(', ')}.',
              style: const TextStyle(color: C.muted)),
          Pick<int>(
            label: 'Put AutoTune on',
            value: _ch,
            items: {for (var i = 6; i <= 12; i++) i: 'Channel $i'},
            onChanged: (x) => setState(() => _ch = x),
          ),
          const Text('Sets RCx_OPTION = 17 (AutoTune) on that channel. Use a 2-position switch.',
              style: TextStyle(color: C.faint, fontSize: 12)),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () {
                final name = 'RC${_ch}_OPTION';
                if (!v.params.containsKey(name)) {
                  toast(context, 'Parameters not loaded yet', error: true);
                  return;
                }
                final old = (v.params[name] ?? 0).round();
                writeWithConfirm(context, v, {name: 17},
                    extra: old != 0 ? 'Channel $_ch currently has option $old, which this replaces.' : null);
              },
              child: const Text('Assign switch'),
            ),
          ),
        ]),
        const Callout('How to run it\n'
            '1. Calm day, open field, full battery.\n'
            '2. Take off in AltHold, climb to about 10–15 m.\n'
            '3. Flip the AutoTune switch on. Let it twitch; only nudge sticks to stay in place (moving sticks pauses it).\n'
            '4. Takes 5–10 min for roll + pitch. When done it holds the new tune.\n'
            '5. Land with the switch still on and disarm — that saves the tune. Landing with the switch off discards it.'),
      ],
    );
  }
}

Widget _motors(Vehicle v) => VehicleBuilder(
      v: v,
      builder: (context) {
        final arm = v.params['MOT_SPIN_ARM'], min = v.params['MOT_SPIN_MIN'];
        return Section(
          title: 'Motors & hover',
          intro: 'Idle speeds and hover throttle. MOT_SPIN_ARM must stay below MOT_SPIN_MIN.',
          children: [
            if (arm != null && min != null && arm >= min)
              Callout('MOT_SPIN_ARM (${fmtParam(arm)}) is not below MOT_SPIN_MIN (${fmtParam(min)}).', kind: CalloutKind.warn),
            CardBox(title: 'Motor output', children: [
              ParamForm(v: v, rows: const [
                PRow('MOT_SPIN_ARM', 'Spin when armed'),
                PRow('MOT_SPIN_MIN', 'Minimum in flight'),
                PRow('MOT_SPIN_MAX', 'Maximum'),
                PRow('MOT_THST_EXPO', 'Thrust curve expo'),
                PRow('MOT_THST_HOVER', 'Hover throttle (learned)'),
                PRow('MOT_HOVER_LEARN', 'Learn hover', options: {0: 'Off', 1: 'Learn', 2: 'Learn and save'}),
                PRow('MOT_PWM_TYPE', 'ESC protocol',
                    options: {0: 'Normal PWM', 1: 'OneShot', 2: 'OneShot125', 4: 'DShot150', 5: 'DShot300', 6: 'DShot600', 7: 'DShot1200'}),
              ]),
            ]),
          ],
        );
      },
    );

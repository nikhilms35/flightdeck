/// Automatic health check of a DataFlash log: a port of the desktop flightdeck/analyzer.py ("Auto Analysis").
/// Each check returns a Finding: ok, warn, fail, info (just facts) or na (no data). Thresholds follow the
/// ArduPilot wiki where it gives one (vibration, EKF, GPS); the rest are conservative rules of thumb.
library;

import 'dart:math' as math;
import 'dataflash.dart';

const levels = ['ok', 'info', 'na', 'warn', 'fail'];
const levelText = {'ok': 'OK', 'info': 'INFO', 'na': 'N/A', 'warn': 'WARN', 'fail': 'FAIL'};

const errSubsys = {
  1: 'Main', 2: 'Radio', 3: 'Compass', 4: 'Optical flow', 5: 'Radio failsafe', 6: 'Battery failsafe', 7: 'GPS failsafe',
  8: 'GCS failsafe', 9: 'Fence failsafe', 10: 'Flight mode change', 11: 'GPS', 12: 'Crash check', 13: 'Flip', 14: 'Autotune',
  15: 'Parachute', 16: 'EKF check', 17: 'EKF failsafe', 18: 'Barometer', 19: 'CPU load watchdog', 20: 'ADS-B failsafe',
  21: 'Terrain data', 22: 'Navigation', 23: 'Terrain failsafe', 24: 'EKF primary changed', 25: 'Thrust loss',
  26: 'Sensor failsafe', 27: 'Leak failsafe', 28: 'Pilot input', 29: 'Vibration failsafe', 30: 'Internal error',
  31: 'Dead-reckoning failsafe',
};
const _errCode = {
  (2, 2): 'radio late frame', (10, 1): 'mode change refused', (11, 2): 'GPS glitch', (12, 1): 'crash detected',
  (12, 2): 'loss of control', (16, 2): 'bad EKF variance', (18, 4): 'baro unhealthy', (25, 1): 'thrust loss detected',
  (22, 2): 'failed to set destination',
};
const seriousErr = {5, 6, 7, 8, 9, 12, 17, 19, 23, 25, 26, 29, 30, 31};
const evArmed = 10, evDisarmed = 11, evAutoArmed = 15;
const _evNames = {54: 'motor emergency stop', 60: 'EKF altitude reset', 62: 'EKF yaw reset', 19: 'GPS lost'};
const _frameMotors = {'QUAD': 4, 'HEXA': 6, 'OCTA': 8, 'OCTAQUAD': 8, 'Y6': 6, 'TRI': 3, 'DODECAHEXA': 12, 'DECA': 10, 'BICOPTER': 2};

typedef Chart = List<(String, String)>;

class Finding {
  final String key, title;
  String level, summary;
  final List<String> details;
  final List<Chart>? charts;
  final double? t;
  Finding(this.key, this.title, this.level, this.summary, [this.details = const [], this.charts, this.t]);
}

class Report {
  final List<Finding> findings;
  final Map<String, String> facts;
  Report(this.findings, this.facts);

  String get verdict => findings.isEmpty ? 'na' : findings.map((f) => f.level).reduce((a, b) => levels.indexOf(a) >= levels.indexOf(b) ? a : b);
  int count(String lv) => findings.where((f) => f.level == lv).length;

  String toMarkdown([String name = '']) {
    final out = <String>['# Log analysis${name.isNotEmpty ? ': $name' : ''}', '',
      '**Verdict: ${levelText[verdict]}** — ${count('fail')} fail, ${count('warn')} warn, ${count('ok')} ok', ''];
    for (final e in facts.entries) {
      out.add('- ${e.key}: ${e.value}');
    }
    out.add('');
    final sorted = [...findings]..sort((a, b) => levels.indexOf(b.level) - levels.indexOf(a.level));
    for (final f in sorted) {
      out.add('## [${levelText[f.level]}] ${f.title}');
      out.add(f.summary);
      out.addAll(f.details.map((d) => '- $d'));
      out.add('');
    }
    return out.join('\n');
  }
}

// ---------------------------------------------------------------- helpers
double _pct(List<double> v, double p) {
  if (v.isEmpty) return double.nan;
  final s = [...v]..sort();
  final k = (s.length - 1) * p / 100;
  final lo = k.floor(), hi = k.ceil();
  return lo == hi ? s[lo] : s[lo] + (s[hi] - s[lo]) * (k - lo);
}

double _max(List<double> v) => v.reduce(math.max);
double _min(List<double> v) => v.reduce(math.min);
double _mean(List<double> v) => v.isEmpty ? double.nan : v.reduce((a, b) => a + b) / v.length;
double _median(List<double> v) => _pct(v, 50);
double _peak(List<double> v) => v.length > 200 ? _pct(v, 99.9) : _max(v);
double _low(List<double> v) => v.length > 200 ? _pct(v, 0.1) : _min(v);

String fmtT(double? t) => t == null ? '—' : '${t ~/ 60}:${(t % 60).toStringAsFixed(1).padLeft(4, '0')}';
String _worst(String a, String b) => levels.indexOf(a) >= levels.indexOf(b) ? a : b;
String _f(double x, [int d = 0]) => x.toStringAsFixed(d);

typedef Iv = List<(double, double)>;

bool _in(double t, Iv iv) {
  for (final (a, b) in iv) {
    if (t >= a && t <= b) return true;
  }
  return false;
}

Iv _runs(List<double> t, List<bool> m) {
  final out = <(double, double)>[];
  double? start;
  for (var i = 0; i < t.length; i++) {
    if (m[i] && start == null) {
      start = t[i];
    } else if (!m[i] && start != null) {
      out.add((start, t[i]));
      start = null;
    }
  }
  if (start != null) out.add((start, t.last));
  return out;
}

Iv armedIntervals(LogData d, double end) {
  var edges = <(double, bool)>[];
  final a = d.col('ARM', 'ArmState');
  if (a != null) {
    edges = [for (var i = 0; i < a.$1.length; i++) (a.$1[i], a.$2[i] != 0)];
  } else {
    final e = d.col('EV', 'Id');
    if (e != null) {
      for (var i = 0; i < e.$1.length; i++) {
        final id = e.$2[i].round();
        if ([evArmed, evAutoArmed, evDisarmed].contains(id)) edges.add((e.$1[i], id != evDisarmed));
      }
    }
  }
  edges.sort((x, y) => x.$1.compareTo(y.$1));
  final out = <(double, double)>[];
  double? start;
  for (final (t, armed) in edges) {
    if (armed && start == null) {
      start = t;
    } else if (!armed && start != null) {
      out.add((start, t));
      start = null;
    }
  }
  if (start != null) out.add((start, end));
  return out;
}

class _Ctx {
  final LogData d;
  late final Map<String, double> params = d.params;
  late final double end = d.end;
  late final Iv armed = armedIntervals(d, end);
  late final double armedTime = armed.fold(0.0, (s, iv) => s + iv.$2 - iv.$1);
  Iv fly = [];
  bool grounded = false;
  late final String frame;
  late final String fwText = d.fwText;

  _Ctx(this.d) {
    final c = d.col('CTUN', 'ThO');
    if (c != null && armed.isNotEmpty) {
      final hover = (params['MOT_THST_HOVER'] ?? 0) > 0 ? params['MOT_THST_HOVER']! : 0.35;
      final thr = math.max(0.05, 0.5 * hover);
      fly = _runs(c.$1, [for (var i = 0; i < c.$1.length; i++) _in(c.$1[i], armed) && c.$2[i] > thr]);
    }
    if (fly.isNotEmpty) {
      final alt = sel('CTUN', 'Alt', 'fly');
      if (alt != null && alt.$2.isNotEmpty) grounded = _pct(alt.$2, 99) - _pct(alt.$2, 1) < 1.0;
    }
    frame = d.texts.map((x) => x.$2).where((x) => x.contains('Frame:')).map((x) => x.split('Frame:')[1].trim()).firstOrNull ?? '';
  }

  /// Values of MSG.field restricted to armed (or flying) time; the whole log if never armed.
  (List<double>, List<double>)? sel(String msg, String fld, [String when = 'armed']) {
    final c = d.col(msg, fld);
    if (c == null) return null;
    final iv = when == 'fly' ? fly : armed;
    if (when == 'all' || iv.isEmpty) {
      if (when == 'fly') return null;
      return (c.$1.toList(), c.$2.toList());
    }
    final t = <double>[], v = <double>[];
    for (var i = 0; i < c.$1.length; i++) {
      if (_in(c.$1[i], iv)) {
        t.add(c.$1[i]);
        v.add(c.$2[i]);
      }
    }
    return (t, v);
  }

  String get scope => armed.isNotEmpty ? 'while armed' : 'over the whole log (never armed)';
}

int _argClosest(List<double> v, double x) {
  var bi = 0;
  var bd = double.infinity;
  for (var i = 0; i < v.length; i++) {
    final dd = (v[i] - x).abs();
    if (dd < bd) {
      bd = dd;
      bi = i;
    }
  }
  return bi;
}

// ---------------------------------------------------------------- checks
Finding _arming(_Ctx c) {
  final reasons = <String, int>{};
  final re = RegExp(r'^MSG: (PreArm|Arm): (.*)');
  for (final (_, x) in c.d.texts) {
    final m = re.firstMatch(x);
    if (m != null) reasons[m.group(2)!] = (reasons[m.group(2)!] ?? 0) + 1;
  }
  final det = (reasons.entries.toList()..sort((a, b) => b.value - a.value)).map((e) => '${e.key}  (×${e.value})').toList();
  if (c.armed.isEmpty) {
    if (reasons.isNotEmpty) return Finding('arming', 'Arming', 'fail', 'The vehicle never armed in this log. The flight controller refused because of:', det);
    return Finding('arming', 'Arming', 'info', 'The vehicle was not armed in this log (bench / USB session).');
  }
  final n = c.armed.length;
  var s = 'Armed $n time${n > 1 ? 's' : ''} for ${_f(c.armedTime / 60, 1)} min in total';
  s += c.fly.isNotEmpty ? ', about ${_f(c.fly.fold(0.0, (a, iv) => a + iv.$2 - iv.$1) / 60, 1)} min of it flying.' : '.';
  if (reasons.isNotEmpty) return Finding('arming', 'Arming', 'info', '$s Arming was refused at least once first:', det);
  return Finding('arming', 'Arming', 'ok', s);
}

Finding _vibration(_Ctx c) {
  final rows = <String>[];
  var level = 'ok';
  final insts = c.d.msgs.keys.where((k) => k.startsWith('VIBE')).toList()..sort();
  if (insts.isEmpty) return Finding('vibe', 'Vibration', 'na', 'No VIBE messages in this log.');
  for (final k in insts) {
    final name = 'IMU${k.contains('[') ? k.substring(5, k.length - 1) : '0'}';
    final peaks = <(String, double, double)>[];
    for (final ax in ['VibeX', 'VibeY', 'VibeZ']) {
      final s = c.sel(k, ax);
      if (s == null || s.$2.isEmpty) continue;
      peaks.add((ax.substring(4), _pct(s.$2, 95), _peak(s.$2)));
    }
    if (peaks.isEmpty) continue;
    final worst = peaks.map((p) => p.$2).reduce(math.max);
    level = _worst(level, worst > 60 ? 'fail' : (worst > 30 ? 'warn' : 'ok'));
    rows.add('$name: ${peaks.map((p) => '${p.$1} ${_f(p.$2, 1)} (peak ${_f(p.$3)})').join(', ')} m/s²');
    final clip = c.sel(k, 'Clip');
    if (clip != null && clip.$2.isNotEmpty) {
      final n = _max(clip.$2) - _min(clip.$2);
      if (n > 0) {
        level = _worst(level, n > 100 ? 'fail' : 'warn');
        rows.add('$name: accelerometer clipped ${_f(n)} times — the sensor hit its ±16 g limit');
      }
    }
  }
  final summ = {
    'ok': 'Vibration is low ${c.scope} (95th percentile under 30 m/s²).',
    'warn': 'Vibration is elevated ${c.scope}. Under 30 m/s² is good; above 30 can disturb altitude and position hold. '
        'Check props for damage/balance, motor bearings and FC soft-mounting.',
    'fail': 'Vibration is too high ${c.scope}. Above 60 m/s² (or clipping) the EKF can lose its altitude estimate and the '
        'copter may climb away or drift. Fix before flying in auto modes.',
  }[level]!;
  return Finding('vibe', 'Vibration', level, summ, rows, [
    [('VIBE', 'VibeX'), ('VIBE', 'VibeY'), ('VIBE', 'VibeZ')],
    [('VIBE', 'Clip')],
  ]);
}

Finding _battery(_Ctx c) {
  final all = c.d.col('BAT', 'Volt');
  if (all == null) return Finding('batt', 'Battery', 'na', 'No BAT messages — no battery monitor is configured (BATT_MONITOR).');
  final vall = all.$2.toList();
  if (_max(vall) < 1.0) {
    return Finding('batt', 'Battery', 'warn',
        'The battery monitor reads 0 V for the whole log. Set BATT_MONITOR and check the voltage divider (BATT_VOLT_MULT), '
        'or the pack was not plugged in (USB only).', const [], [[('BAT', 'Volt')]]);
  }
  final s = c.sel('BAT', 'Volt')!;
  final rest = _median(vall.sublist(0, math.min(vall.length, math.max(5, vall.length ~/ 50))));
  final cc = (c.params['BATT_CELL_COUNT'] ?? 0).round();
  final cells = cc > 0 ? cc : math.max(1, (rest / 4.25).ceil());
  final vmin = s.$2.isNotEmpty ? _low(s.$2) : rest;
  final tmin = s.$2.isNotEmpty ? s.$1[_argClosest(s.$2, vmin)] : null;
  final perMin = vmin / cells, perRest = rest / cells;
  final sag = perRest - perMin;
  final det = ['Start ${_f(rest, 2)} V (${_f(perRest, 2)} V/cell, assumed ${cells}S), lowest ${_f(vmin, 2)} V (${_f(perMin, 2)} V/cell) at ${fmtT(tmin)}'];
  var level = 'ok';
  if (perMin < 3.0) {
    level = 'fail';
    det.add('Dropped below 3.0 V/cell under load — this damages LiPo cells and risks a brownout');
  } else if (perMin < 3.3) {
    level = 'warn';
    det.add('Dropped below 3.3 V/cell under load — land earlier or use a fresher pack');
  }
  if (c.armed.isNotEmpty && sag > 0.5) {
    level = _worst(level, 'warn');
    det.add('Voltage sag ${_f(sag, 2)} V/cell between rest and load — pack may be tired or under-rated (C)');
  }
  if (perRest < 4.0 && c.armed.isNotEmpty) {
    level = _worst(level, 'warn');
    det.add('Pack was not fully charged at the start (${_f(perRest, 2)} V/cell; a charged LiPo is 4.2)');
  }
  final err = c.d.col('ERR', 'Subsys'), code = c.d.col('ERR', 'ECode');
  if (err != null && code != null) {
    final hit = [for (var i = 0; i < err.$1.length; i++) if (err.$2[i] == 6 && code.$2[i] != 0) err.$1[i]];
    if (hit.isNotEmpty) {
      level = _worst(level, 'warn');
      final low = c.params['BATT_LOW_VOLT'] ?? 0;
      det.add('Battery failsafe at ${fmtT(hit.first)}${low > 0 ? ' (BATT_LOW_VOLT ${_f(low, 2)} V = ${_f(low / cells, 2)} V/cell)' : ''}');
      if ((c.params['BATT_FS_VOLTSRC'] ?? 1) == 0 && sag > 0.25) {
        det.add('BATT_FS_VOLTSRC = 0 compares the raw voltage, so normal sag under load trips the failsafe. '
            'Consider BATT_FS_VOLTSRC = 1 (sag-compensated voltage)');
      }
    }
  }
  final cur = c.sel('BAT', 'Curr');
  final tot = c.d.col('BAT', 'CurrTot');
  final charts = <Chart>[[('BAT', 'Volt')]];
  if (cur != null && cur.$2.isNotEmpty && _max(cur.$2) > 0.2) {
    det.add('Current: mean ${_f(_mean(cur.$2), 1)} A, peak ${_f(_peak(cur.$2), 1)} A; used ${tot != null ? _f(_peak(tot.$2.toList())) : '?'} mAh');
    charts.add([('BAT', 'Curr')]);
  } else if (c.armed.isNotEmpty) {
    det.add('No current reading — set BATT_AMP_PERVLT/BATT_CURR_PIN to log mAh used');
  }
  final summ = {'ok': 'Battery voltage stayed healthy.', 'warn': 'Battery needs attention.', 'fail': 'Battery voltage went dangerously low.'}[level]!;
  return Finding('batt', 'Battery', level, summ, det, charts, tmin);
}

Finding _power(_Ctx c) {
  final s = c.sel('POWR', 'Vcc');
  if (s == null || s.$2.isEmpty) return Finding('power', 'Board power (5 V)', 'na', 'This board does not log its 5 V supply (no POWR.Vcc).');
  final lo = _low(s.$2), hi = _peak(s.$2);
  var level = 'ok';
  if (lo < 4.5 || hi > 5.6) {
    level = 'fail';
  } else if (lo < 4.75 || hi > 5.4 || hi - lo > 0.3) {
    level = 'warn';
  }
  final summ = {
    'ok': 'The flight controller\'s 5 V supply was stable.',
    'warn': 'The 5 V supply moved more than it should. Check the BEC / power module and that servos or LEDs are not loading the FC\'s 5 V rail.',
    'fail': 'The 5 V supply went out of range — a brownout risk. Fix the BEC / power module.',
  }[level]!;
  return Finding('power', 'Board power (5 V)', level, summ, ['Vcc ${_f(lo, 2)} – ${_f(hi, 2)} V ${c.scope}'], [[('POWR', 'Vcc')]],
      s.$1[_argClosest(s.$2, _min(s.$2))]);
}

Finding _compass(_Ctx c) {
  final x = c.sel('MAG', 'MagX');
  if (x == null || x.$2.isEmpty) return Finding('compass', 'Compass', 'na', 'No MAG messages — no compass, or compass logging is off.');
  final y = c.sel('MAG', 'MagY')!, z = c.sel('MAG', 'MagZ')!;
  final n = math.min(x.$2.length, math.min(y.$2.length, z.$2.length));
  final mag = [for (var i = 0; i < n; i++) math.sqrt(x.$2[i] * x.$2[i] + y.$2[i] * y.$2[i] + z.$2[i] * z.$2[i])];
  final med = _median(mag);
  final det = ['Field strength median ${_f(med)} mGauss, range ${_f(_min(mag))} – ${_f(_max(mag))}'];
  var level = 'ok';
  if (med < 150 || med > 800) {
    level = 'warn';
    det.add('Field strength is unusual (Earth\'s field is ~250–650 mGauss) — recalibrate, check offsets');
  }
  final h = c.sel('MAG', 'Health');
  if (h != null && h.$2.any((v) => v == 0)) {
    level = 'fail';
    det.add('Compass reported unhealthy during the log');
  }
  if (c.fly.isNotEmpty && c.armed.isNotEmpty) {
    final idle = <double>[], flying = <double>[];
    for (var i = 0; i < n; i++) {
      (_in(x.$1[i], c.fly) ? flying : idle).add(mag[i]);
    }
    if (idle.length > 5 && flying.length > 5) {
      final base = _median(idle);
      final pct = 100 * _pct([for (final f in flying) (f - base).abs()], 95) / base;
      det.add('Field changes by up to ${_f(pct)}% with motors running (interference)');
      if (pct > 50) {
        level = _worst(level, 'fail');
      } else if (pct > 30) {
        level = _worst(level, 'warn');
      }
    }
  }
  final summ = {
    'ok': 'Compass readings look sane.',
    'warn': 'Compass may be affected by interference or a poor calibration. Move it away from power wires/ESCs, then redo calibration and CompassMot.',
    'fail': 'Compass problem — expect toilet-bowling or heading errors in Loiter/Auto. Fix before flying GPS modes.',
  }[level]!;
  return Finding('compass', 'Compass', level, summ, det, [[('MAG', 'MagX'), ('MAG', 'MagY'), ('MAG', 'MagZ')]]);
}

Finding _gps(_Ctx c) {
  final ns = c.sel('GPS', 'NSats');
  if (ns == null || ns.$2.isEmpty) return Finding('gps', 'GPS', 'na', 'No GPS messages — no GPS fitted, or it never sent data.');
  final hd = c.sel('GPS', 'HDop'), st = c.sel('GPS', 'Status');
  final det = ['Satellites ${_min(ns.$2).round()} – ${_max(ns.$2).round()}, HDop ${hd != null && hd.$2.isNotEmpty ? '${_f(_min(hd.$2), 2)} – ${_f(_max(hd.$2), 2)}' : '?'} ${c.scope}'];
  var level = 'ok';
  final nofix = st != null && st.$2.isNotEmpty ? st.$2.where((s) => s < 3).length / st.$2.length : 0.0;
  if (nofix > 0) {
    det.add('No 3D fix for ${_f(nofix * 100)}% of the time');
    level = c.armed.isNotEmpty && nofix > 0.05 ? 'fail' : 'warn';
  }
  if (_min(ns.$2) < 6) {
    level = _worst(level, c.armed.isNotEmpty ? 'fail' : 'warn');
  } else if (_min(ns.$2) < 10 || (hd != null && hd.$2.isNotEmpty && _max(hd.$2) > 2.0)) {
    level = _worst(level, 'warn');
  }
  if (c.armed.isEmpty && level != 'ok') det.add('Not armed: a GPS still acquiring satellites on the bench is normal');
  final summ = {
    'ok': 'GPS had a good fix.',
    'warn': 'GPS quality was marginal — wait longer for satellites before arming, or move the GPS away from the video transmitter / USB / FC.',
    'fail': 'GPS was poor — position modes (Loiter, RTL, Auto) were unreliable.',
  }[level]!;
  return Finding('gps', 'GPS', level, summ, det, [[('GPS', 'NSats')], [('GPS', 'HDop')]]);
}

Finding _ekf(_Ctx c) {
  const names = {'SV': 'velocity', 'SP': 'position', 'SH': 'height', 'SM': 'compass'};
  if (c.d.col('XKF4', 'SV') == null) return Finding('ekf', 'EKF (position estimate)', 'na', 'No XKF4 messages (EKF3 logging off).');
  final det = <String>[];
  var level = 'ok';
  double? tmax;
  var worst = 0.0;
  for (final e in names.entries) {
    final s = c.sel('XKF4', e.key);
    if (s == null || s.$2.isEmpty) continue;
    var t = s.$1, v = s.$2;
    if (c.armed.isEmpty) {
      final t0 = t.first + 15;
      final keep = [for (var i = 0; i < t.length; i++) if (t[i] > t0) i];
      t = [for (final i in keep) t[i]];
      v = [for (final i in keep) v[i]];
      if (v.isEmpty) continue;
    }
    final mx = _peak(v), p99 = _pct(v, 99);
    if (mx > worst) {
      worst = mx;
      tmax = t[_argClosest(v, mx)];
    }
    det.add('${e.value}: peak ${_f(mx, 2)}, 99% under ${_f(p99, 2)}');
    if (p99 > 1.0) {
      level = _worst(level, 'fail');
    } else if (mx > 1.0 || p99 > 0.7) {
      level = _worst(level, 'warn');
    }
  }
  final ev = c.d.col('EV', 'Id');
  if (ev != null) {
    for (final code in [60, 62]) {
      final n = ev.$2.where((x) => x == code).length;
      if (n > 0) {
        det.add('${_evNames[code]} ×$n');
        level = _worst(level, 'warn');
      }
    }
  }
  final summ = {
    'ok': 'EKF innovations stayed low — the sensors agreed with each other.',
    'warn': 'The EKF briefly distrusted a sensor (innovation test ratio near or over 1). Usually compass or GPS; see which line is highest.',
    'fail': 'The EKF repeatedly rejected sensor data — this is what triggers EKF failsafe and uncommanded movement.',
  }[level]!;
  return Finding('ekf', 'EKF (position estimate)', level, summ, det, [
    [('XKF4', 'SV'), ('XKF4', 'SP'), ('XKF4', 'SH'), ('XKF4', 'SM')]
  ], tmax);
}

Finding _attitude(_Ctx c) {
  if (c.fly.isEmpty) return Finding('att', 'Attitude control', 'na', 'Needs a log with flight (armed, throttle above idle).');
  if (c.grounded) {
    return Finding('att', 'Attitude control', 'info',
        'The motors ran but the vehicle never climbed more than 1 m (bench test, or a failed take-off), so this check was skipped.');
  }
  final det = <String>[];
  var level = 'ok';
  double? tworst;
  var eworst = 0.0;
  for (final ax in ['Roll', 'Pitch', 'Yaw']) {
    final des = c.sel('ATT', 'Des$ax', 'fly'), act = c.sel('ATT', ax, 'fly');
    if (des == null || act == null || des.$2.isEmpty) continue;
    final n = math.min(des.$2.length, act.$2.length);
    final err = [for (var i = 0; i < n; i++) (((des.$2[i] - act.$2[i] + 180) % 360 + 360) % 360 - 180).abs()];
    final p95 = _pct(err, 95), mx = _peak(err);
    if (mx > eworst) {
      eworst = mx;
      tworst = des.$1[_argClosest(err, mx)];
    }
    det.add('$ax: error 95% under ${_f(p95, 1)}°, peak ${_f(mx, 1)}°');
    final lim = ax == 'Yaw' ? 2.0 : 1.0;
    if (p95 > 10 * lim || mx > 45) {
      level = _worst(level, 'fail');
    } else if (p95 > 4 * lim || mx > 20 * lim) {
      level = _worst(level, 'warn');
    }
  }
  final summ = {
    'ok': 'The copter followed the requested attitude closely.',
    'warn': 'Attitude tracking is loose. Could be tuning (run AutoTune), a weak motor, or flying at the limit of the frame.',
    'fail': 'The copter did not follow the requested attitude — possible loss of control, motor/ESC failure or very bad tuning. Check the motor outputs at the marked time.',
  }[level]!;
  return Finding('att', 'Attitude control', level, summ, det, [
    [('ATT', 'DesRoll'), ('ATT', 'Roll')],
    [('ATT', 'DesPitch'), ('ATT', 'Pitch')],
  ], tworst);
}

Finding _motors(_Ctx c) {
  if (c.fly.isEmpty) return Finding('motors', 'Motors', 'na', 'Needs a log with flight (armed, throttle above idle).');
  if (c.grounded) {
    return Finding('motors', 'Motors', 'info',
        'The motors ran but the vehicle never climbed more than 1 m (bench test, or a failed take-off), so this check was skipped.');
  }
  final up = c.frame.isNotEmpty ? c.frame.split('/').first.toUpperCase() : '';
  final n = _frameMotors[up] ?? 4;
  var lo = (c.params['MOT_PWM_MIN'] ?? 0) > 0 ? c.params['MOT_PWM_MIN']! : 1000.0;
  var hi = (c.params['MOT_PWM_MAX'] ?? 0) > 0 ? c.params['MOT_PWM_MAX']! : 2000.0;
  if (hi <= lo) {
    lo = 1000;
    hi = 2000;
  }
  final outs = <List<double>>[];
  for (var i = 1; i <= n; i++) {
    final s = c.sel('RCOU', 'C$i', 'fly');
    if (s == null || s.$2.isEmpty) break;
    outs.add([for (final x in s.$2) (x - lo) / (hi - lo)]);
  }
  if (outs.isEmpty) return Finding('motors', 'Motors', 'na', 'No RCOU data while flying.');
  final len = outs.map((o) => o.length).reduce(math.min);
  var satN = 0;
  for (var j = 0; j < len; j++) {
    if (outs.any((o) => o[j] > 0.97)) satN++;
  }
  final sat = len > 0 ? satN / len : 0.0;
  final means = [for (final o in outs) _mean(o)];
  final mxI = means.indexOf(means.reduce(math.max)), mnI = means.indexOf(means.reduce(math.min));
  final spread = means[mxI] - means[mnI];
  final det = [
    '${outs.length} motors (${c.frame.isNotEmpty ? c.frame : 'frame not logged, assumed quad'}); average output '
        '${[for (var i = 0; i < means.length; i++) 'M${i + 1} ${_f(means[i] * 100)}%'].join(', ')}',
    'At least one motor at full output ${_f(sat * 100, 1)}% of flying time',
  ];
  var level = sat > 0.10 ? 'fail' : (sat > 0.02 ? 'warn' : 'ok');
  if (spread > 0.08) {
    level = _worst(level, spread > 0.15 ? 'fail' : 'warn');
    det.add('M${mxI + 1} works ${_f(spread * 100)}% harder than M${mnI + 1}');
  }
  final hov = c.params['MOT_THST_HOVER'];
  if (hov != null && hov > 0) {
    det.add('Learned hover throttle ${_f(hov * 100)}%${hov > 0.6 ? ' — underpowered, little headroom' : ''}');
    if (hov > 0.6) level = _worst(level, 'warn');
  }
  final summ = {
    'ok': 'Motors had headroom and shared the load evenly.',
    'warn': 'Motors are near their limits or unevenly loaded. An imbalance usually means the centre of gravity is off, a motor is twisted, or a prop/motor is weaker than the others.',
    'fail': 'Motors saturated or were badly unbalanced — the copter is at risk of losing control. Check props, motors and ESCs, and the weight.',
  }[level]!;
  return Finding('motors', 'Motors', level, summ, det, [
    [for (var i = 1; i <= math.min(n, 8); i++) ('RCOU', 'C$i')]
  ]);
}

Finding _radio(_Ctx c) {
  final lq = c.sel('RSSI', 'RXLQ');
  final det = <String>[];
  var level = 'ok';
  if (lq != null && lq.$2.isNotEmpty && _max(lq.$2) > 0) {
    final mn = _min(lq.$2);
    det.add('Link quality ${_f(mn)} – ${_f(_max(lq.$2))}% ${c.scope}');
    if (c.armed.isNotEmpty) level = mn < 30 ? 'fail' : (mn < 60 ? 'warn' : 'ok');
  } else {
    final r = c.sel('RSSI', 'RXRSSI');
    if (r == null || r.$2.isEmpty) return Finding('radio', 'RC link', 'na', 'No RSSI data.');
    det.add('RSSI ${_f(_min(r.$2), 2)} – ${_f(_max(r.$2), 2)} (no link-quality value logged)');
  }
  final err = c.d.col('ERR', 'Subsys'), code = c.d.col('ERR', 'ECode');
  if (err != null && code != null) {
    final n = [for (var i = 0; i < err.$2.length; i++) if (err.$2[i] == 5 && code.$2[i] != 0) i].length;
    if (n > 0) {
      level = 'fail';
      det.add('Radio failsafe triggered $n time(s)');
    }
  }
  final summ = {
    'ok': 'The RC link was solid.',
    'warn': 'The RC link dipped. Check antenna placement and orientation, and the packet rate / range.',
    'fail': 'The RC link was lost or nearly lost.',
  }[level]!;
  return Finding('radio', 'RC link', level, summ, det, [[('RSSI', 'RXLQ')], [('RSSI', 'RXRSSI')]]);
}

Finding _cpu(_Ctx c) {
  final load = c.sel('PM', 'Load', 'all');
  if (load == null || load.$2.isEmpty) return Finding('cpu', 'CPU and scheduler', 'na', 'No PM messages.');
  final det = ['CPU load peak ${_f(_max(load.$2) / 10)}%'];
  var level = _max(load.$2) > 900 ? 'warn' : 'ok';
  final ie = c.d.col('PM', 'InE');
  if (ie != null && ie.$2.any((x) => x > 0)) {
    level = 'fail';
    det.add('Internal error flags 0x${_max(ie.$2.toList()).round().toRadixString(16).toUpperCase()} — report this to ArduPilot with the log');
  }
  final nlon = c.d.col('PM', 'NLon'), nl = c.d.col('PM', 'NL');
  if (nlon != null && nl != null) {
    final s = nl.$2.fold(0.0, (a, b) => a + b);
    if (s > 0) {
      final pct = 100 * nlon.$2.fold(0.0, (a, b) => a + b) / s;
      det.add('Long (late) main loops ${_f(pct, 2)}%');
      if (pct > 5) level = _worst(level, 'warn');
    }
  }
  final dp = c.d.col('DSF', 'Dp');
  if (dp != null && _peak(dp.$2.toList()) > 0) {
    final n = _peak(dp.$2.toList()).round();
    det.add('$n log messages dropped${n > 500 ? ' — log storage too slow; reduce LOG_BITMASK' : ''}');
    if (n > 500) level = _worst(level, 'warn');
  }
  final summ = {
    'ok': 'The flight controller kept up.',
    'warn': 'The flight controller was busy or had to drop log data.',
    'fail': 'The firmware reported an internal error.',
  }[level]!;
  return Finding('cpu', 'CPU and scheduler', level, summ, det, [[('PM', 'Load')]]);
}

Finding _errors(_Ctx c) {
  final err = c.d.col('ERR', 'Subsys'), code = c.d.col('ERR', 'ECode');
  final rows = <String>[];
  var level = 'ok';
  double? first;
  if (err != null && code != null) {
    for (var i = 0; i < err.$1.length && i < code.$2.length; i++) {
      final t = err.$1[i], s = err.$2[i].round(), e = code.$2[i].round();
      final nm = errSubsys[s] ?? 'subsystem $s';
      if (e == 0) {
        rows.add('${fmtT(t)}  $nm: cleared');
        continue;
      }
      final what = s == 10
          ? 'switch to ${c.d.firmware.modes[e] ?? e} refused'
          : (_errCode[(s, e)] ?? (nm.toLowerCase().contains('failsafe') && e == 1 ? 'triggered' : 'code $e'));
      rows.add('${fmtT(t)}  $nm: $what');
      level = _worst(level, seriousErr.contains(s) ? 'fail' : 'warn');
      first ??= t;
    }
  }
  final ev = c.d.col('EV', 'Id');
  if (ev != null) {
    for (var i = 0; i < ev.$1.length; i++) {
      if (ev.$2[i].round() == 54) {
        rows.add('${fmtT(ev.$1[i])}  Motor emergency stop');
        level = _worst(level, 'warn');
      }
    }
  }
  if (rows.isEmpty) return Finding('errors', 'Errors and failsafes', 'ok', 'No errors or failsafes were logged.');
  final summ = {'ok': 'Only cleared events.', 'warn': 'The flight controller logged warnings.', 'fail': 'Failsafes or serious errors happened in this log.'}[level]!;
  return Finding('errors', 'Errors and failsafes', level, summ, rows.take(40).toList(), null, first);
}

Finding _filters(_Ctx c) {
  if (c.params.isEmpty) return Finding('filters', 'Gyro filtering', 'na', 'No parameters in this log.');
  if (!c.params.containsKey('INS_HNTCH_ENABLE')) return Finding('filters', 'Gyro filtering', 'na', 'Not applicable for this firmware.');
  final det = ['INS_GYRO_FILTER ${_f(c.params['INS_GYRO_FILTER'] ?? 0)} Hz'];
  if ((c.params['INS_HNTCH_ENABLE'] ?? 0) < 1) {
    return Finding('filters', 'Gyro filtering', 'warn',
        'The harmonic notch filter is off. On multirotors it removes motor noise from the gyros and allows a tighter tune — '
        'set it up with a throttle- or ESC-telemetry-based notch.', det);
  }
  det.add('Harmonic notch on, ${_f(c.params['INS_HNTCH_FREQ'] ?? 0)} Hz, mode ${_f(c.params['INS_HNTCH_MODE'] ?? 0)}');
  return Finding('filters', 'Gyro filtering', 'ok', 'The harmonic notch filter is enabled.', det);
}

Finding _integrity(_Ctx c) {
  final bb = c.d.badBytes, bt = c.d.badTime;
  if (bb == 0 && bt == 0) return Finding('integrity', 'Log file', 'ok', 'The log file is intact.');
  return Finding('integrity', 'Log file', bb > 2000 || bt > 50 ? 'warn' : 'info',
      'Parts of this log are corrupted (common with on-board SPI flash when the battery is unplugged while it is still writing, '
      'or when the flash is nearly full). Peaks are computed robustly, but values near the damaged parts may be wrong.',
      ['$bb corrupt bytes skipped, $bt records with impossible timestamps dropped']);
}

final _checks = <(String, String, Finding Function(_Ctx))>[
  ('integrity', 'Log file', _integrity),
  ('arming', 'Arming', _arming),
  ('errors', 'Errors and failsafes', _errors),
  ('vibe', 'Vibration', _vibration),
  ('batt', 'Battery', _battery),
  ('power', 'Board power (5 V)', _power),
  ('motors', 'Motors', _motors),
  ('att', 'Attitude control', _attitude),
  ('ekf', 'EKF (position estimate)', _ekf),
  ('compass', 'Compass', _compass),
  ('gps', 'GPS', _gps),
  ('radio', 'RC link', _radio),
  ('cpu', 'CPU and scheduler', _cpu),
  ('filters', 'Gyro filtering', _filters),
];

Report analyze(LogData d) {
  final c = _Ctx(d);
  final findings = <Finding>[];
  for (final (key, title, chk) in _checks) {
    try {
      findings.add(chk(c));
    } catch (e) {
      findings.add(Finding(key, title, 'na', 'Could not run this check: $e'));
    }
  }
  if (c.armed.isEmpty) {
    for (final f in findings) {
      if (['gps', 'ekf', 'batt', 'compass'].contains(f.key) && ['warn', 'fail'].contains(f.level)) {
        f.level = 'info';
        f.summary = 'Never armed, so this is only informational: ${f.summary[0].toLowerCase()}${f.summary.substring(1)}';
      }
    }
  }
  final facts = <String, String>{};
  if (c.fwText.isNotEmpty) facts['Firmware'] = c.fwText;
  if (c.frame.isNotEmpty) facts['Frame'] = c.frame;
  facts['Log length'] = '${_f(c.end / 60, 1)} min';
  facts['Armed'] = c.armed.isNotEmpty ? '${_f(c.armedTime / 60, 1)} min' : 'never';
  final alt = c.sel('CTUN', 'Alt', 'fly');
  if (alt != null && alt.$2.isNotEmpty) facts['Max altitude'] = '${_f(_max(alt.$2), 1)} m above home';
  final modes = <String>[];
  for (final (_, m) in d.modes) {
    if (modes.isEmpty || modes.last != m) modes.add(m);
  }
  if (modes.isNotEmpty) facts['Modes'] = modes.take(15).join(' → ') + (modes.length > 15 ? ' …' : '');
  return Report(findings, facts);
}

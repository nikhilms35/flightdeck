/// Live graphs: vibration meters and strip charts of any telemetry channel, sampled at 10 Hz in the background
/// so the history is there when the page opens. Mirrors the desktop flightdeck/pages/graphs.py.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'theme.dart';
import 'widgets.dart';

const _hz = 10;
const _keep = _hz * 600; // 10 minutes

typedef _Get = double Function(VehicleState s);

// (group, name, unit, getter)
final List<(String, String, String, _Get)> channels = [
  ('Attitude', 'Roll', '°', (s) => s.roll * 180 / math.pi),
  ('Attitude', 'Pitch', '°', (s) => s.pitch * 180 / math.pi),
  ('Attitude', 'Heading', '°', (s) => s.heading.toDouble()),
  ('Flight', 'Altitude', 'm', (s) => s.altRel),
  ('Flight', 'Climb rate', 'm/s', (s) => s.climb),
  ('Flight', 'Ground speed', 'm/s', (s) => s.groundspeed),
  ('Flight', 'Throttle', '%', (s) => s.throttle.toDouble()),
  ('Battery', 'Voltage', 'V', (s) => s.battV),
  ('Battery', 'Current', 'A', (s) => math.max(s.battA, 0)),
  ('Battery', 'Used', 'mAh', (s) => s.battMah < 0 ? double.nan : s.battMah.toDouble()),
  ('Vibration', 'Vibe X', 'm/s²', (s) => s.vibeX),
  ('Vibration', 'Vibe Y', 'm/s²', (s) => s.vibeY),
  ('Vibration', 'Vibe Z', 'm/s²', (s) => s.vibeZ),
  ('GPS', 'Satellites', '', (s) => s.sats.toDouble()),
  ('GPS', 'HDOP', '', (s) => s.hdop < 50 ? s.hdop : double.nan),
  ('Radio', 'RC link', '%', (s) => s.rcCount > 0 && s.rcRssi != 255 ? s.rcRssi / 2.54 : double.nan),
  for (var i = 0; i < 8; i++) ('Radio', 'RC ${i + 1}', 'µs', (s) => s.rc[i] == 0 ? double.nan : s.rc[i].toDouble()),
  for (var i = 0; i < 4; i++) ('Motors', 'Motor ${i + 1}', 'µs', (s) => s.servo[i] == 0 ? double.nan : s.servo[i].toDouble()),
];

/// Background sampler, started once from main().
class GraphData {
  final t = ListQueue<double>();
  final List<ListQueue<double>> bufs = [for (final _ in channels) ListQueue<double>()];
  final _start = DateTime.now();
  Timer? _timer;

  void start(Vehicle v) {
    _timer ??= Timer.periodic(const Duration(milliseconds: 1000 ~/ _hz), (_) {
      if (!v.state.connected) return;
      t.add(DateTime.now().difference(_start).inMilliseconds / 1000);
      for (var i = 0; i < channels.length; i++) {
        bufs[i].add(channels[i].$4(v.state));
      }
      if (t.length > _keep) {
        t.removeFirst();
        for (final b in bufs) {
          b.removeFirst();
        }
      }
    });
  }

  void clear() {
    t.clear();
    for (final b in bufs) {
      b.clear();
    }
  }
}

final graphData = GraphData();

class GraphsPage extends StatefulWidget {
  final Vehicle v;
  const GraphsPage(this.v, {super.key});
  @override
  State<GraphsPage> createState() => _GraphsPageState();
}

class _GraphsPageState extends State<GraphsPage> {
  final Set<int> _sel = {3, 7, 0}; // Altitude, Voltage, Roll
  int _window = 60;
  Timer? _redraw;

  @override
  void initState() {
    super.initState();
    _redraw = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _redraw?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.v.state;
    return Scaffold(
      appBar: AppBar(title: const Text('Live graphs'), actions: [
        PopupMenuButton<int>(
          tooltip: 'Time window',
          initialValue: _window,
          onSelected: (x) => setState(() => _window = x),
          itemBuilder: (_) => [for (final s in [30, 60, 120, 300, 600]) PopupMenuItem(value: s, child: Text(s >= 60 ? '${s ~/ 60} min' : '$s s'))],
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Center(child: Text(_window >= 60 ? '${_window ~/ 60} min' : '$_window s'))),
        ),
        IconButton(tooltip: 'Choose channels', icon: const Icon(Icons.playlist_add_check), onPressed: () => _choose(context)),
        IconButton(tooltip: 'Clear', icon: const Icon(Icons.delete_sweep), onPressed: () => setState(graphData.clear)),
      ]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        Row(children: [
          for (final (axis, x, clip) in [('X', st.vibeX, st.clip[0]), ('Y', st.vibeY, st.clip[1]), ('Z', st.vibeZ, st.clip[2])])
            Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: _vibe(axis, st.connected ? x : null, clip))),
        ]),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('Vibration below 30 m/s² is good. Above 30, check prop balance, motor bearings and FC soft-mounting. '
              'Any clipping means the accelerometer is saturating.', style: TextStyle(color: C.faint, fontSize: 12)),
        ),
        if (graphData.t.isEmpty)
          const Padding(padding: EdgeInsets.all(30), child: Center(child: Text('No data yet — connect to the vehicle.', style: TextStyle(color: C.faint)))),
        for (final i in (_sel.toList()..sort())) _chart(i),
      ]),
    );
  }

  Widget _vibe(String axis, double? x, int clip) {
    final (col, txt) = x == null ? (C.muted, '') : x < 30 ? (C.ok, '✓ Good') : x < 60 ? (C.warn, '! High') : (C.danger, '✕ Too high');
    return Tile('VIBE $axis', x == null ? '—' : x.toStringAsFixed(1), 'm/s²', color: x == null ? null : col, sub: x == null ? null : '$txt · $clip clips');
  }

  Widget _chart(int i) {
    final (_, name, unit, _) = channels[i];
    final ts = graphData.t;
    final ys = graphData.bufs[i];
    final last = ys.isNotEmpty ? ys.last : double.nan;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: C.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
          const Spacer(),
          Text(last.isNaN ? '—' : '${last.toStringAsFixed(last.abs() >= 100 ? 0 : 2)} $unit', style: mono.copyWith(color: C.accentHi)),
          IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 16, color: C.faint),
              onPressed: () => setState(() => _sel.remove(i))),
        ]),
        SizedBox(height: 120, child: CustomPaint(size: Size.infinite, painter: LinePainter(ts.toList(), ys.toList(), _window.toDouble()))),
      ]),
    );
  }

  Future<void> _choose(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.75,
          builder: (ctx, sc) {
            String? group;
            final tiles = <Widget>[];
            for (var i = 0; i < channels.length; i++) {
              final c = channels[i];
              if (c.$1 != group) {
                group = c.$1;
                tiles.add(Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
                    child: Text(group.toUpperCase(), style: const TextStyle(color: C.faint, fontSize: 11, fontWeight: FontWeight.w700))));
              }
              tiles.add(CheckboxListTile(
                dense: true,
                value: _sel.contains(i),
                title: Text('${c.$2}${c.$3.isNotEmpty ? '  (${c.$3})' : ''}'),
                onChanged: (on) {
                  setS(() => on == true ? _sel.add(i) : _sel.remove(i));
                  setState(() {});
                },
              ));
            }
            return ListView(controller: sc, children: tiles);
          },
        ),
      ),
    );
  }
}

/// Simple line chart: x = time (s), last [window] seconds, auto-scaled y with min/max labels.
class LinePainter extends CustomPainter {
  final List<double> t, y;
  final double window;
  final Color color;
  final List<(double, Color)> marks; // vertical event lines at time t
  /// (yLo, yHi, tStart, tEnd) to share one scale between several lines; null = auto.
  (double, double, double, double)? fixedRange;
  bool grid;
  LinePainter(this.t, this.y, this.window, {this.color = C.accentHi, this.marks = const [], this.grid = true});

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = C.border
      ..strokeWidth = 1;
    if (this.grid) {
      for (var k = 0; k <= 4; k++) {
        final yy = size.height * k / 4;
        canvas.drawLine(Offset(0, yy), Offset(size.width, yy), grid);
      }
    }
    if (t.isEmpty) return;
    final fr = fixedRange;
    final tEnd = fr?.$4 ?? t.last, tStart = fr?.$3 ?? (window > 0 ? tEnd - window : t.first);
    var lo = double.infinity, hi = -double.infinity;
    var i0 = 0;
    while (i0 < t.length && t[i0] < tStart) {
      i0++;
    }
    for (var i = i0; i < y.length; i++) {
      final v = y[i];
      if (v.isNaN) continue;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    if (fr != null) {
      lo = fr.$1;
      hi = fr.$2;
    }
    if (lo == double.infinity) return;
    if (hi - lo < 1e-6) {
      hi += 0.5;
      lo -= 0.5;
    }
    final pad = (hi - lo) * 0.08;
    hi += pad;
    lo -= pad;
    final span = math.max(tEnd - tStart, 1e-6);
    double px(double tt) => (tt - tStart) / span * size.width;
    double py(double v) => size.height - (v - lo) / (hi - lo) * size.height;
    for (final (mt, mc) in marks) {
      if (mt < tStart || mt > tEnd) continue;
      canvas.drawLine(Offset(px(mt), 0), Offset(px(mt), size.height), Paint()
        ..color = mc.withAlpha(150)
        ..strokeWidth = 1.2);
    }
    final path = Path();
    var pen = false;
    // Thin out to about 2 points per pixel.
    final step = math.max(1, ((y.length - i0) / (size.width * 2)).floor());
    for (var i = i0; i < y.length; i += step) {
      final v = y[i];
      if (v.isNaN) {
        pen = false;
        continue;
      }
      final o = Offset(px(t[i]), py(v));
      if (pen) {
        path.lineTo(o.dx, o.dy);
      } else {
        path.moveTo(o.dx, o.dy);
        pen = true;
      }
    }
    canvas.drawPath(path, Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6);
    void label(String s, double yy) {
      final tp = TextPainter(text: TextSpan(text: s, style: const TextStyle(color: C.faint, fontSize: 10)), textDirection: TextDirection.ltr)..layout();
      tp.paint(canvas, Offset(2, yy));
    }

    String f(double v) => v.abs() >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(v.abs() >= 10 ? 1 : 2);
    if (this.grid) {
      label(f(hi), 1);
      label(f(lo), size.height - 13);
    }
  }

  @override
  bool shouldRepaint(LinePainter o) => true;
}

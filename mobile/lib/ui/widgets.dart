/// Shared widgets: vehicle-driven rebuilds, telemetry tiles, the attitude indicator and confirm dialogs.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'theme.dart';

/// Rebuilds whenever the vehicle reports a change (throttled to ~10 Hz by Vehicle).
class VehicleBuilder extends StatelessWidget {
  final Vehicle v;
  final WidgetBuilder builder;
  const VehicleBuilder({super.key, required this.v, required this.builder});

  @override
  Widget build(BuildContext context) =>
      StreamBuilder<void>(stream: v.changes, builder: (context, _) => builder(context));
}

class Tile extends StatelessWidget {
  final String label;
  final String value;
  final String unit;
  final String? sub;
  final Color? color;
  const Tile(this.label, this.value, this.unit, {super.key, this.sub, this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(color: C.surface2, borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: C.faint, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
            Text(value, style: mono.copyWith(fontSize: 20, fontWeight: FontWeight.w700, color: color ?? C.text)),
            const SizedBox(width: 3),
            Text(unit, style: const TextStyle(color: C.muted, fontSize: 11)),
          ]),
        ),
        if (sub != null)
          Text(sub!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 10)),
      ]),
    );
  }
}

Future<bool> confirm(BuildContext context,
    {required String title, required String body, required String action, bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: C.accent) : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// Round artificial horizon with a heading readout.
class AttitudeIndicator extends StatelessWidget {
  final double roll, pitch; // radians
  final int heading;
  final double size;
  const AttitudeIndicator({super.key, required this.roll, required this.pitch, required this.heading, this.size = 120});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _HorizonPainter(roll, pitch, heading)),
      );
}

class _HorizonPainter extends CustomPainter {
  final double roll, pitch;
  final int heading;
  _HorizonPainter(this.roll, this.pitch, this.heading);

  @override
  void paint(Canvas canvas, Size s) {
    final c = Offset(s.width / 2, s.height / 2);
    final r = s.width / 2;
    final clip = Path()..addOval(Rect.fromCircle(center: c, radius: r));
    canvas.save();
    canvas.clipPath(clip);
    // pixels per degree of pitch
    final ppd = r / 35;
    canvas.translate(c.dx, c.dy);
    canvas.rotate(-roll);
    final dy = pitch * 180 / math.pi * ppd;
    canvas.drawRect(Rect.fromLTRB(-2 * r, -3 * r + dy, 2 * r, dy), Paint()..color = const Color(0xFF1C4E80));
    canvas.drawRect(Rect.fromLTRB(-2 * r, dy, 2 * r, 3 * r + dy), Paint()..color = const Color(0xFF5A3A1E));
    final line = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(-2 * r, dy), Offset(2 * r, dy), line);
    final thin = Paint()
      ..color = Colors.white70
      ..strokeWidth = 1;
    for (var p = -30; p <= 30; p += 10) {
      if (p == 0) continue;
      final y = dy - p * ppd;
      final w = r * 0.25;
      canvas.drawLine(Offset(-w, y), Offset(w, y), thin);
    }
    canvas.restore();

    // fixed aircraft symbol
    final sym = Paint()
      ..color = C.accentHi
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(c.dx - r * 0.5, c.dy), Offset(c.dx - r * 0.15, c.dy), sym);
    canvas.drawLine(Offset(c.dx + r * 0.15, c.dy), Offset(c.dx + r * 0.5, c.dy), sym);
    canvas.drawCircle(c, 3, Paint()..color = C.accentHi);
    // bezel
    canvas.drawCircle(c, r - 1, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = C.borderHi);
    // heading
    final tp = TextPainter(
      text: TextSpan(text: '${heading.toString().padLeft(3, '0')}°', style: mono.copyWith(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
      textDirection: TextDirection.ltr,
    )..layout();
    final box = Rect.fromCenter(center: Offset(c.dx, s.height - 14), width: tp.width + 10, height: tp.height + 4);
    canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(4)), Paint()..color = Colors.black54);
    tp.paint(canvas, Offset(box.left + 5, box.top + 2));
  }

  @override
  bool shouldRepaint(_HorizonPainter o) => o.roll != roll || o.pitch != pitch || o.heading != heading;
}

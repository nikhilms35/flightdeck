/// Building blocks shared by the Setup, Tune, Ports and other pages: section scaffolds, cards, callouts,
/// a parameter form with Write / Revert, a "load parameters first" gate and the motor diagram.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'param_meta.dart';
import 'theme.dart';
import 'widgets.dart';

/// Scrollable page body with a heading and intro text.
class Section extends StatelessWidget {
  final String title;
  final String? intro;
  final List<Widget> children;
  const Section({super.key, required this.title, this.intro, required this.children});

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
        children: [
          Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          if (intro != null) ...[
            const SizedBox(height: 4),
            Text(intro!, style: const TextStyle(color: C.muted)),
          ],
          const SizedBox(height: 12),
          for (final c in children) Padding(padding: const EdgeInsets.only(bottom: 12), child: c),
        ],
      );
}

class CardBox extends StatelessWidget {
  final String? title;
  final List<Widget> children;
  const CardBox({super.key, this.title, required this.children});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: C.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: C.border)),
        // List tiles paint their ripple on the nearest Material; without this the card's colour hides it.
        child: Material(
          type: MaterialType.transparency,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (title != null) ...[
              Text(title!.toUpperCase(),
                  style: const TextStyle(color: C.faint, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1)),
              const SizedBox(height: 10),
            ],
            ...children,
          ]),
        ),
      );
}

enum CalloutKind { info, warn, danger, ok }

class Callout extends StatelessWidget {
  final String text;
  final CalloutKind kind;
  const Callout(this.text, {super.key, this.kind = CalloutKind.info});

  @override
  Widget build(BuildContext context) {
    final (fg, bg) = switch (kind) {
      CalloutKind.info => (C.text, C.surface2),
      CalloutKind.warn => (C.warn, C.warnSoft),
      CalloutKind.danger => (C.danger, C.dangerSoft),
      CalloutKind.ok => (C.ok, C.okSoft),
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: fg.withAlpha(60))),
      child: Text(text, style: TextStyle(color: kind == CalloutKind.info ? C.muted : fg, fontSize: 13)),
    );
  }
}

void toast(BuildContext context, String msg, {bool error = false, bool ok = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? C.dangerSoft : (ok ? C.okSoft : null),
    duration: const Duration(seconds: 5),
  ));
}

/// Writes parameters with a confirmation, reporting the result. Returns true if all were confirmed.
Future<bool> writeWithConfirm(BuildContext context, Vehicle v, Map<String, double> ch,
    {String title = 'Write parameters?', String? extra, bool reboot = false}) async {
  if (!v.state.connected) {
    toast(context, 'Not connected', error: true);
    return false;
  }
  if (ch.isEmpty) {
    toast(context, 'Nothing to change');
    return false;
  }
  final lines = ch.entries
      .map((e) => '${e.key}: ${v.params[e.key] != null ? fmtParam(v.params[e.key]!) : '—'} → ${fmtParam(e.value)}')
      .join('\n');
  final ok = await confirm(context,
      title: title,
      body: '$lines${extra != null ? '\n\n$extra' : ''}${reboot ? '\n\nThe flight controller reboots afterwards.' : ''}',
      action: reboot ? 'Write & reboot' : 'Write');
  if (!ok || !context.mounted) return false;
  final failed = await v.writeParams(ch);
  if (!context.mounted) return failed.isEmpty;
  if (failed.isEmpty) {
    if (reboot) await v.reboot();
    if (context.mounted) toast(context, 'Wrote ${ch.length} parameter${ch.length == 1 ? '' : 's'}${reboot ? ' · rebooting' : ''}', ok: true);
    return true;
  }
  toast(context, 'Not confirmed by the vehicle: ${failed.join(', ')}', error: true);
  return false;
}

/// Shows its child only once parameters are loaded; otherwise a prompt to load them.
class ParamsGate extends StatelessWidget {
  final Vehicle v;
  final Widget child;
  const ParamsGate({super.key, required this.v, required this.child});

  @override
  Widget build(BuildContext context) => VehicleBuilder(
        v: v,
        builder: (context) {
          if (v.params.isNotEmpty && !v.paramsLoading) return child;
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.tune, size: 40, color: C.faint),
                const SizedBox(height: 10),
                Text(
                  !v.state.connected
                      ? 'Connect to the vehicle first.'
                      : v.paramsLoading
                          ? 'Loading parameters… ${v.paramsReceived} / ${v.paramCount > 0 ? v.paramCount : '?'}'
                          : 'This page needs the vehicle\'s parameters.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: C.muted),
                ),
                const SizedBox(height: 12),
                if (v.paramsLoading)
                  SizedBox(
                      width: 200,
                      child: LinearProgressIndicator(
                          value: v.paramCount > 0 ? v.paramsReceived / v.paramCount : null, color: C.accent))
                else
                  FilledButton(onPressed: v.state.connected ? () => v.fetchParams() : null, child: const Text('Load parameters')),
              ]),
            ),
          );
        },
      );
}

/// One row of a [ParamForm]: a number field, or a dropdown when [options] is given (or the parameter
/// descriptions list options).
class PRow {
  final String name;
  final String label;
  final Map<int, String>? options;
  final int decimals;
  const PRow(this.name, this.label, {this.options, this.decimals = 2});
}

/// Editable parameters with live values. Rows the vehicle doesn't have are hidden.
class ParamForm extends StatefulWidget {
  final Vehicle v;
  final List<PRow> rows;
  final String writeLabel;
  final bool reboot;
  const ParamForm({super.key, required this.v, required this.rows, this.writeLabel = 'Write', this.reboot = false});
  @override
  State<ParamForm> createState() => _ParamFormState();
}

class _ParamFormState extends State<ParamForm> {
  final Map<String, double> _pending = {};

  Vehicle get v => widget.v;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: currentMeta,
        builder: (context, meta, _) => VehicleBuilder(
          v: v,
          builder: (context) {
            final rows = widget.rows.where((r) => v.params.isEmpty || v.params.containsKey(r.name)).toList();
            if (rows.isEmpty) {
              return const Text('This vehicle has none of these parameters.', style: TextStyle(color: C.faint));
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final r in rows) _row(context, r, meta[r.name]),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(
                  child: Text(_pending.isEmpty ? '' : '${_pending.length} unsaved',
                      style: const TextStyle(color: C.warn, fontSize: 12)),
                ),
                if (_pending.isNotEmpty)
                  TextButton(onPressed: () => setState(_pending.clear), child: const Text('Revert')),
                const SizedBox(width: 4),
                FilledButton(
                  onPressed: _pending.isEmpty
                      ? null
                      : () async {
                          final ok = await writeWithConfirm(context, v, Map.of(_pending), reboot: widget.reboot);
                          if (ok && mounted) setState(_pending.clear);
                        },
                  child: Text(widget.writeLabel),
                ),
              ]),
            ]);
          },
        ),
      );

  Widget _row(BuildContext context, PRow r, ParamMeta? m) {
    final cur = v.params[r.name];
    final val = _pending[r.name] ?? cur;
    final changed = _pending.containsKey(r.name);
    final opts = r.options?.map((k, x) => MapEntry(k.toDouble(), x)) ?? (m != null && m.values.isNotEmpty ? m.values : null);
    String show(double? x) {
      if (x == null) return '—';
      final o = opts?[x];
      return o ?? '${fmtParam(x)}${m?.units.isNotEmpty == true ? ' ${m!.units}' : ''}';
    }

    return InkWell(
      onTap: cur == null ? null : () => _edit(context, r, m, opts, val!),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.label),
              Text(r.name, style: mono.copyWith(color: C.faint, fontSize: 11)),
            ]),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(show(val),
                textAlign: TextAlign.right,
                style: mono.copyWith(
                    fontSize: 14, color: changed ? C.warn : C.text, fontWeight: changed ? FontWeight.w700 : null)),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right, size: 18, color: C.faint),
        ]),
      ),
    );
  }

  Future<void> _edit(BuildContext context, PRow r, ParamMeta? m, Map<double, String>? opts, double val) async {
    double? result;
    if (opts != null) {
      final entries = opts.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
      result = await showModalBottomSheet<double>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: entries.length > 6 ? 0.7 : 0.45,
          builder: (ctx, sc) => ListView(controller: sc, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(r.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            if (m?.doc.isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(m!.doc, style: const TextStyle(color: C.muted, fontSize: 13)),
              ),
            for (final e in entries)
              ListTile(
                title: Text(e.value),
                trailing: e.key == val ? const Icon(Icons.check, color: C.accentHi) : Text(fmtParam(e.key), style: mono.copyWith(color: C.faint)),
                onTap: () => Navigator.pop(ctx, e.key),
              ),
          ]),
        ),
      );
    } else {
      final ctl = TextEditingController(text: fmtParam(val));
      result = await showDialog<double>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(r.label),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (m?.doc.isNotEmpty == true) Text(m!.doc, style: const TextStyle(color: C.muted, fontSize: 13)),
            if (m?.range.isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Range ${m!.range} ${m.units}', style: const TextStyle(color: C.faint, fontSize: 12)),
              ),
            const SizedBox(height: 10),
            TextField(
              controller: ctl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              style: mono.copyWith(fontSize: 18),
              decoration: InputDecoration(suffixText: m?.units, helperText: r.name),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(ctl.text.trim())), child: const Text('Set')),
          ],
        ),
      );
    }
    if (result == null) return;
    setState(() {
      if ((result! - (v.params[r.name] ?? double.nan)).abs() < 1e-7) {
        _pending.remove(r.name);
      } else {
        _pending[r.name] = result;
      }
    });
  }
}

/// Simple labelled dropdown.
class Pick<T> extends StatelessWidget {
  final String label;
  final T value;
  final Map<T, String> items;
  final ValueChanged<T> onChanged;
  const Pick({super.key, required this.label, required this.value, required this.items, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final its = Map.of(items);
    if (!its.containsKey(value)) its[value] = '$value';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(child: Text(label)),
        DropdownButton<T>(
          value: value,
          isDense: true,
          underline: const SizedBox.shrink(),
          items: [for (final e in its.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (x) {
            if (x != null) onChanged(x);
          },
        ),
      ]),
    );
  }
}

/// Top-down multirotor with ArduPilot motor-test letters, output numbers and spin directions
/// (same layouts as the desktop MotorDiagram, from AP_MotorsMatrix).
class MotorLayout {
  /// (FRAME_CLASS, FRAME_TYPE) -> [(letter, output, angle from nose clockwise, ccw)]
  static const Map<(int, int), List<(String, int, double, bool)>> layouts = {
    (1, 1): [('A', 1, 45, true), ('B', 4, 135, false), ('C', 2, -135, true), ('D', 3, -45, false)],
    (1, 0): [('A', 3, 0, false), ('B', 1, 90, true), ('C', 4, 180, false), ('D', 2, -90, true)],
    (1, 12): [('A', 2, 45, true), ('B', 1, 135, false), ('C', 3, -135, true), ('D', 4, -45, false)],
    (1, 18): [('A', 2, 45, false), ('B', 1, 135, true), ('C', 3, -135, false), ('D', 4, -45, true)],
    (2, 1): [('A', 5, 30, true), ('B', 1, 90, false), ('C', 4, 150, true), ('D', 6, -150, false), ('E', 2, -90, true), ('F', 3, -30, false)],
    (2, 0): [('A', 1, 0, false), ('B', 4, 60, true), ('C', 6, 120, false), ('D', 2, 180, true), ('E', 3, -120, false), ('F', 5, -60, true)],
    (3, 1): [('A', 1, 22.5, false), ('B', 3, 67.5, true), ('C', 8, 112.5, false), ('D', 4, 157.5, true),
      ('E', 2, -157.5, false), ('F', 6, -112.5, true), ('G', 7, -67.5, false), ('H', 5, -22.5, true)],
  };
  static const Map<(int, int), String> names = {
    (1, 1): 'Quad X', (1, 0): 'Quad +', (1, 12): 'Quad X (Betaflight order)', (1, 18): 'Quad X (Betaflight order, reversed)',
    (2, 1): 'Hexa X', (2, 0): 'Hexa +', (3, 1): 'Octa X',
  };
  static const Map<int, int> motorCount = {1: 4, 2: 6, 3: 8, 4: 8, 5: 6, 7: 3, 12: 12, 14: 10};

  static bool supported(int fc, int ft) => layouts.containsKey((fc, ft));
  static List<(String, int, double, bool)> layout(int fc, int ft) => layouts[(fc, ft)] ?? layouts[(1, 1)]!;

  static String positionName(double angle) {
    final a = (angle + 360) % 360;
    const n = ['front', 'front-right', 'right', 'rear-right', 'rear', 'rear-left', 'left', 'front-left'];
    return n[(((a + 22.5) % 360) ~/ 45)];
  }

  static List<String> letters(int fc, int ft) {
    if (supported(fc, ft)) return [for (final m in layout(fc, ft)) m.$1];
    final n = motorCount[fc] ?? 4;
    return [for (var i = 0; i < n; i++) String.fromCharCode(65 + i)];
  }
}

class MotorDiagram extends StatelessWidget {
  final int frameClass, frameType;
  final String? active;
  final double size;
  const MotorDiagram({super.key, required this.frameClass, required this.frameType, this.active, this.size = 240});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _MotorPainter(MotorLayout.layout(frameClass, frameType), active)),
      );
}

class _MotorPainter extends CustomPainter {
  final List<(String, int, double, bool)> motors;
  final String? active;
  _MotorPainter(this.motors, this.active);

  @override
  void paint(Canvas canvas, Size sz) {
    final w = sz.width, h = sz.height;
    final c = Offset(w / 2, h / 2 + 6);
    final n = motors.length;
    final s = math.min(w, h - 20) * (n <= 4 ? 0.34 : 0.37);
    final r = math.min(s * 0.30, math.pi * s / n * 0.8);
    Offset pos(double a) => Offset(c.dx + s * math.sin(a * math.pi / 180), c.dy - s * math.cos(a * math.pi / 180));
    final arm = Paint()
      ..color = C.borderHi
      ..strokeWidth = n <= 4 ? 8 : 6
      ..strokeCap = StrokeCap.round;
    for (final m in motors) {
      canvas.drawLine(c, pos(m.$3), arm);
    }
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: 40, height: 56), const Radius.circular(8)),
        Paint()..color = C.raised);
    final nose = Path()
      ..moveTo(c.dx, c.dy - 24)
      ..lineTo(c.dx - 8, c.dy - 10)
      ..lineTo(c.dx + 8, c.dy - 10)
      ..close();
    canvas.drawPath(nose, Paint()..color = C.accent);
    _text(canvas, 'FRONT', Offset(w / 2, 7), C.muted, 10, bold: true);
    for (final m in motors) {
      final p = pos(m.$3);
      final on = active == m.$1;
      canvas.drawCircle(p, r, Paint()..color = on ? C.accentSoft : C.surface2);
      canvas.drawCircle(p, r, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = on ? C.accent : C.borderHi);
      final col = m.$4 ? C.ok : C.warn;
      final ar = r * 0.78;
      final rect = Rect.fromCircle(center: p, radius: ar);
      // Flutter angles are clockwise from +x; draw a 240° arc ending in an arrowhead in the spin direction.
      final start = -30 * math.pi / 180;
      final sweep = (m.$4 ? -240 : 240) * math.pi / 180;
      canvas.drawArc(rect, start, sweep, false, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = col);
      final ea = start + sweep;
      final e = Offset(p.dx + ar * math.cos(ea), p.dy + ar * math.sin(ea));
      final tang = ea + (m.$4 ? -math.pi / 2 : math.pi / 2);
      final hs = math.max(4.0, r * 0.18);
      final tip = Offset(e.dx + hs * math.cos(tang), e.dy + hs * math.sin(tang));
      final nrm = Offset(math.cos(tang + math.pi / 2), math.sin(tang + math.pi / 2)) * (hs * 0.7);
      canvas.drawPath(
          Path()
            ..moveTo(tip.dx, tip.dy)
            ..lineTo(e.dx + nrm.dx, e.dy + nrm.dy)
            ..lineTo(e.dx - nrm.dx, e.dy - nrm.dy)
            ..close(),
          Paint()..color = col);
      _text(canvas, m.$1, p.translate(0, -5), on ? C.accentHi : C.text, r * 0.55, bold: true);
      _text(canvas, 'M${m.$2}', p.translate(0, r * 0.38), C.muted, math.max(9, r * 0.28));
    }
  }

  void _text(Canvas canvas, String t, Offset center, Color col, double size, {bool bold = false}) {
    final tp = TextPainter(
      text: TextSpan(text: t, style: TextStyle(color: col, fontSize: size, fontWeight: bold ? FontWeight.w800 : FontWeight.normal)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(_MotorPainter o) => o.active != active || o.motors != motors;
}

/// Horizontal bar for an RC channel, with optional calibration min/max marks.
class ChannelBar extends StatelessWidget {
  final String label;
  final int value;
  final int? lo, hi;
  const ChannelBar(this.label, this.value, {super.key, this.lo, this.hi});

  @override
  Widget build(BuildContext context) {
    double f(int x) => ((x - 800) / 1400).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        SizedBox(width: 82, child: Text(label, style: const TextStyle(fontSize: 12))),
        Expanded(
          child: LayoutBuilder(builder: (context, c) {
            final w = c.maxWidth;
            return SizedBox(
              height: 18,
              child: Stack(children: [
                Container(decoration: BoxDecoration(color: C.surface2, borderRadius: BorderRadius.circular(4))),
                if (lo != null && hi != null && hi! > lo!)
                  Positioned(
                    left: f(lo!) * w,
                    width: (f(hi!) - f(lo!)) * w,
                    top: 0,
                    bottom: 0,
                    child: Container(color: C.accentSoft),
                  ),
                if (value > 0)
                  Positioned(
                    left: 0,
                    width: f(value) * w,
                    top: 4,
                    bottom: 4,
                    child: Container(decoration: BoxDecoration(color: C.accent, borderRadius: BorderRadius.circular(3))),
                  ),
              ]),
            );
          }),
        ),
        SizedBox(
            width: 48,
            child: Text(value > 0 ? '$value' : '—', textAlign: TextAlign.right, style: mono.copyWith(fontSize: 12))),
      ]),
    );
  }
}

/// List of sub-pages on the left (tablet) or as a menu (phone), like the desktop's Setup / Tune navigation.
class SubNavPage extends StatelessWidget {
  final String title;
  final List<(String, IconData, WidgetBuilder)> pages;
  final String? footer;
  const SubNavPage({super.key, required this.title, required this.pages, this.footer});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: ListView(children: [
          for (final p in pages)
            ListTile(
              leading: Icon(p.$2, color: C.muted),
              title: Text(p.$1),
              trailing: const Icon(Icons.chevron_right, color: C.faint),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (ctx) => Scaffold(appBar: AppBar(title: Text(p.$1)), body: p.$3(ctx))),
              ),
            ),
          if (footer != null)
            Padding(padding: const EdgeInsets.all(16), child: Text(footer!, style: const TextStyle(color: C.faint, fontSize: 12))),
        ]),
      );
}

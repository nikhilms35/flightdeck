/// Logs: list, download and erase the flight controller's onboard logs, keep them on the phone, share them,
/// and open one to see the automatic analysis, a flight-recorder timeline and plots of any field.
/// Mirrors the desktop flightdeck/pages/logs.py, analyzer.py and timeline.py.
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/analyzer.dart';
import '../core/dataflash.dart';
import '../core/vehicle.dart';
import 'common.dart';
import 'graphs_page.dart' show LinePainter;
import 'theme.dart';
import 'widgets.dart';

Future<Directory> logDir() async {
  final d = Directory('${(await getApplicationDocumentsDirectory()).path}/logs');
  await d.create(recursive: true);
  return d;
}

String _size(int b) => b > 1e6 ? '${(b / 1e6).toStringAsFixed(1)} MB' : '${(b / 1e3).toStringAsFixed(0)} kB';

class LogsPage extends StatefulWidget {
  final Vehicle v;
  const LogsPage(this.v, {super.key});
  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  List<LogEntry>? _remote;
  bool _listing = false;
  final Set<int> _sel = {};
  String? _job;
  bool _cancel = false;
  List<File> _local = [];

  Vehicle get v => widget.v;

  @override
  void initState() {
    super.initState();
    _loadLocal();
  }

  Future<void> _loadLocal() async {
    final d = await logDir();
    final files = d.listSync().whereType<File>().where((f) => f.path.endsWith('.bin')).toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    if (mounted) setState(() => _local = files);
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Logs'),
            bottom: const TabBar(tabs: [Tab(text: 'On the drone'), Tab(text: 'On this phone')]),
          ),
          body: TabBarView(children: [_remoteTab(context), _localTab(context)]),
        ),
      );

  Widget _remoteTab(BuildContext context) => VehicleBuilder(
        v: v,
        builder: (context) {
          final r = _remote;
          return Column(children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Expanded(
                  child: Text(
                    _job ?? (r == null ? 'Tap Refresh to list the logs on the flight controller.' : '${r.length} logs · ${_sel.length} selected'),
                    style: const TextStyle(color: C.muted),
                  ),
                ),
                FilledButton.tonal(
                  onPressed: v.state.connected && !_listing && _job == null ? _list : null,
                  child: _listing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Refresh'),
                ),
              ]),
            ),
            if (!v.state.connected) const Callout('Connect to the flight controller first.'),
            if (v.state.connected)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Text('Over Wi-Fi or ELRS, downloading is slow (a few kB/s). A USB OTG cable is much faster.',
                    style: TextStyle(color: C.faint, fontSize: 12)),
              ),
            Expanded(
              child: ListView(children: [
                for (final e in (r ?? <LogEntry>[]).reversed)
                  CheckboxListTile(
                    value: _sel.contains(e.id),
                    onChanged: _job != null ? null : (on) => setState(() => on == true ? _sel.add(e.id) : _sel.remove(e.id)),
                    title: Text('Log ${e.id}'),
                    subtitle: Text(
                        '${_size(e.size)}${e.timeUtc > 0 ? ' · ${DateTime.fromMillisecondsSinceEpoch(e.timeUtc * 1000).toLocal().toString().substring(0, 16)}' : ''}'),
                  ),
              ]),
            ),
            if (r != null && r.isNotEmpty)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(children: [
                    TextButton(
                      style: TextButton.styleFrom(foregroundColor: C.danger),
                      onPressed: _job == null ? () => _erase(context) : null,
                      child: const Text('Erase all'),
                    ),
                    const Spacer(),
                    if (_job != null) OutlinedButton(onPressed: () => _cancel = true, child: const Text('Cancel')),
                    if (_job == null)
                      OutlinedButton(
                          onPressed: () => setState(() {
                                _sel.clear();
                                _sel.add(r.last.id);
                              }),
                          child: const Text('Latest')),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _sel.isEmpty || _job != null ? null : () => _download(context),
                      child: Text('Download ${_sel.length}'),
                    ),
                  ]),
                ),
              ),
          ]);
        },
      );

  Widget _localTab(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(child: Text('${_local.length} logs saved on the phone', style: const TextStyle(color: C.muted))),
            OutlinedButton.icon(onPressed: () => _import(context), icon: const Icon(Icons.file_open), label: const Text('Open file')),
          ]),
        ),
        Expanded(
          child: _local.isEmpty
              ? const Center(child: Text('Download a log from the drone, or open a .bin file.', style: TextStyle(color: C.faint)))
              : ListView(children: [
                  for (final f in _local)
                    ListTile(
                      leading: const Icon(Icons.description, color: C.muted),
                      title: Text(f.uri.pathSegments.last),
                      subtitle: Text('${_size(f.lengthSync())} · ${f.statSync().modified.toString().substring(0, 16)}'),
                      onTap: () => _open(context, f.path, f.uri.pathSegments.last),
                      trailing: PopupMenuButton<String>(
                        onSelected: (a) async {
                          if (a == 'share') {
                            await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], subject: f.uri.pathSegments.last));
                          } else if (a == 'delete') {
                            if (await confirm(context, title: 'Delete this log?', body: f.uri.pathSegments.last, action: 'Delete')) {
                              await f.delete();
                              _loadLocal();
                            }
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'share', child: Text('Share / save')),
                          PopupMenuItem(value: 'delete', child: Text('Delete')),
                        ],
                      ),
                    ),
                ]),
        ),
      ]);

  Future<void> _list() async {
    setState(() => _listing = true);
    final logs = await v.listLogs();
    if (!mounted) return;
    setState(() {
      _listing = false;
      _remote = logs;
      _sel.removeWhere((id) => !logs.any((l) => l.id == id));
    });
  }

  Future<void> _download(BuildContext context) async {
    final todo = _remote!.where((e) => _sel.contains(e.id)).toList();
    _cancel = false;
    final dir = await logDir();
    var ok = 0;
    String? lastPath;
    for (final e in todo) {
      final sw = Stopwatch()..start();
      setState(() => _job = 'Log ${e.id}: starting…');
      final data = await v.downloadLog(e.id, e.size, cancelled: () => _cancel, progress: (got, total) {
        final rate = got / (sw.elapsedMilliseconds / 1000 + 0.001);
        final left = rate > 0 ? (total - got) / rate : 0;
        if (mounted) {
          setState(() => _job = 'Log ${e.id}: ${(100 * got / total).toStringAsFixed(0)}% · ${(rate / 1000).toStringAsFixed(1)} kB/s · '
              '${left > 90 ? '${(left / 60).toStringAsFixed(0)} min' : '${left.toStringAsFixed(0)} s'} left');
        }
      });
      if (data == null) break;
      final stamp = e.timeUtc > 0
          ? DateTime.fromMillisecondsSinceEpoch(e.timeUtc * 1000).toLocal().toString().substring(0, 16).replaceAll(RegExp('[: ]'), '-')
          : DateTime.now().toString().substring(0, 16).replaceAll(RegExp('[: ]'), '-');
      lastPath = '${dir.path}/log_${e.id.toString().padLeft(3, '0')}_$stamp.bin';
      await File(lastPath).writeAsBytes(data);
      ok++;
    }
    if (!mounted) return;
    setState(() => _job = null);
    await _loadLocal();
    if (!context.mounted) return;
    toast(context, ok == todo.length ? 'Downloaded $ok log${ok == 1 ? '' : 's'}' : (_cancel ? 'Cancelled' : 'Download failed after $ok — link too lossy?'),
        ok: ok == todo.length, error: ok < todo.length && !_cancel);
    if (ok == 1 && todo.length == 1 && lastPath != null) _open(context, lastPath, lastPath.split('/').last);
  }

  Future<void> _erase(BuildContext context) async {
    if (v.state.armed) {
      toast(context, 'Disarm first', error: true);
      return;
    }
    if (!await confirm(context,
        title: 'Erase all logs on the drone?', body: 'This deletes every log on the flight controller. It can\'t be undone.', action: 'Erase', danger: true)) {
      return;
    }
    v.eraseLogs();
    setState(() {
      _remote = [];
      _sel.clear();
    });
    if (context.mounted) toast(context, 'Erase sent. Refresh in a few seconds.');
  }

  Future<void> _import(BuildContext context) async {
    try {
      final files = await FilePicker.pickFiles(dialogTitle: 'Open a log (.bin)');
      if (files.isEmpty) return;
      final bytes = await files.first.xFile.readAsBytes();
      final dir = await logDir();
      final path = '${dir.path}/${files.first.name.endsWith('.bin') ? files.first.name : '${files.first.name}.bin'}';
      await File(path).writeAsBytes(bytes);
      await _loadLocal();
      if (context.mounted) _open(context, path, files.first.name);
    } catch (e) {
      if (context.mounted) toast(context, 'Could not open: $e', error: true);
    }
  }

  void _open(BuildContext context, String path, String name) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => LogViewer(path: path, name: name, fallback: v.firmware.key)));
}

// ============================ viewer ============================
class _Loaded {
  final LogData d;
  final Report r;
  _Loaded(this.d, this.r);
}

class LogViewer extends StatefulWidget {
  final String path, name, fallback;
  const LogViewer({super.key, required this.path, required this.name, required this.fallback});
  @override
  State<LogViewer> createState() => _LogViewerState();
}

class _LogViewerState extends State<LogViewer> {
  _Loaded? _l;
  String? _err;
  final List<List<(String, String)>> _plots = [];

  @override
  void initState() {
    super.initState();
    final path = widget.path;
    Isolate.run(() {
      final d = parseDataflash(File(path).readAsBytesSync());
      return _Loaded(d, analyze(d));
    }).then((l) {
      if (mounted) setState(() => _l = l);
    }, onError: (e) {
      if (mounted) setState(() => _err = '$e');
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = _l;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.name, overflow: TextOverflow.ellipsis),
          actions: [
            if (l != null)
              IconButton(
                tooltip: 'Copy report',
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: l.r.toMarkdown(widget.name)));
                  toast(context, 'Report copied');
                },
              ),
            IconButton(
              tooltip: 'Share log',
              icon: const Icon(Icons.share),
              onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(widget.path)], subject: widget.name)),
            ),
          ],
          bottom: const TabBar(tabs: [Tab(text: 'Analysis'), Tab(text: 'Timeline'), Tab(text: 'Plot')]),
        ),
        body: _err != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Could not read this log: $_err', style: const TextStyle(color: C.danger))))
            : l == null
                ? const Center(child: Column(mainAxisSize: MainAxisSize.min, children: [CircularProgressIndicator(), SizedBox(height: 12), Text('Reading log…')]))
                : TabBarView(children: [_analysis(context, l), _timeline(l.d), _plot(context, l.d)]),
      ),
    );
  }

  static Color _lc(String lv) => switch (lv) { 'ok' => C.ok, 'warn' => C.warn, 'fail' => C.danger, _ => C.muted };

  Widget _analysis(BuildContext context, _Loaded l) {
    final r = l.r;
    final sorted = [...r.findings]..sort((a, b) => levels.indexOf(b.level) - levels.indexOf(a.level));
    return ListView(padding: const EdgeInsets.all(12), children: [
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: _lc(r.verdict).withAlpha(120))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Verdict: ${levelText[r.verdict]}', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: _lc(r.verdict))),
          Text('${r.count('fail')} fail · ${r.count('warn')} warn · ${r.count('ok')} ok', style: const TextStyle(color: C.muted)),
          const SizedBox(height: 8),
          for (final e in r.facts.entries)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text.rich(TextSpan(children: [
                TextSpan(text: '${e.key}: ', style: const TextStyle(color: C.faint)),
                TextSpan(text: e.value),
              ]), style: const TextStyle(fontSize: 13)),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      for (final f in sorted)
        Card(
          color: C.surface,
          margin: const EdgeInsets.only(bottom: 8),
          child: ExpansionTile(
            initiallyExpanded: f.level == 'fail',
            leading: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: _lc(f.level).withAlpha(40), borderRadius: BorderRadius.circular(6)),
              child: Text(levelText[f.level]!, style: TextStyle(color: _lc(f.level), fontSize: 11, fontWeight: FontWeight.w800)),
            ),
            title: Text(f.title),
            subtitle: Text(f.summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: C.muted)),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(f.summary, style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 6),
              for (final dd in f.details) Text('• $dd', style: const TextStyle(fontSize: 12, color: C.muted)),
              if (f.t != null) Text('Time of interest: ${fmtT(f.t)}', style: const TextStyle(fontSize: 12, color: C.faint)),
              if (f.charts != null)
                for (final ch in f.charts!)
                  if (ch.any((m) => l.d.col(m.$1, m.$2) != null))
                    Padding(padding: const EdgeInsets.only(top: 8), child: _chart(l.d, ch, mark: f.t)),
            ],
          ),
        ),
    ]);
  }

  static const _series = [C.accentHi, Color(0xFF4FA3FF), C.ok, C.warn, Color(0xFFB57BFF), Color(0xFF3FD0C9), Color(0xFFFF8FB1), Color(0xFFC9D14A)];

  Widget _chart(LogData d, List<(String, String)> fields, {double? mark, double height = 140, List<(double, Color)> events = const [], String? title}) {
    final lines = <(Float64List, Float64List, Color, String)>[];
    for (var i = 0; i < fields.length; i++) {
      final c = d.col(fields[i].$1, fields[i].$2);
      if (c != null) lines.add((c.$1, c.$2, _series[i % _series.length], '${fields[i].$1}.${fields[i].$2}'));
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(color: C.surface2, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (title != null) Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        Wrap(spacing: 10, children: [
          for (final ln in lines) Text('● ${ln.$4}', style: TextStyle(color: ln.$3, fontSize: 11)),
        ]),
        SizedBox(
          height: height,
          child: CustomPaint(
            size: Size.infinite,
            painter: _MultiPainter(lines, d.end, [if (mark != null) (mark, C.danger), ...events]),
          ),
        ),
      ]),
    );
  }

  List<(double, Color)> _events(LogData d) {
    final out = <(double, Color)>[];
    final arm = d.col('ARM', 'ArmState');
    if (arm != null) {
      for (var i = 0; i < arm.$1.length; i++) {
        out.add((arm.$1[i], C.muted));
      }
    }
    final err = d.col('ERR', 'Subsys'), code = d.col('ERR', 'ECode');
    if (err != null && code != null) {
      for (var i = 0; i < err.$1.length && i < code.$2.length; i++) {
        if (code.$2[i] != 0) out.add((err.$1[i], seriousErr.contains(err.$2[i].round()) ? C.danger : C.warn));
      }
    }
    return out;
  }

  Widget _timeline(LogData d) {
    final p = d.params;
    final mot = <(int, int)>[];
    for (final e in p.entries) {
      final m = RegExp(r'^SERVO(\d+)_FUNCTION$').firstMatch(e.key);
      if (m != null && e.value >= 33 && e.value <= 40) mot.add((int.parse(m.group(1)!), e.value.round() - 32));
    }
    mot.sort((a, b) => a.$2.compareTo(b.$2));
    final motCh = mot.isEmpty ? [1, 2, 3, 4] : [for (final m in mot) m.$1];
    int rc(String k, int dflt) => (p['RCMAP_$k'] ?? dflt).round();
    final ev = _events(d);
    final charts = <(String, List<(String, String)>)>[
      ('Altitude (m) · DAlt = wanted', [('CTUN', 'DAlt'), ('CTUN', 'Alt')]),
      ('Battery voltage (V)', [('BAT', 'Volt')]),
      ('Current (A)', [('BAT', 'Curr')]),
      ('Roll (°) · Des = wanted', [('ATT', 'DesRoll'), ('ATT', 'Roll')]),
      ('Pitch (°) · Des = wanted', [('ATT', 'DesPitch'), ('ATT', 'Pitch')]),
      ('Motor outputs (µs)', [for (final c in motCh) ('RCOU', 'C$c')]),
      ('Pilot sticks (µs): throttle, pitch, roll', [('RCIN', 'C${rc('THROTTLE', 3)}'), ('RCIN', 'C${rc('PITCH', 2)}'), ('RCIN', 'C${rc('ROLL', 1)}')]),
      ('Vibration (m/s²) · 30 = too high', [('VIBE', 'VibeX'), ('VIBE', 'VibeY'), ('VIBE', 'VibeZ')]),
    ];
    final modes = <(double, String)>[];
    for (final m in d.modes) {
      if (modes.isEmpty || modes.last.$2 != m.$2) modes.add(m);
    }
    return ListView(padding: const EdgeInsets.all(12), children: [
      if (modes.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(spacing: 6, runSpacing: 4, children: [
            for (final m in modes) Pill('${fmtT(m.$1)} ${m.$2}', fg: C.text),
          ]),
        ),
      const Text('Grey lines: arm / disarm. Amber / red lines: errors and failsafes.', style: TextStyle(color: C.faint, fontSize: 12)),
      const SizedBox(height: 8),
      for (final c in charts)
        if (c.$2.any((f) => d.col(f.$1, f.$2) != null))
          Padding(padding: const EdgeInsets.only(bottom: 8), child: _chart(d, c.$2, title: c.$1, events: ev, height: 120)),
      const SizedBox(height: 8),
      const Text('Messages', style: TextStyle(fontWeight: FontWeight.w600)),
      for (final t in d.texts.take(400))
        Text('${fmtT(t.$1)}  ${t.$2}', style: mono.copyWith(fontSize: 11, color: t.$2.startsWith('ERR') ? C.warn : C.muted)),
    ]);
  }

  static const _presets = {
    'Vibration': [[('VIBE', 'VibeX'), ('VIBE', 'VibeY'), ('VIBE', 'VibeZ')], [('VIBE', 'Clip')]],
    'Battery': [[('BAT', 'Volt')], [('BAT', 'Curr')], [('BAT', 'CurrTot')]],
    'Roll: desired vs actual': [[('ATT', 'DesRoll'), ('ATT', 'Roll')]],
    'Pitch: desired vs actual': [[('ATT', 'DesPitch'), ('ATT', 'Pitch')]],
    'Yaw: desired vs actual': [[('ATT', 'DesYaw'), ('ATT', 'Yaw')]],
    'Altitude': [[('CTUN', 'DAlt'), ('CTUN', 'Alt')], [('CTUN', 'ThO')]],
    'RC input': [[('RCIN', 'C1'), ('RCIN', 'C2'), ('RCIN', 'C3'), ('RCIN', 'C4')]],
    'Motor outputs': [[('RCOU', 'C1'), ('RCOU', 'C2'), ('RCOU', 'C3'), ('RCOU', 'C4')]],
    'GPS': [[('GPS', 'NSats')], [('GPS', 'HDop')]],
  };

  Widget _plot(BuildContext context, LogData d) => ListView(padding: const EdgeInsets.all(12), children: [
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in _presets.entries)
            ActionChip(
              label: Text(e.key),
              onPressed: () => setState(() {
                _plots
                  ..clear()
                  ..addAll(e.value);
              }),
            ),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          FilledButton.tonalIcon(onPressed: () => _pickField(context, d), icon: const Icon(Icons.add), label: const Text('Add field')),
          const SizedBox(width: 8),
          if (_plots.isNotEmpty) TextButton(onPressed: () => setState(_plots.clear), child: const Text('Clear')),
        ]),
        const SizedBox(height: 8),
        if (_plots.isEmpty) const Text('Pick a preset or add any logged field.', style: TextStyle(color: C.faint)),
        for (final p in _plots) Padding(padding: const EdgeInsets.only(bottom: 8), child: _chart(d, p, height: 160)),
      ]);

  Future<void> _pickField(BuildContext context, LogData d) async {
    final all = d.fieldNames;
    var q = '';
    final pick = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final list = all.where((n) => n.toLowerCase().contains(q.toLowerCase())).take(300).toList();
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.85,
            builder: (ctx, sc) => Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  autofocus: true,
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'e.g. BAT.Volt, RCOU, VIBE', isDense: true),
                  onChanged: (s) => setS(() => q = s.trim()),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  controller: sc,
                  itemCount: list.length,
                  itemBuilder: (_, i) => ListTile(dense: true, title: Text(list[i], style: mono), onTap: () => Navigator.pop(ctx, list[i])),
                ),
              ),
            ]),
          );
        },
      ),
    );
    if (pick == null) return;
    final dot = pick.lastIndexOf('.');
    final f = (pick.substring(0, dot), pick.substring(dot + 1));
    setState(() {
      if (_plots.length >= 6) _plots.removeAt(0);
      _plots.add([f]);
    });
  }
}

class _MultiPainter extends CustomPainter {
  final List<(Float64List, Float64List, Color, String)> lines;
  final double end;
  final List<(double, Color)> marks;
  _MultiPainter(this.lines, this.end, this.marks);

  @override
  void paint(Canvas canvas, Size size) {
    // Each line drawn with a shared y-scale over the whole log.
    var lo = double.infinity, hi = -double.infinity;
    for (final l in lines) {
      for (final v in l.$2) {
        if (v.isFinite) {
          if (v < lo) lo = v;
          if (v > hi) hi = v;
        }
      }
    }
    if (lo == double.infinity) return;
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final p = LinePainter(l.$1, l.$2, 0, color: l.$3, marks: i == 0 ? marks : const [], grid: i == 0);
      p.fixedRange = (lo, hi, 0.0, end);
      p.paint(canvas, size);
    }
  }

  @override
  bool shouldRepaint(_MultiPainter o) => o.lines != lines;
}

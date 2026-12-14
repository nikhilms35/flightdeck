/// Parameters: search, read the descriptions, change values and write them to the vehicle, like the desktop
/// Params page. Changes are staged first and written together, each one checked against the value read back.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'param_meta.dart';
import 'theme.dart';
import 'widgets.dart';

class ParamsPage extends StatefulWidget {
  final Vehicle v;
  const ParamsPage(this.v, {super.key});
  @override
  State<ParamsPage> createState() => _ParamsPageState();
}

class _ParamsPageState extends State<ParamsPage> {
  String _q = '';
  bool _onlyChanged = false;
  final Map<String, double> _pending = {};
  Map<String, ParamMeta> _meta = {};
  String? _metaKey;
  (int, int)? _writing; // (done, total)

  Vehicle get v => widget.v;

  void _ensureMeta() {
    final key = v.firmware.key;
    if (key == _metaKey) return;
    _metaKey = key;
    loadParamMeta(key).then((m) {
      if (mounted && _metaKey == key) setState(() => _meta = m);
    });
  }

  bool _matches(String name) {
    if (_onlyChanged && !_pending.containsKey(name)) return false;
    if (_q.isEmpty) return true;
    final m = _meta[name];
    final words = _q.toLowerCase().split(RegExp(r'\s+'));
    final hay = '${name.toLowerCase()} ${m?.human.toLowerCase() ?? ''} ${m?.doc.toLowerCase() ?? ''}';
    return words.every(hay.contains);
  }

  String _describe(String name, double x) {
    final m = _meta[name];
    final opt = m?.values[x];
    return opt != null ? '${fmtParam(x)} · $opt' : fmtParam(x);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Parameters'), actions: [
        IconButton(
          tooltip: 'Changed only',
          icon: Icon(_onlyChanged ? Icons.filter_alt : Icons.filter_alt_outlined, color: _onlyChanged ? C.accentHi : null),
          onPressed: () => setState(() => _onlyChanged = !_onlyChanged),
        ),
        PopupMenuButton<String>(
          onSelected: (a) => a == 'save' ? _saveFile(context) : _loadFile(context),
          itemBuilder: (_) => [
            PopupMenuItem(value: 'save', enabled: v.params.isNotEmpty, child: const Text('Save to file…')),
            const PopupMenuItem(value: 'load', child: Text('Load from file…')),
          ],
        ),
      ]),
      body: VehicleBuilder(
        v: v,
        builder: (context) {
          _ensureMeta();
          final names = v.params.keys.where(_matches).toList()..sort();
          final loading = v.paramsLoading;
          final total = v.paramCount;
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search), hintText: 'Name or description, e.g. batt volt', isDense: true),
                    onChanged: (s) => setState(() => _q = s.trim()),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.tonal(
                  onPressed: v.state.connected && !loading && _writing == null ? () => v.fetchParams() : null,
                  child: Text(v.params.isEmpty ? 'Load' : 'Reload'),
                ),
              ]),
            ),
            if (loading)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(children: [
                  LinearProgressIndicator(value: total > 0 ? v.paramsReceived / total : null, color: C.accent),
                  const SizedBox(height: 4),
                  Text('${v.paramsReceived} / ${total > 0 ? total : '?'}', style: const TextStyle(color: C.muted, fontSize: 12)),
                ]),
              )
            else if (total > 0 && v.paramsReceived < total)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text('Got ${v.paramsReceived} of $total. Reload to fetch the rest.',
                    style: const TextStyle(color: C.warn, fontSize: 12)),
              )
            else if (v.params.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                      '${names.length} of ${v.params.length} shown · tap one to change it',
                      style: const TextStyle(color: C.faint, fontSize: 12)),
                ),
              ),
            Expanded(
              child: v.params.isEmpty
                  ? Center(
                      child: Text(v.state.connected ? 'Tap Load to read the parameters' : 'Connect to a vehicle first',
                          style: const TextStyle(color: C.faint)))
                  : ListView.builder(
                      itemCount: names.length,
                      itemExtent: 56,
                      itemBuilder: (context, i) => _row(context, names[i]),
                    ),
            ),
            if (_pending.isNotEmpty || _writing != null) _footer(context),
          ]);
        },
      ),
    );
  }

  Widget _row(BuildContext context, String name) {
    final cur = v.params[name]!;
    final pend = _pending[name];
    final human = _meta[name]?.human ?? '';
    return InkWell(
      onTap: _writing == null ? () => _edit(context, name) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(name, style: mono.copyWith(fontSize: 14, color: pend != null ? C.accentHi : C.text)),
              if (human.isNotEmpty)
                Text(human, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.faint, fontSize: 11)),
            ]),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 170),
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(_describe(name, pend ?? cur),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mono.copyWith(fontSize: 14, color: pend != null ? C.accentHi : C.text, fontWeight: pend != null ? FontWeight.w700 : null)),
              if (pend != null)
                Text('was ${fmtParam(cur)}', style: const TextStyle(color: C.faint, fontSize: 11)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _footer(BuildContext context) {
    final w = _writing;
    final n = _pending.length;
    return Container(
      decoration: const BoxDecoration(color: C.surface, border: Border(top: BorderSide(color: C.border))),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: w != null
          ? Column(mainAxisSize: MainAxisSize.min, children: [
              LinearProgressIndicator(value: w.$2 > 0 ? w.$1 / w.$2 : null, color: C.accent),
              const SizedBox(height: 6),
              Text('Writing ${w.$1} / ${w.$2}…', style: const TextStyle(color: C.muted)),
            ])
          : Row(children: [
              Expanded(child: Text('$n unsaved change${n == 1 ? '' : 's'}', style: const TextStyle(color: C.muted))),
              TextButton(onPressed: () => setState(_pending.clear), child: const Text('Discard')),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: v.state.connected ? () => _write(context) : null,
                child: Text('Write $n'),
              ),
            ]),
    );
  }

  Future<void> _saveFile(BuildContext context) async {
    final names = v.params.keys.toList()..sort();
    final text = names.map((k) => '$k,${fmtParam(v.params[k]!)}').join('\n');
    try {
      final uri = await FilePicker.saveFile(
          fileName: '${v.firmware.key}.param', bytes: Uint8List.fromList(utf8.encode('$text\n')), mimeType: 'text/plain');
      if (uri != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved ${names.length} parameters')));
      }
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
    }
  }

  /// Reads a .param / .parm file (Mission Planner or QGC style) and stages every value that differs.
  Future<void> _loadFile(BuildContext context) async {
    try {
      final files = await FilePicker.pickFiles(dialogTitle: 'Load parameters');
      if (files.isEmpty) return;
      final text = await files.first.xFile.readAsString();
      var nNew = 0;
      final unknown = <String>[];
      for (var ln in text.split(RegExp(r'\r?\n'))) {
        ln = ln.split('#').first.trim();
        if (ln.isEmpty) continue;
        final parts = ln.replaceAll('\t', ',').replaceAll(' ', ',').split(',').where((x) => x.isNotEmpty).toList();
        if (parts.length < 2) continue;
        // QGC files are "sys comp NAME value type"
        final qgc = parts.length >= 4 && int.tryParse(parts[0]) != null && int.tryParse(parts[1]) != null;
        final name = qgc ? parts[2] : parts[0];
        final val = double.tryParse(qgc ? parts[3] : parts[1]);
        if (val == null) continue;
        if (v.params.isNotEmpty && !v.params.containsKey(name)) {
          unknown.add(name);
          continue;
        }
        if (((v.params[name] ?? 1e99) - val).abs() > 1e-6) {
          _pending[name] = val;
          nNew++;
        }
      }
      setState(() => _onlyChanged = true);
      if (context.mounted) {
        var msg = 'Loaded ${files.first.name}: $nNew differ from the drone. Review, then tap Write.';
        if (unknown.isNotEmpty) msg += ' ${unknown.length} unknown (e.g. ${unknown.take(3).join(', ')}) — may appear after a reboot.';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 8)));
      }
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not load: $e')));
    }
  }

  Future<void> _write(BuildContext context) async {
    final p = Map<String, double>.from(_pending);
    final list = p.entries.take(8).map((e) => '${e.key}: ${fmtParam(v.params[e.key] ?? 0)} → ${fmtParam(e.value)}').join('\n');
    final ok = await confirm(context,
        title: 'Write ${p.length} parameter${p.length == 1 ? '' : 's'}?',
        body: '$list${p.length > 8 ? '\n…and ${p.length - 8} more' : ''}',
        action: 'Write');
    if (!ok || !context.mounted) return;
    setState(() => _writing = (0, p.length));
    final failed = await v.writeParams(p, progress: (d, t) {
      if (mounted) setState(() => _writing = (d, t));
    });
    if (!mounted) return;
    setState(() {
      _writing = null;
      _pending.removeWhere((k, _) => !failed.contains(k));
    });
    final reboot = p.keys.where((k) => !failed.contains(k) && (_meta[k]?.reboot ?? false)).toList();
    if (!context.mounted) return;
    final msg = failed.isEmpty
        ? 'Wrote ${p.length} parameter${p.length == 1 ? '' : 's'}${reboot.isNotEmpty ? ' · reboot the vehicle for ${reboot.join(', ')} to take effect' : ''}'
        : '${failed.length} not confirmed by the vehicle: ${failed.take(4).join(', ')}. They are still listed; try Write again.';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: failed.isEmpty ? C.okSoft : C.dangerSoft,
      duration: const Duration(seconds: 6),
    ));
  }

  Future<void> _edit(BuildContext context, String name) async {
    final r = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _EditSheet(
        name: name,
        current: v.params[name]!,
        staged: _pending[name],
        meta: _meta[name] ?? const ParamMeta(),
      ),
    );
    if (r == null) return;
    setState(() {
      if ((r - v.params[name]!).abs() < 1e-7) {
        _pending.remove(name);
      } else {
        _pending[name] = r;
      }
    });
  }
}

class _EditSheet extends StatefulWidget {
  final String name;
  final double current;
  final double? staged;
  final ParamMeta meta;
  const _EditSheet({required this.name, required this.current, required this.staged, required this.meta});
  @override
  State<_EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends State<_EditSheet> {
  late double _value = widget.staged ?? widget.current;
  late final _ctl = TextEditingController(text: fmtParam(_value));
  String? _err;

  ParamMeta get m => widget.meta;

  void _setText(String s) {
    final x = double.tryParse(s.trim());
    setState(() {
      if (x == null) {
        _err = 'Not a number';
        return;
      }
      _value = x;
      final lim = m.limits;
      _err = lim != null && (x < lim.$1 || x > lim.$2) ? 'Outside the usual range ${m.range}' : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final valid = double.tryParse(_ctl.text.trim()) != null || m.values.isNotEmpty || m.bits.isNotEmpty;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: m.values.length > 6 || m.bits.isNotEmpty ? 0.8 : 0.55,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Column(children: [
          Expanded(
            child: ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(20, 0, 20, 12), children: [
              Text(widget.name, style: mono.copyWith(fontSize: 20, fontWeight: FontWeight.w700)),
              if (m.human.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(m.human, style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
              const SizedBox(height: 8),
              Text(m.doc.isNotEmpty ? m.doc : 'No description available.', style: const TextStyle(color: C.muted)),
              const SizedBox(height: 8),
              Wrap(spacing: 14, runSpacing: 4, children: [
                Text('Current ${fmtParam(widget.current)}', style: const TextStyle(color: C.faint, fontSize: 12)),
                if (m.range.isNotEmpty) Text('Range ${m.range}', style: const TextStyle(color: C.faint, fontSize: 12)),
                if (m.units.isNotEmpty) Text('Units ${m.units}', style: const TextStyle(color: C.faint, fontSize: 12)),
                if (m.reboot) const Text('Needs a reboot', style: TextStyle(color: C.warn, fontSize: 12)),
              ]),
              const SizedBox(height: 14),
              if (m.values.isNotEmpty)
                ..._options()
              else if (m.bits.isNotEmpty)
                ..._bitmask()
              else
                TextField(
                  controller: _ctl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                  style: mono.copyWith(fontSize: 18),
                  decoration: InputDecoration(
                    labelText: 'New value',
                    suffixText: m.units,
                    errorText: _err,
                    errorStyle: TextStyle(color: _err == 'Not a number' ? C.danger : C.warn),
                  ),
                  onChanged: _setText,
                ),
            ]),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Row(children: [
                if (widget.staged != null)
                  TextButton(onPressed: () => Navigator.pop(context, widget.current), child: const Text('Undo change')),
                const Spacer(),
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
                const SizedBox(width: 6),
                FilledButton(
                  onPressed: valid && _err != 'Not a number' ? () => Navigator.pop(context, _value) : null,
                  child: const Text('Set'),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  List<Widget> _options() {
    final opts = m.values.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final known = m.values.containsKey(_value);
    return [
      RadioGroup<double>(
        groupValue: _value,
        onChanged: (x) => setState(() => _value = x ?? _value),
        child: Column(children: [
          for (final e in opts)
            RadioListTile<double>(
              value: e.key,
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(e.value),
              secondary: Text(fmtParam(e.key), style: mono.copyWith(color: C.muted)),
            ),
        ]),
      ),
      if (!known)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Current value ${fmtParam(_value)} is not one of the listed options.',
              style: const TextStyle(color: C.warn, fontSize: 12)),
        ),
    ];
  }

  List<Widget> _bitmask() {
    final bits = m.bits.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final cur = _value.round();
    return [
      Text('Value $cur', style: mono.copyWith(color: C.muted)),
      for (final e in bits)
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: (cur >> e.key) & 1 == 1,
          title: Text(e.value),
          secondary: Text('bit ${e.key}', style: mono.copyWith(color: C.faint, fontSize: 11)),
          onChanged: (on) => setState(() => _value = (on == true ? cur | (1 << e.key) : cur & ~(1 << e.key)).toDouble()),
        ),
    ];
  }
}

/// Serial ports (UART) setup: protocol, baud and options for every SERIALn port, presets (ELRS, GPS, ...),
/// warnings and a reboot button. Mirrors the desktop flightdeck/pages/ports.py.
library;

import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'common.dart';
import 'param_meta.dart';
import 'theme.dart';
import 'widgets.dart';

const _fallbackProtocols = {-1: 'None', 1: 'MAVLink1', 2: 'MAVLink2', 5: 'GPS', 16: 'ESC Telemetry', 23: 'RCIN', 42: 'DisplayPort'};
const _fallbackBauds = {9: '9600', 19: '19200', 38: '38400', 57: '57600', 115: '115200', 230: '230400', 460: '460800', 921: '921600'};
const _mavStreams = ['RAW_SENS', 'EXT_STAT', 'RC_CHAN', 'RAW_CTRL', 'POSITION', 'EXTRA1', 'EXTRA2', 'EXTRA3', 'PARAMS', 'ADSB'];

/// Pads on the SpeedyBee F405 V4 (the board this app is mostly used with), from its hwdef.
const _speedybeePads = {
  0: 'USB',
  1: 'UART1 · DJI / VTX pads · no DMA',
  2: 'UART2 · receiver pads · DMA',
  3: 'UART3 · no DMA',
  4: 'UART4 · Bluetooth · no DMA',
  5: 'UART5 · ESC telemetry (RX only)',
  6: 'UART6 · GPS pads · DMA',
};

// name -> (protocol, baud or null to keep, extra params, help)
const _presets = <String, (int, int?, Map<String, double>, String)>{
  'ELRS / CRSF receiver': (23, 115, {'RSSI_TYPE': 3}, 'RC in over CRSF. Signal strength from the receiver.'),
  'ELRS MAVLink receiver': (2, 460, {'RSSI_TYPE': 5},
      'ELRS in MAVLink mode: sticks and full telemetry on one link. Stream rates are set to 1 Hz as ExpressLRS recommends.'),
  'Telemetry radio (SiK)': (2, 57, {}, 'MAVLink2 at 57600 to a SiK / 3DR radio.'),
  'GPS': (5, 230, {}, 'GPS module (ArduPilot auto-configures u-blox).'),
  'ESC telemetry': (16, 115, {}, 'BLHeli / Bluejay ESC telemetry wire.'),
  'HD OSD (DisplayPort)': (42, 115, {}, 'DJI O3 / Walksnail / HDZero OSD.'),
  'Disabled': (-1, null, {}, 'Port unused.'),
};

class PortsPage extends StatefulWidget {
  final Vehicle v;
  const PortsPage(this.v, {super.key});
  @override
  State<PortsPage> createState() => _PortsPageState();
}

class _PortsPageState extends State<PortsPage> {
  final Map<String, double> _pending = {};
  bool _rebootNeeded = false;
  bool _speedybee = true;

  Vehicle get v => widget.v;

  double? _val(String n) => _pending[n] ?? v.params[n];
  int _iv(String n, [int d = 0]) => (_val(n) ?? d).round();

  void _set(String name, num x) {
    if (!v.params.containsKey(name)) return;
    setState(() {
      if ((x.toDouble() - v.params[name]!).abs() < 1e-6) {
        _pending.remove(name);
      } else {
        _pending[name] = x.toDouble();
      }
    });
  }

  List<int> get _ports => [for (var n = 0; n < 10; n++) if (v.params.containsKey('SERIAL${n}_PROTOCOL')) n];

  Map<int, String> _choices(Map<String, ParamMeta> meta, String name, Map<int, String> fallback) {
    final vals = meta[name]?.values ?? const {};
    return vals.isEmpty ? fallback : {for (final e in vals.entries) e.key.round(): e.value};
  }

  /// MAVn_ channel ArduPilot gives SERIALn (handed out in port order to MAVLink ports).
  int? _mavChannel(int n) {
    var k = 0;
    for (final p in _ports) {
      if ([1, 2].contains(_iv('SERIAL${p}_PROTOCOL', -1))) {
        k++;
        if (p == n) return k;
      }
    }
    return null;
  }

  void _applyPreset(BuildContext context, int n, String name) {
    final (proto, baud, extra, _) = _presets[name]!;
    _set('SERIAL${n}_PROTOCOL', proto);
    if (baud != null) _set('SERIAL${n}_BAUD', baud);
    for (final e in extra.entries) {
      _set(e.key, e.value);
    }
    var msg = 'SERIAL$n: $name — tap Write, then reboot';
    if (name == 'ELRS MAVLink receiver') {
      final ch = _mavChannel(n);
      final names = ch != null ? [for (final s in _mavStreams) 'MAV${ch}_$s'] : <String>[];
      if (names.isNotEmpty && names.every(v.params.containsKey)) {
        for (final x in names) {
          _set(x, ['RAW_CTRL', 'PARAMS', 'ADSB'].contains(x.split('_').skip(1).join('_')) ? 0 : 1);
        }
      } else {
        msg += '. After the reboot, apply this preset again to set the MAV${ch ?? 'n'}_ stream rates';
      }
    }
    toast(context, msg);
  }

  List<String> _warnings() {
    final ports = _ports;
    final proto = {for (final n in ports) n: _iv('SERIAL${n}_PROTOCOL', -1)};
    final baud = {for (final n in ports) n: _iv('SERIAL${n}_BAUD')};
    final out = <String>[];
    if (_rebootNeeded) out.add('Serial settings were written. Reboot the flight controller to apply them.');
    final rc = [for (final e in proto.entries) if (e.value == 23) e.key];
    if (rc.length > 1) out.add('RCIN is set on ${rc.length} ports (SERIAL${rc.join(', SERIAL')}). Use only one.');
    if (!proto.values.contains(5) && _iv('GPS1_TYPE', _iv('GPS_TYPE')) != 0) {
      out.add('A GPS type is set but no port uses the GPS protocol.');
    }
    final rssi = _iv('RSSI_TYPE');
    if (rc.isNotEmpty && rssi != 0 && rssi != 3) out.add('A CRSF receiver is on RCIN but RSSI_TYPE isn\'t 3 (receiver protocol).');
    if (_speedybee) {
      for (final e in proto.entries) {
        if (e.key != 0 && (_speedybeePads[e.key] ?? '').contains('no DMA') && [1, 2, 23].contains(e.value) && (baud[e.key] ?? 0) > 115) {
          out.add('SERIAL${e.key} has no DMA. At ${baud[e.key]}k it may drop data. Prefer a DMA port or 115200.');
        }
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    ensureMeta(v.firmware.key);
    return Scaffold(
      appBar: AppBar(title: const Text('Serial ports'), actions: [
        IconButton(
          tooltip: 'Reboot flight controller',
          icon: Icon(Icons.restart_alt, color: _rebootNeeded ? C.accentHi : null),
          onPressed: () => _reboot(context),
        ),
      ]),
      body: ParamsGate(
        v: v,
        child: ValueListenableBuilder(
          valueListenable: currentMeta,
          builder: (context, meta, _) => VehicleBuilder(
            v: v,
            builder: (context) {
              final warn = _warnings();
              return Column(children: [
                Expanded(
                  child: Section(
                    title: 'Serial ports',
                    intro: 'What is plugged into each UART. Pick a preset or set the protocol and baud yourself. '
                        'Serial changes only take effect after a reboot.',
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _speedybee,
                        title: const Text('Show SpeedyBee F405 V4 pad names'),
                        onChanged: (x) => setState(() => _speedybee = x),
                      ),
                      if (warn.isNotEmpty) Callout(warn.map((w) => '⚠ $w').join('\n'), kind: CalloutKind.warn),
                      for (final n in _ports) _port(context, meta, n),
                      for (final n in _ports)
                        if ([1, 2].contains(_iv('SERIAL${n}_PROTOCOL', -1)) && n != 0)
                          Text('SERIAL$n is MAVLink channel MAV${_mavChannel(n)} (its stream rates are MAV${_mavChannel(n)}_*).',
                              style: const TextStyle(color: C.faint, fontSize: 12)),
                    ],
                  ),
                ),
                if (_pending.isNotEmpty)
                  Container(
                    decoration: const BoxDecoration(color: C.surface, border: Border(top: BorderSide(color: C.border))),
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    child: Row(children: [
                      Expanded(child: Text('${_pending.length} unsaved change${_pending.length == 1 ? '' : 's'}',
                          style: const TextStyle(color: C.muted))),
                      TextButton(onPressed: () => setState(_pending.clear), child: const Text('Revert')),
                      FilledButton(
                        onPressed: () async {
                          final ok = await writeWithConfirm(context, v, Map.of(_pending),
                              title: 'Write serial settings?', extra: 'They take effect after a reboot.');
                          if (ok && mounted) {
                            setState(() {
                              _pending.clear();
                              _rebootNeeded = true;
                            });
                          }
                        },
                        child: Text('Write ${_pending.length}'),
                      ),
                    ]),
                  ),
              ]);
            },
          ),
        ),
      ),
    );
  }

  Widget _port(BuildContext context, Map<String, ParamMeta> meta, int n) {
    final protos = _choices(meta, 'SERIAL${n}_PROTOCOL', _fallbackProtocols);
    final bauds = _choices(meta, 'SERIAL${n}_BAUD', _fallbackBauds);
    final p = _iv('SERIAL${n}_PROTOCOL', -1);
    final b = _iv('SERIAL${n}_BAUD');
    final optName = 'SERIAL${n}_OPTIONS';
    final bits = meta[optName]?.bits ?? const {};
    final o = _iv(optName);
    final st = v.state;
    String live = '';
    if (st.connected) {
      if (p == 23) live = st.rcCount > 0 ? '${st.rcCount} ch · RSSI ${(st.rcRssi / 2.54).round()}%' : 'no RC';
      if (p == 5) live = '${st.gpsFix >= 3 ? '3D' : (st.gpsFix == 2 ? '2D' : 'no fix')} · ${st.sats} sats';
    }
    TextStyle hl(String k) => TextStyle(color: _pending.containsKey(k) ? C.warn : C.text, fontWeight: _pending.containsKey(k) ? FontWeight.w700 : null);
    final sortedProtos = protos.entries.toList()..sort((a, b) => a.key < 0 ? -1 : (b.key < 0 ? 1 : a.value.toLowerCase().compareTo(b.value.toLowerCase())));
    return CardBox(children: [
      Row(children: [
        Text('SERIAL$n', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        const SizedBox(width: 8),
        Expanded(
            child: Text(_speedybee ? (_speedybeePads[n] ?? '') : (n == 0 ? 'USB' : ''),
                style: const TextStyle(color: C.muted, fontSize: 12), overflow: TextOverflow.ellipsis)),
        if (live.isNotEmpty) Text(live, style: const TextStyle(color: C.ok, fontSize: 12)),
      ]),
      const SizedBox(height: 6),
      Row(children: [
        const SizedBox(width: 70, child: Text('Protocol')),
        Expanded(
          child: DropdownButton<int>(
            isExpanded: true,
            value: protos.containsKey(p) ? p : null,
            hint: Text('Unknown ($p)'),
            items: [for (final e in sortedProtos) DropdownMenuItem(value: e.key, child: Text('${e.value} (${e.key})', overflow: TextOverflow.ellipsis, style: hl('SERIAL${n}_PROTOCOL')))],
            onChanged: (x) => _set('SERIAL${n}_PROTOCOL', x ?? p),
          ),
        ),
      ]),
      if (n != 0)
        Row(children: [
          const SizedBox(width: 70, child: Text('Baud')),
          Expanded(
            child: DropdownButton<int>(
              isExpanded: true,
              value: bauds.containsKey(b) ? b : null,
              hint: Text('$b'),
              items: [for (final e in (bauds.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))) DropdownMenuItem(value: e.key, child: Text(e.value, style: hl('SERIAL${n}_BAUD')))],
              onChanged: (x) => _set('SERIAL${n}_BAUD', x ?? b),
            ),
          ),
        ]),
      Row(children: [
        if (v.params.containsKey(optName) && bits.isNotEmpty)
          TextButton.icon(
            icon: const Icon(Icons.checklist, size: 18),
            label: Text(o == 0 ? 'Options: none' : 'Options: ${[for (final e in bits.entries) if ((o >> e.key) & 1 == 1) e.value].length} set', style: hl(optName)),
            onPressed: () => _editOptions(context, optName, bits),
          ),
        const Spacer(),
        if (n != 0)
          PopupMenuButton<String>(
            tooltip: 'Apply preset',
            onSelected: (name) => _applyPreset(context, n, name),
            itemBuilder: (_) => [
              for (final e in _presets.entries)
                PopupMenuItem(value: e.key, child: ListTile(dense: true, title: Text(e.key), subtitle: Text(e.value.$4, style: const TextStyle(fontSize: 11)))),
            ],
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.bolt, size: 18, color: C.accentHi), SizedBox(width: 4), Text('Preset')]),
            ),
          ),
      ]),
    ]);
  }

  Future<void> _editOptions(BuildContext context, String name, Map<int, String> bits) async {
    var cur = _iv(name);
    final r = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (ctx, sc) => Column(children: [
            Expanded(
              child: ListView(controller: sc, children: [
                Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(name, style: mono.copyWith(fontSize: 18))),
                for (final e in (bits.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))
                  CheckboxListTile(
                    dense: true,
                    value: (cur >> e.key) & 1 == 1,
                    title: Text(e.value),
                    onChanged: (on) => setS(() => cur = on == true ? cur | (1 << e.key) : cur & ~(1 << e.key)),
                  ),
              ]),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, cur), child: const Text('Set')),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
    if (r != null) _set(name, r);
  }

  Future<void> _reboot(BuildContext context) async {
    if (!v.state.connected) return;
    if (v.state.armed) {
      toast(context, 'Disarm before rebooting', error: true);
      return;
    }
    final ok = await confirm(context,
        title: 'Reboot flight controller?', body: 'The link drops for a few seconds and reconnects. Reload parameters afterwards.', action: 'Reboot');
    if (!ok) return;
    await v.reboot();
    setState(() => _rebootNeeded = false);
    if (context.mounted) toast(context, 'Rebooting… reload parameters once it reconnects');
  }
}

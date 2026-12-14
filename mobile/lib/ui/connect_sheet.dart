/// Connection picker: Wi-Fi UDP (ELRS Backpack, SITL, telemetry bridges) or USB OTG serial (Android).
library;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:usb_serial/usb_serial.dart';

import '../core/transport.dart';
import '../core/usb_transport.dart';
import '../core/vehicle.dart';
import 'theme.dart';

const kBauds = [57600, 115200, 230400, 460800, 921600];

Future<void> showConnectSheet(BuildContext context, Vehicle v) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: _ConnectSheet(v),
      ),
    );

/// Reconnects with the last settings, if there were any. Called at start-up.
Future<void> autoConnect(Vehicle v) async {
  final p = await SharedPreferences.getInstance();
  if (p.getString('conn') != 'udp') return;
  try {
    await v.connect(await UdpTransport.open(
      localPort: p.getInt('udpPort') ?? 14550,
      host: p.getString('udpHost'),
      port: p.getInt('udpRemotePort'),
    ));
  } catch (_) {}
}

class _ConnectSheet extends StatefulWidget {
  final Vehicle v;
  const _ConnectSheet(this.v);
  @override
  State<_ConnectSheet> createState() => _ConnectSheetState();
}

class _ConnectSheetState extends State<_ConnectSheet> {
  final _port = TextEditingController(text: '14550');
  final _host = TextEditingController();
  int _baud = 115200;
  List<UsbDevice> _usb = [];
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    _port.text = '${p.getInt('udpPort') ?? 14550}';
    final h = p.getString('udpHost');
    final rp = p.getInt('udpRemotePort');
    if (h != null && h.isNotEmpty) _host.text = rp != null ? '$h:$rp' : h;
    _baud = p.getInt('baud') ?? 115200;
    await _scanUsb();
  }

  Future<void> _scanUsb() async {
    try {
      final l = await listUsbDevices();
      if (mounted) setState(() => _usb = l);
    } catch (e) {
      if (mounted) setState(() => _error = 'USB: $e');
    }
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectUdp() => _run(() async {
        final local = int.tryParse(_port.text.trim()) ?? 14550;
        String? host;
        int? rport;
        final hp = _host.text.trim();
        if (hp.isNotEmpty) {
          final i = hp.lastIndexOf(':');
          host = i > 0 ? hp.substring(0, i) : hp;
          rport = i > 0 ? int.tryParse(hp.substring(i + 1)) : 14550;
        }
        final t = await UdpTransport.open(localPort: local, host: host, port: rport);
        await widget.v.connect(t);
        final p = await SharedPreferences.getInstance();
        await p.setString('conn', 'udp');
        await p.setInt('udpPort', local);
        if (host != null) {
          await p.setString('udpHost', host);
          await p.setInt('udpRemotePort', rport ?? 14550);
        } else {
          await p.remove('udpHost');
          await p.remove('udpRemotePort');
        }
      });

  Future<void> _connectUsb(UsbDevice d) => _run(() async {
        final t = await UsbTransport.open(d, baud: _baud);
        await widget.v.connect(t);
        final p = await SharedPreferences.getInstance();
        await p.setString('conn', 'usb');
        await p.setInt('baud', _baud);
      });

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Connect', style: Theme.of(context).textTheme.titleLarge),
          if (v.isOpen) ...[
            const SizedBox(height: 12),
            Text(v.status, style: const TextStyle(color: C.muted)),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                await v.disconnect();
                final p = await SharedPreferences.getInstance();
                await p.remove('conn');
                if (context.mounted) Navigator.pop(context);
              },
              icon: const Icon(Icons.link_off),
              label: const Text('Disconnect'),
            ),
          ],
          const SizedBox(height: 20),
          const _Header(Icons.wifi, 'Wi-Fi (UDP)'),
          const Text(
            'For the ELRS Backpack: join its Wi-Fi network (or put it on yours) and listen on 14550. '
            'Also works with SITL and other telemetry bridges.',
            style: TextStyle(color: C.muted, fontSize: 13),
          ),
          const SizedBox(height: 12),
          Row(children: [
            SizedBox(
              width: 110,
              child: TextField(
                controller: _port,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Listen port', isDense: true),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _host,
                decoration: const InputDecoration(
                    labelText: 'Send to host:port (optional)', hintText: '10.0.0.1:14555', isDense: true),
              ),
            ),
          ]),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _busy ? null : _connectUdp,
            icon: const Icon(Icons.wifi_tethering),
            label: const Text('Connect over Wi-Fi'),
          ),
          if (usbSupported) ...[
            const SizedBox(height: 24),
            Row(children: [
              const Expanded(child: _Header(Icons.usb, 'USB cable (OTG)')),
              IconButton(onPressed: _scanUsb, icon: const Icon(Icons.refresh, color: C.muted)),
            ]),
            Row(children: [
              const Text('Baud', style: TextStyle(color: C.muted)),
              const SizedBox(width: 12),
              DropdownButton<int>(
                value: _baud,
                items: [for (final b in kBauds) DropdownMenuItem(value: b, child: Text('$b'))],
                onChanged: (b) => setState(() => _baud = b!),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('Flight controllers ignore this; radios need the right one.',
                    style: TextStyle(color: C.faint, fontSize: 12)),
              ),
            ]),
            if (_usb.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('No USB devices. Plug in with an OTG cable and tap refresh.',
                    style: TextStyle(color: C.faint)),
              ),
            for (final d in _usb)
              Card(
                color: C.surface2,
                child: ListTile(
                  leading: Icon(usbRank(d) == 0 ? Icons.memory : Icons.settings_input_antenna,
                      color: usbRank(d) == 0 ? C.accentHi : C.muted),
                  title: Text(usbLabel(d)),
                  subtitle: Text(usbRank(d) == 0 ? 'Flight controller' : 'Serial device',
                      style: const TextStyle(color: C.muted)),
                  onTap: _busy ? null : () => _connectUsb(d),
                ),
              ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: C.danger)),
          ],
        ]),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Header(this.icon, this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(children: [
          Icon(icon, size: 18, color: C.accentHi),
          const SizedBox(width: 8),
          Text(text, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
        ]),
      );
}

/// "More": the pages that don't fit in the bottom bar (Setup, Tune, Ports, Graphs, Logs), filtered to the ones
/// that apply to the connected firmware, plus link and app details.
library;

import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'connect_sheet.dart';
import 'graphs_page.dart';
import 'logs_page.dart';
import 'phone_location.dart';
import 'ports_page.dart';
import 'setup_page.dart';
import 'theme.dart';
import 'tune_page.dart';
import 'widgets.dart';

class MorePage extends StatelessWidget {
  final Vehicle v;
  const MorePage(this.v, {super.key});

  @override
  Widget build(BuildContext context) => VehicleBuilder(
        v: v,
        builder: (context) {
          final fw = v.firmware;
          final st = v.state;
          void go(Widget w) => Navigator.push(context, MaterialPageRoute(builder: (_) => w));
          return Scaffold(
            appBar: AppBar(title: const Text('More')),
            body: ListView(children: [
              ListTile(
                leading: Icon(st.connected ? Icons.link : Icons.link_off, color: st.connected ? C.ok : C.danger),
                title: Text(st.connected ? '${fw.name} · ${v.transportLabel}' : v.status),
                subtitle: Text(st.connected ? 'CRC errors ${v.crcErrors}${st.telemRssi != null ? ' · radio RSSI ${st.telemRssi}/${st.telemRemRssi}' : ''}' : 'Tap to connect'),
                onTap: () => showConnectSheet(context, v),
              ),
              const Divider(),
              if (fw.setupPages.isNotEmpty)
                _tile(Icons.build, 'Setup', 'Frame, calibration, radio, flight modes, motors, failsafes', () => go(SetupPage(v))),
              if (fw.has('Tune')) _tile(Icons.tune, 'Tune', 'Starting values, PIDs, filters, AutoTune', () => go(TunePage(v))),
              if (fw.has('Ports')) _tile(Icons.cable, 'Serial ports', 'UART protocols, ELRS / GPS presets', () => go(PortsPage(v))),
              _tile(Icons.show_chart, 'Live graphs', 'Vibration and any telemetry over time', () => go(GraphsPage(v))),
              if (fw.has('Logs') || !st.connected)
                _tile(Icons.description, 'Logs', 'Download, analyse and share flight logs', () => go(LogsPage(v))),
              const Divider(),
              ListenableBuilder(
                listenable: phoneLocation,
                builder: (context, _) => ListTile(
                  leading: Icon(Icons.my_location, color: phoneLocation.usable ? C.ok : C.muted),
                  title: const Text('Phone location'),
                  subtitle: Text(phoneLocation.status),
                  onTap: phoneLocation.pos == null ? phoneLocation.retry : null,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.info_outline, color: C.muted),
                title: const Text('About & licences'),
                subtitle: const Text('FlightDeck Mobile 0.3.0 · MIT licence · credits for map data and ArduPilot'),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'FlightDeck Mobile',
                  applicationVersion: '0.3.0',
                  applicationLegalese: '© 2026 Nikhil M S · MIT licence\n'
                      'https://github.com/nikhilms35/flightdeck\n\n'
                      'Hobby software with no warranty. Keep your radio in hand and test with propellers off.\n'
                      'The 3D view and Claude chat are desktop-only.',
                ),
              ),
            ]),
          );
        },
      );

  Widget _tile(IconData icon, String title, String sub, VoidCallback onTap) => ListTile(
        leading: Icon(icon, color: C.accentHi),
        title: Text(title),
        subtitle: Text(sub, style: const TextStyle(fontSize: 12)),
        trailing: const Icon(Icons.chevron_right, color: C.faint),
        onTap: onTap,
      );
}

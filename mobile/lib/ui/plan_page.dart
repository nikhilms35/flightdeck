/// Plan: tap the map to add waypoints, edit them, read / write the mission, open / save .waypoints files,
/// and download map tiles for offline use. Mirrors the desktop flightdeck/pages/plan.py.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../core/vehicle.dart';
import 'common.dart';
import 'mission.dart';
import 'phone_location.dart';
import 'theme.dart';
import 'tiles.dart';
import 'widgets.dart';

class PlanPage extends StatefulWidget {
  final Vehicle v;
  const PlanPage(this.v, {super.key});
  @override
  State<PlanPage> createState() => _PlanPageState();
}

class _PlanPageState extends State<PlanPage> {
  final _map = MapController();
  bool _mapReady = false;
  int _src = 0;
  int? _moving; // index of the waypoint the next tap moves
  int? _selected;
  String? _job; // progress text while reading / writing / downloading
  bool _cancel = false;

  Vehicle get v => widget.v;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([mission, phoneLocation]),
        builder: (context, _) => VehicleBuilder(
          v: v,
          builder: (context) => Scaffold(
            body: Stack(children: [
              _buildMap(),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(children: [
                    Row(children: [
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(color: C.surface.withAlpha(230), borderRadius: BorderRadius.circular(10)),
                          child: Text(
                            _moving != null
                                ? 'Tap the map to move waypoint ${_moving! + 1}'
                                : _job ?? 'Tap the map to add a waypoint · ${mission.items.length} items',
                            style: TextStyle(color: _moving != null ? C.warn : C.text, fontSize: 13),
                          ),
                        ),
                      ),
                      if (_moving != null) ...[
                        const SizedBox(width: 6),
                        _btn(Icons.close, () => setState(() => _moving = null)),
                      ],
                    ]),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Column(children: [
                        _btn(Icons.navigation, _centerDrone),
                        const SizedBox(height: 8),
                        _btn(Icons.fit_screen, _fit),
                        const SizedBox(height: 8),
                        _btn(Icons.layers, () => setState(() => _src = (_src + 1) % tileSources.length)),
                      ]),
                    ),
                  ]),
                ),
              ),
              _sheet(context),
            ]),
          ),
        ),
      );

  Widget _btn(IconData icon, VoidCallback onTap) => Material(
        color: C.surface.withAlpha(220),
        shape: const CircleBorder(side: BorderSide(color: C.border)),
        child: IconButton(onPressed: onTap, icon: Icon(icon)),
      );

  Widget _buildMap() {
    final st = v.state;
    final s = tileSources[_src];
    final pts = <LatLng>[
      if (st.homeLat != null) LatLng(st.homeLat!, st.homeLon!),
      for (final it in mission.items)
        if (cmdHasPosition(it.cmd) && (it.lat != 0 || it.lon != 0)) LatLng(it.lat, it.lon),
    ];
    final me = phoneLocation.pos;
    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: st.lat != null ? LatLng(st.lat!, st.lon!) : (me != null ? LatLng(me.latitude, me.longitude) : const LatLng(20.5937, 78.9629)),
        initialZoom: st.lat != null || me != null ? 17 : 4,
        maxZoom: s.maxZoom.toDouble() + 1,
        backgroundColor: C.bg,
        interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
        onMapReady: () => _mapReady = true,
        onTap: (_, p) {
          if (_moving != null) {
            final it = mission.items[_moving!];
            it.lat = p.latitude;
            it.lon = p.longitude;
            setState(() => _moving = null);
            mission.changed();
          } else {
            mission.add(p.latitude, p.longitude);
          }
        },
      ),
      children: [
        ...tileLayers(s),
        PolylineLayer(polylines: [
          if (pts.length > 1) Polyline(points: pts, color: C.accentHi, strokeWidth: 3),
        ]),
        MarkerLayer(markers: [
          if (me != null)
            Marker(
              point: LatLng(me.latitude, me.longitude),
              width: 18,
              height: 18,
              child: Container(
                  decoration: BoxDecoration(
                      color: const Color(0xFF2D8CFF), shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3))),
            ),
          if (st.homeLat != null)
            Marker(
              point: LatLng(st.homeLat!, st.homeLon!),
              width: 26,
              height: 26,
              child: Container(
                decoration: BoxDecoration(color: C.ok, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2)),
                alignment: Alignment.center,
                child: const Text('H', style: TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 12)),
              ),
            ),
          for (var i = 0; i < mission.items.length; i++)
            if (cmdHasPosition(mission.items[i].cmd) && (mission.items[i].lat != 0 || mission.items[i].lon != 0))
              Marker(
                point: LatLng(mission.items[i].lat, mission.items[i].lon),
                width: 34,
                height: 34,
                child: GestureDetector(
                  onTap: () => _edit(context, i),
                  child: Container(
                    decoration: BoxDecoration(
                      color: i == _selected || i == _moving ? C.warn : (mission.items[i].cmd == 21 ? C.ok : C.accent),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                      boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 4)],
                    ),
                    alignment: Alignment.center,
                    child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  ),
                ),
              ),
          if (st.lat != null)
            Marker(
              point: LatLng(st.lat!, st.lon!),
              width: 40,
              height: 40,
              child: Transform.rotate(
                angle: st.heading * 3.14159265 / 180,
                child: const Icon(Icons.navigation, color: C.accentHi, size: 36, shadows: [Shadow(color: Colors.black, blurRadius: 6)]),
              ),
            ),
        ]),
        Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 110, left: 6),
            child: Container(
              color: Colors.black54,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(s.attribution, style: const TextStyle(fontSize: 9, color: Colors.white70)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _sheet(BuildContext context) => DraggableScrollableSheet(
        initialChildSize: 0.16,
        minChildSize: 0.12,
        maxChildSize: 0.85,
        snap: true,
        builder: (context, sc) => Container(
          decoration: const BoxDecoration(
            color: C.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
            border: Border(top: BorderSide(color: C.border)),
          ),
          child: ListView(controller: sc, padding: const EdgeInsets.fromLTRB(14, 6, 14, 24), children: [
            Center(
              child: Container(width: 36, height: 4, decoration: BoxDecoration(color: C.borderHi, borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: OutlinedButton.icon(onPressed: _job == null ? () => _read(context) : null, icon: const Icon(Icons.download), label: const Text('Read'))),
              const SizedBox(width: 8),
              Expanded(child: FilledButton.icon(onPressed: _job == null ? () => _write(context) : null, icon: const Icon(Icons.upload), label: const Text('Write'))),
            ]),
            const SizedBox(height: 12),
            if (mission.items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('No waypoints yet. Tap the map to add one. Altitudes are relative to the take-off point.',
                    style: TextStyle(color: C.faint)),
              ),
            for (var i = 0; i < mission.items.length; i++) _itemTile(context, i),
            const Divider(height: 24),
            CardBox(title: 'Defaults', children: [
              Row(children: [
                const Expanded(child: Text('New waypoint altitude')),
                IconButton(onPressed: () => setState(() => mission.defaultAlt = (mission.defaultAlt - 5).clamp(5, 500)), icon: const Icon(Icons.remove)),
                Text('${mission.defaultAlt.round()} m', style: mono),
                IconButton(onPressed: () => setState(() => mission.defaultAlt = (mission.defaultAlt + 5).clamp(5, 500)), icon: const Icon(Icons.add)),
              ]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: mission.autoTakeoff,
                title: const Text('Start with take-off'),
                subtitle: const Text('If the first item isn\'t one', style: TextStyle(fontSize: 12)),
                onChanged: (x) => setState(() => mission.autoTakeoff = x),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: mission.autoRtl,
                title: const Text('Finish with Return home'),
                onChanged: (x) => setState(() => mission.autoRtl = x),
              ),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(onPressed: () => _open(context), icon: const Icon(Icons.folder_open), label: const Text('Open file')),
              OutlinedButton.icon(onPressed: mission.items.isEmpty ? null : () => _save(context), icon: const Icon(Icons.save), label: const Text('Save file')),
              OutlinedButton.icon(
                onPressed: mission.items.isEmpty
                    ? null
                    : () async {
                        if (await confirm(context, title: 'Clear the mission?', body: 'Removes all ${mission.items.length} items from the plan '
                            '(not from the drone).', action: 'Clear')) {
                          mission.setAll([]);
                        }
                      },
                icon: const Icon(Icons.delete_outline),
                label: const Text('Clear'),
              ),
            ]),
            const SizedBox(height: 12),
            _offline(context),
          ]),
        ),
      );

  Widget _itemTile(BuildContext context, int i) {
    final it = mission.items[i];
    return Material(
      type: MaterialType.transparency, // so the tap ripple shows over the sheet's colour
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: CircleAvatar(radius: 14, backgroundColor: it.cmd == 21 ? C.ok : C.accent, child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 12))),
        title: Text(kMissionCmds[it.cmd] ?? 'Command ${it.cmd}'),
        subtitle: Text(
          [
            if (it.cmd != 20 && it.cmd != 21) '${it.alt.toStringAsFixed(0)} m${it.altRef == 'above home' ? '' : ' ${it.altRef}'}',
            if (it.cmd == 19) '${it.p1.toStringAsFixed(0)} s',
            if (cmdHasPosition(it.cmd)) '${it.lat.toStringAsFixed(6)}, ${it.lon.toStringAsFixed(6)}',
          ].join(' · '),
          style: const TextStyle(fontSize: 11, color: C.muted),
        ),
        trailing: const Icon(Icons.edit, size: 18, color: C.faint),
        onTap: () => _edit(context, i),
      ),
    );
  }

  Future<void> _edit(BuildContext context, int i) async {
    setState(() => _selected = i);
    final it = mission.items[i];
    var cmd = it.cmd;
    final alt = TextEditingController(text: it.alt.toStringAsFixed(1));
    final p1 = TextEditingController(text: it.p1.toStringAsFixed(0));
    final lat = TextEditingController(text: it.lat.toStringAsFixed(7));
    final lon = TextEditingController(text: it.lon.toStringAsFixed(7));
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.of(ctx).viewInsets.bottom + 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Item ${i + 1}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            Pick<int>(label: 'Command', value: cmd, items: {...kMissionCmds, if (!kMissionCmds.containsKey(it.cmd)) it.cmd: 'Command ${it.cmd}'}, onChanged: (x) => setS(() => cmd = x)),
            if (cmd != 20 && cmd != 21)
              TextField(controller: alt, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Altitude ${it.altRef}', suffixText: 'm')),
            if (cmd == 19) ...[
              const SizedBox(height: 8),
              TextField(controller: p1, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Loiter time', suffixText: 's')),
            ],
            if (cmdHasPosition(cmd)) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: TextField(controller: lat, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true), decoration: const InputDecoration(labelText: 'Latitude'))),
                const SizedBox(width: 8),
                Expanded(child: TextField(controller: lon, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true), decoration: const InputDecoration(labelText: 'Longitude'))),
              ]),
            ],
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (cmdHasPosition(cmd)) OutlinedButton.icon(onPressed: () => Navigator.pop(ctx, 'move'), icon: const Icon(Icons.open_with), label: const Text('Move on map')),
              if (i > 0) OutlinedButton(onPressed: () => Navigator.pop(ctx, 'up'), child: const Text('Move up')),
              if (i < mission.items.length - 1) OutlinedButton(onPressed: () => Navigator.pop(ctx, 'down'), child: const Text('Move down')),
              OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: C.danger),
                  onPressed: () => Navigator.pop(ctx, 'delete'),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete')),
            ]),
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
            ]),
          ]),
        ),
      ),
    );
    setState(() => _selected = null);
    switch (action) {
      case 'save':
      case 'move':
        if (cmd != it.cmd) {
          it.p1 = it.p2 = it.p3 = it.p4 = 0; // they mean something else for the new command
          if (it.altRef == 'above home') it.frame = kFrameGlobalRelAltInt;
        }
        it.cmd = cmd;
        it.alt = double.tryParse(alt.text) ?? it.alt;
        if (cmd == 19) it.p1 = double.tryParse(p1.text) ?? it.p1;
        it.lat = double.tryParse(lat.text) ?? it.lat;
        it.lon = double.tryParse(lon.text) ?? it.lon;
        if (cmdHasPosition(cmd) && it.lat == 0 && it.lon == 0) {
          final c = _map.camera.center;
          it.lat = c.latitude;
          it.lon = c.longitude;
        }
        if (action == 'move') setState(() => _moving = i);
        mission.changed();
      case 'delete':
        mission.items.removeAt(i);
        mission.changed();
      case 'up':
        mission.items.insert(i - 1, mission.items.removeAt(i));
        mission.changed();
      case 'down':
        mission.items.insert(i + 1, mission.items.removeAt(i));
        mission.changed();
    }
  }

  void _centerDrone() {
    final st = v.state;
    if (st.lat == null) {
      final me = phoneLocation.pos;
      if (me != null && _mapReady) _map.move(LatLng(me.latitude, me.longitude), 17);
      return;
    }
    if (_mapReady) _map.move(LatLng(st.lat!, st.lon!), 18);
  }

  void _fit() {
    final pts = [for (final it in mission.items) if (cmdHasPosition(it.cmd) && (it.lat != 0 || it.lon != 0)) LatLng(it.lat, it.lon)];
    final st = v.state;
    if (st.homeLat != null) pts.add(LatLng(st.homeLat!, st.homeLon!));
    if (pts.isEmpty || !_mapReady) return;
    if (pts.length == 1) {
      _map.move(pts.first, 17);
      return;
    }
    _map.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(60)));
  }

  Future<void> _read(BuildContext context) async {
    if (!v.state.connected) {
      toast(context, 'Not connected', error: true);
      return;
    }
    if (mission.items.isNotEmpty &&
        !await confirm(context, title: 'Replace the plan?', body: 'Reading from the drone replaces the ${mission.items.length} items here.', action: 'Read')) {
      return;
    }
    setState(() => _job = 'Reading mission…');
    String? err;
    final items = await v.downloadMission(
      progress: (a, b) {
        if (mounted) setState(() => _job = 'Reading item $a / $b');
      },
      onError: (e) => err = e,
    );
    if (!mounted) return;
    setState(() => _job = null);
    if (items == null) {
      if (context.mounted) toast(context, err ?? 'Read failed', error: true);
      return;
    }
    mission.setAll(items.skip(1).toList());
    _fit();
    if (context.mounted) toast(context, 'Read ${items.length > 1 ? items.length - 1 : 0} items from the vehicle', ok: true);
  }

  Future<void> _write(BuildContext context) async {
    final st = v.state;
    if (!st.connected) {
      toast(context, 'Not connected', error: true);
      return;
    }
    if (mission.items.isEmpty) {
      toast(context, 'Mission is empty — tap the map to add waypoints');
      return;
    }
    if (st.homeLat == null && st.lat == null) {
      toast(context, 'No home or GPS position from the vehicle yet', error: true);
      return;
    }
    final items = mission.forVehicle(st);
    setState(() => _job = 'Writing mission…');
    final msg = await v.uploadMission(items, progress: (a, b) {
      if (mounted) setState(() => _job = 'Sending item $a / $b');
    });
    if (!mounted) return;
    setState(() => _job = null);
    if (context.mounted) toast(context, msg, ok: msg.startsWith('Mission written'), error: !msg.startsWith('Mission written'));
  }

  Future<void> _save(BuildContext context) async {
    final text = mission.toWpl(v.state);
    try {
      final uri = await FilePicker.saveFile(fileName: 'mission.waypoints', bytes: Uint8List.fromList(utf8.encode(text)), mimeType: 'text/plain');
      if (uri != null && context.mounted) toast(context, 'Saved mission', ok: true);
    } catch (e) {
      if (context.mounted) toast(context, 'Could not save: $e', error: true);
    }
  }

  Future<void> _open(BuildContext context) async {
    try {
      final files = await FilePicker.pickFiles(dialogTitle: 'Open mission');
      if (files.isEmpty) return;
      final text = await files.first.xFile.readAsString();
      mission.fromWpl(text);
      _fit();
      if (context.mounted) toast(context, 'Loaded ${mission.items.length} items from ${files.first.name}', ok: true);
    } catch (e) {
      if (context.mounted) toast(context, 'Could not open mission: $e', error: true);
    }
  }

  Widget _offline(BuildContext context) => CardBox(title: 'Offline maps', children: [
        const Text(
            'Every map tile you look at is saved on the phone. To prepare a flying field with no internet, zoom the map '
            'to it and download the satellite images for that area.',
            style: TextStyle(color: C.muted, fontSize: 13)),
        const SizedBox(height: 8),
        FutureBuilder(
          future: cacheSize(),
          builder: (context, snap) => Text(
              snap.hasData ? 'Saved: ${snap.data!.$1} tiles · ${(snap.data!.$2 / 1e6).toStringAsFixed(1)} MB' : 'Saved: …',
              style: const TextStyle(color: C.faint, fontSize: 12)),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.tonalIcon(
              onPressed: _job == null ? () => _download(context) : () => setState(() => _cancel = true),
              icon: Icon(_job != null && _job!.startsWith('Downloading') ? Icons.stop : Icons.download_for_offline),
              label: Text(_job != null && _job!.startsWith('Downloading') ? 'Cancel' : 'Download visible area')),
          TextButton(
              onPressed: _job == null
                  ? () async {
                      if (await confirm(context, title: 'Clear saved maps?', body: 'Deletes every saved map tile from the phone.', action: 'Clear')) {
                        await clearCache();
                        if (mounted) setState(() {});
                      }
                    }
                  : null,
              child: const Text('Clear saved maps')),
        ]),
      ]);

  Future<void> _download(BuildContext context) async {
    if (!_mapReady) return;
    const s = offlineSource;
    final b = _map.camera.visibleBounds;
    final z0 = (_map.camera.zoom.floor() - 4).clamp(1, s.maxZoom); // a little surrounding context too
    var tiles = tilesFor(b, z0, s.maxZoom);
    var maxZ = s.maxZoom;
    while (tiles.length > maxDownloadTiles && maxZ > z0) {
      maxZ--;
      tiles = tilesFor(b, z0, maxZ);
    }
    if (tiles.length > maxDownloadTiles) {
      toast(context, 'That area is too big. Zoom in to the flying field first.', error: true);
      return;
    }
    final ok = await confirm(context,
        title: 'Download this area?',
        body: '${tiles.length} Sentinel-2 satellite tiles (10 m detail), zoom $z0–$maxZ (about ${(tiles.length * 0.02).toStringAsFixed(0)} MB). '
            'Esri and street maps can\'t be bulk-downloaded under their terms; pan and zoom around the field while online to save them too. '
            '${maxZ < s.maxZoom ? 'Zoom in further to also get the most detailed level.' : ''}',
        action: 'Download');
    if (!ok) return;
    _cancel = false;
    setState(() => _job = 'Downloading 0 / ${tiles.length}');
    final (done, failed) = await downloadTiles(s, tiles, cancelled: () => _cancel, progress: (d, t, f) {
      if (mounted && d % 10 == 0) setState(() => _job = 'Downloading $d / $t${f > 0 ? ' · $f failed' : ''}');
    });
    if (!mounted) return;
    setState(() => _job = null);
    if (context.mounted) {
      toast(context, _cancel ? 'Download cancelled after $done tiles' : 'Downloaded ${done - failed} tiles${failed > 0 ? ' · $failed failed (no internet?)' : ''}',
          ok: failed == 0 && !_cancel, error: failed > 0);
    }
  }
}

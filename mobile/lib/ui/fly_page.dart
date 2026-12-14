/// Fly: map with the vehicle, attitude, telemetry, mode changes and the arm / return / land buttons.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../core/vehicle.dart';
import 'common.dart';
import 'connect_sheet.dart';
import 'mission.dart';
import 'tiles.dart';
import 'phone_location.dart';
import 'theme.dart';
import 'widgets.dart';


const _gpsFix = {0: 'no GPS', 1: 'no fix', 2: '2D', 3: '3D', 4: 'DGPS', 5: 'RTK float', 6: 'RTK fixed'};

class FlyPage extends StatefulWidget {
  final Vehicle v;
  const FlyPage(this.v, {super.key});
  @override
  State<FlyPage> createState() => _FlyPageState();
}

class _FlyPageState extends State<FlyPage> {
  final _map = MapController();
  bool _follow = true;
  bool _mapReady = false;
  int _src = 0;
  LatLng? _lastCentered;

  Vehicle get v => widget.v;

  void _maybeFollow() {
    final st = v.state;
    if (!_follow || !_mapReady || st.lat == null) return;
    final p = LatLng(st.lat!, st.lon!);
    if (_lastCentered == null) {
      _map.move(p, 17);
    } else if (const Distance().as(LengthUnit.Meter, _lastCentered!, p) > 0.5) {
      _map.move(p, _map.camera.zoom);
    }
    _lastCentered = p;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([phoneLocation, mission]),
      builder: (context, _) => VehicleBuilder(
      v: v,
      builder: (context) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeFollow());
        final st = v.state;
        return Stack(children: [
          _buildMap(),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(children: [
                _statusRow(context),
                const SizedBox(height: 8),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  AttitudeIndicator(roll: st.roll, pitch: st.pitch, heading: st.heading, size: 118),
                  const Spacer(),
                  Column(children: [
                    _mapButton(_follow ? Icons.gps_fixed : Icons.gps_not_fixed, () {
                      setState(() => _follow = !_follow);
                      _lastCentered = null;
                      _maybeFollow();
                    }, active: _follow),
                    const SizedBox(height: 8),
                    _mapButton(Icons.person_pin_circle, () => _centerOnMe(context), active: _me != null),
                    const SizedBox(height: 8),
                    _mapButton(Icons.layers, () {
                      setState(() => _src = (_src + 1) % tileSources.length);
                    }),
                  ]),
                ]),
                const SizedBox(height: 8),
                _prearmBanner(),
                const Spacer(),
                Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    color: Colors.black54,
                    child: Text(tileSources[_src].attribution, style: const TextStyle(fontSize: 9, color: Colors.white70)),
                  ),
                ),
                const SizedBox(height: 4),
                _telemetry(),
                const SizedBox(height: 8),
                _actions(context),
              ]),
            ),
          ),
        ]);
      },
    ));
  }

  LatLng? get _me {
    final p = phoneLocation.pos;
    return p == null ? null : LatLng(p.latitude, p.longitude);
  }

  void _centerOnMe(BuildContext context) {
    final me = _me;
    if (me == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(phoneLocation.status),
        action: SnackBarAction(label: 'Retry', onPressed: phoneLocation.retry),
      ));
      return;
    }
    setState(() => _follow = false);
    if (_mapReady) _map.move(me, math.max(_map.camera.zoom, 17));
  }

  Widget _buildMap() {
    final st = v.state;
    final t = tileSources[_src];
    final me = _me;
    final wps = [for (final it in mission.items) if (cmdHasPosition(it.cmd) && (it.lat != 0 || it.lon != 0)) LatLng(it.lat, it.lon)];
    final fenceOn = (v.params['FENCE_ENABLE'] ?? 0) >= 1 && ((v.params['FENCE_TYPE'] ?? 0).round() & 2) != 0;
    final fenceR = v.params['FENCE_RADIUS'];
    final markers = <Marker>[
      if (me != null)
        Marker(
          point: me,
          width: 22,
          height: 22,
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF2D8CFF),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 6)],
            ),
          ),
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
      if (st.lat != null)
        Marker(
          point: LatLng(st.lat!, st.lon!),
          width: 44,
          height: 44,
          child: Transform.rotate(
            angle: st.heading * math.pi / 180,
            child: const Icon(Icons.navigation, color: C.accentHi, size: 40,
                shadows: [Shadow(color: Colors.black, blurRadius: 6)]),
          ),
        ),
    ];
    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: const LatLng(20.5937, 78.9629),
        initialZoom: 4,
        maxZoom: t.maxZoom.toDouble() + 1,
        backgroundColor: C.bg,
        interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
        onMapReady: () => _mapReady = true,
        onLongPress: (_, p) => _mapMenu(context, p),
        onPositionChanged: (_, hasGesture) {
          if (hasGesture && _follow) setState(() => _follow = false);
        },
      ),
      children: [
        ...tileLayers(t),
        if (fenceOn && fenceR != null && st.homeLat != null)
          CircleLayer(circles: [
            CircleMarker(
              point: LatLng(st.homeLat!, st.homeLon!),
              radius: fenceR,
              useRadiusInMeter: true,
              color: const Color(0x14E5202E),
              borderColor: C.accent,
              borderStrokeWidth: 2,
            ),
          ]),
        if (wps.isNotEmpty)
          PolylineLayer(polylines: [
            Polyline(points: [if (st.homeLat != null) LatLng(st.homeLat!, st.homeLon!), ...wps], color: C.warn.withAlpha(200), strokeWidth: 2.5),
          ]),
        if (wps.isNotEmpty)
          MarkerLayer(markers: [
            for (var i = 0; i < wps.length; i++)
              Marker(
                point: wps[i],
                width: 22,
                height: 22,
                child: Container(
                  decoration: BoxDecoration(color: C.warn, shape: BoxShape.circle, border: Border.all(color: Colors.black, width: 1.5)),
                  alignment: Alignment.center,
                  child: Text('${i + 1}', style: const TextStyle(color: Colors.black, fontSize: 10, fontWeight: FontWeight.w800)),
                ),
              ),
          ]),
        if (me != null)
          CircleLayer(circles: [
            CircleMarker(
              point: me,
              radius: phoneLocation.pos!.accuracy,
              useRadiusInMeter: true,
              color: const Color(0x332D8CFF),
              borderColor: const Color(0x882D8CFF),
              borderStrokeWidth: 1,
            ),
          ]),
        MarkerLayer(markers: markers),
      ],
    );
  }

  Widget _mapButton(IconData icon, VoidCallback onTap, {bool active = false}) => Material(
        color: C.surface.withAlpha(220),
        shape: const CircleBorder(side: BorderSide(color: C.border)),
        child: IconButton(onPressed: onTap, icon: Icon(icon, color: active ? C.accentHi : C.text)),
      );

  Widget _statusRow(BuildContext context) {
    final st = v.state;
    final Pill conn;
    if (!v.isOpen) {
      conn = Pill.danger('Connect', icon: Icons.link_off, onTap: () => showConnectSheet(context, v));
    } else if (!st.connected) {
      conn = Pill.warn(st.lastHeartbeat == null ? 'Waiting…' : 'Link lost',
          icon: Icons.sync_problem, onTap: () => showConnectSheet(context, v));
    } else {
      conn = Pill.ok(v.firmware.name, icon: Icons.link, onTap: () => showConnectSheet(context, v));
    }
    return Row(children: [
      Flexible(child: conn),
      const SizedBox(width: 6),
      if (st.connected) ...[
        st.armed ? Pill.danger('ARMED') : const Pill('DISARMED', fg: C.muted),
        const SizedBox(width: 6),
        Flexible(
          child: Pill(st.mode, fg: C.text, bg: C.accentSoft, icon: Icons.expand_more,
              onTap: () => _pickMode(context)),
        ),
      ],
    ]);
  }

  Widget _prearmBanner() {
    final st = v.state;
    if (!st.connected || st.armed) return const SizedBox.shrink();
    final now = DateTime.now();
    final recent = st.prearm.entries.where((e) => now.difference(e.value).inSeconds < 35).map((e) => e.key).toList();
    if (recent.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
          color: C.warnSoft.withAlpha(235), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFF5A4418))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Not ready to arm', style: TextStyle(color: C.warn, fontWeight: FontWeight.w700)),
        for (final r in recent.take(4)) Text('• $r', style: const TextStyle(color: C.text, fontSize: 13)),
      ]),
    );
  }

  Widget _telemetry() {
    final st = v.state;
    final live = st.connected;
    String f(double x, [int d = 1]) => live ? x.toStringAsFixed(d) : '—';

    final cells = st.battV > 5 ? (st.battV / 4.2).round() : 0;
    final per = cells > 0 ? st.battV / cells : 0.0;
    final bcol = cells > 0 && per < 3.5 ? C.danger : (cells > 0 && per < 3.7 ? C.warn : null);
    final gcol = st.gpsFix >= 3 && st.sats >= 8 ? C.ok : (st.gpsFix >= 2 ? C.warn : C.danger);
    final rssiPct = st.rcRssi != 255 ? (st.rcRssi / 2.54).round() : null;
    final rcol = rssiPct == null ? null : (rssiPct > 60 ? C.ok : (rssiPct > 30 ? C.warn : C.danger));
    final d = st.distHome();
    final me = _me;
    final toMe = me != null && st.lat != null ? const Distance().as(LengthUnit.Meter, me, LatLng(st.lat!, st.lon!)) : null;

    final tiles = [
      Tile('ALT', f(st.altRel), 'm'),
      Tile('SPEED', f(st.groundspeed), 'm/s'),
      Tile('CLIMB', live ? (st.climb >= 0 ? '+' : '') + st.climb.toStringAsFixed(1) : '—', 'm/s'),
      Tile('HOME', live && d != null ? d.toStringAsFixed(0) : '—', 'm'),
      Tile('BATT', live && st.battV > 0 ? st.battV.toStringAsFixed(2) : '—', 'V',
          color: live ? bcol : null,
          sub: live && cells > 0 ? '${cells}S · ${per.toStringAsFixed(2)}/cell${st.battPct >= 0 ? ' · ${st.battPct}%' : ''}' : null),
      Tile('GPS', live ? '${st.sats}' : '—', 'sats',
          color: live ? gcol : null, sub: live ? '${_gpsFix[st.gpsFix] ?? '?'} · HDOP ${st.hdop.toStringAsFixed(1)}' : null),
      Tile('RC', live ? (st.rcCount == 0 ? '—' : (rssiPct?.toString() ?? '?')) : '—', st.rcCount == 0 ? '' : '%',
          color: live ? (st.rcCount == 0 ? C.danger : rcol) : null,
          sub: live ? (st.rcCount == 0 ? 'no receiver' : '${st.rcCount} ch') : null),
      Tile('TO ME', live && toMe != null ? toMe.toStringAsFixed(0) : '—', 'm',
          sub: phoneLocation.pos == null ? 'no phone GPS' : '±${phoneLocation.pos!.accuracy.toStringAsFixed(0)} m'),
    ];
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
          color: C.surface.withAlpha(225), borderRadius: BorderRadius.circular(14), border: Border.all(color: C.border)),
      child: LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth > 520 ? 8 : 4;
        final w = (c.maxWidth - (cols - 1) * 6) / cols;
        return Wrap(spacing: 6, runSpacing: 6, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
      }),
    );
  }

  Widget _actions(BuildContext context) {
    final st = v.state;
    final fw = v.firmware;
    final enabled = st.connected;
    return Row(children: [
      Expanded(
        flex: 3,
        child: SizedBox(
          height: 54,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: st.armed ? C.dangerSoft : C.accent,
              foregroundColor: st.armed ? C.danger : Colors.white,
              side: st.armed ? const BorderSide(color: Color(0xFF6B272C)) : null,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: enabled ? () => _toggleArm(context) : null,
            icon: Icon(st.armed ? Icons.power_settings_new : Icons.flight_takeoff),
            label: Text(st.armed ? 'DISARM' : 'ARM', style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1)),
          ),
        ),
      ),
      if (fw.rtl != null) ...[
        const SizedBox(width: 8),
        Expanded(flex: 2, child: _modeButton(context, fw.rtl!, 'Return', Icons.home, enabled)),
      ],
      if (fw.rtl != null && phoneLocation.usable) ...[
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: SizedBox(
            height: 54,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                backgroundColor: const Color(0xFF0E2340).withAlpha(235),
                foregroundColor: const Color(0xFF8CC2FF),
                side: const BorderSide(color: Color(0xFF2D8CFF)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: enabled && st.lat != null ? () => _returnToMe(context) : null,
              icon: const Icon(Icons.person_pin_circle, size: 20),
              label: Text(st.armed ? 'To me' : 'Home here', overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
      ],
      if (fw.land != null) ...[
        const SizedBox(width: 8),
        Expanded(flex: 2, child: _modeButton(context, fw.land!.$1, fw.land!.$2, Icons.flight_land, enabled)),
      ],
    ]);
  }

  Widget _modeButton(BuildContext context, String mode, String label, IconData icon, bool enabled) => SizedBox(
        height: 54,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            backgroundColor: C.surface.withAlpha(230),
            foregroundColor: C.text,
            side: const BorderSide(color: C.borderHi),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: enabled ? () => _setMode(context, mode) : null,
          icon: Icon(icon, size: 20),
          label: Text(label, overflow: TextOverflow.ellipsis),
        ),
      );

  Future<void> _toggleArm(BuildContext context) async {
    final st = v.state;
    final arming = !st.armed;
    final airborne = st.armed && (st.altRel > 1.0 || st.throttle > 0);
    final ok = await confirm(
      context,
      title: arming ? 'Arm motors?' : 'Disarm motors?',
      body: arming
          ? 'Motors will spin when armed.\n\nAre props clear of people and objects?'
          : airborne
              ? 'The vehicle looks like it is in the air (${st.altRel.toStringAsFixed(1)} m). '
                  'Disarming now cuts the motors and it will fall.\n\nUse ${v.firmware.land?.$2 ?? 'Return'} instead to bring it down.'
              : 'Stop the motors?',
      action: arming ? 'Arm' : 'Disarm',
      danger: true,
    );
    if (!ok || !context.mounted) return;
    final r = await v.arm(arming);
    if (context.mounted) _report(context, arming ? 'Arm' : 'Disarm', r);
  }

  /// Long-press on the map: fly there (GUIDED), or move home there.
  Future<void> _mapMenu(BuildContext context, LatLng p) async {
    final st = v.state;
    final fw = v.firmware;
    if (!st.connected) return;
    final canFly = fw.guided != null && st.armed;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('${p.latitude.toStringAsFixed(6)}, ${p.longitude.toStringAsFixed(6)}', style: mono.copyWith(color: C.muted)),
          ),
          ListTile(
            enabled: canFly,
            leading: const Icon(Icons.near_me),
            title: Text(fw.key == 'rover' ? 'Drive here' : 'Fly here'),
            subtitle: Text(fw.guided == null ? 'Not available for ${fw.name}' : (st.armed ? 'Switches to ${fw.guided}' : 'Arm and take off first')),
            onTap: () => Navigator.pop(ctx, 'fly'),
          ),
          ListTile(
            leading: const Icon(Icons.home),
            title: const Text('Set home here'),
            subtitle: Text('${fw.rtl ?? 'Return'} and failsafes come back here'),
            onTap: () => Navigator.pop(ctx, 'home'),
          ),
          ListTile(
            leading: const Icon(Icons.add_location_alt),
            title: const Text('Add waypoint here'),
            subtitle: const Text('Adds to the mission on the Plan page'),
            onTap: () => Navigator.pop(ctx, 'wp'),
          ),
        ]),
      ),
    );
    if (!context.mounted || choice == null) return;
    if (choice == 'wp') {
      mission.add(p.latitude, p.longitude);
      toast(context, 'Added waypoint ${mission.items.length}');
    } else if (choice == 'home') {
      final alt = v.homeAltMsl;
      if (alt == null) {
        toast(context, 'The vehicle hasn\'t reported its altitude yet', error: true);
        return;
      }
      if (!await confirm(context, title: 'Set home here?', body: '${fw.rtl ?? 'Return'} and failsafes will bring the vehicle back to this point.', action: 'Set home')) {
        return;
      }
      final r = await v.setHome(p.latitude, p.longitude, alt);
      if (context.mounted) toast(context, r == 0 ? 'Home moved' : 'Set home: ${r < 0 ? 'no answer' : kMavResult[r]}', ok: r == 0, error: r != 0);
    } else if (choice == 'fly') {
      final ctl = TextEditingController(text: '${(st.altRel < 15 ? 15 : st.altRel).round()}');
      final isRover = fw.key == 'rover';
      final alt = isRover
          ? 0.0
          : await showDialog<double>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Fly here'),
                content: TextField(
                  controller: ctl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Altitude above home', suffixText: 'm'),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () {
                        final a = double.tryParse(ctl.text);
                        Navigator.pop(ctx, a == null ? null : a.clamp(2, 120).toDouble());
                      },
                      child: const Text('Go')),
                ],
              ),
            );
      if (alt == null || !context.mounted) return;
      if (st.mode != fw.guided) {
        final r = await v.setMode(fw.guided!);
        if (r != 0) {
          if (context.mounted) _report(context, fw.guided!, r);
          return;
        }
      }
      v.guidedGoto(p.latitude, p.longitude, alt);
      if (context.mounted) toast(context, isRover ? 'Driving to the point' : 'Flying to the point at ${alt.round()} m');
    }
  }

  /// Armed: move home to the phone and return there. Disarmed: just move home to the phone.
  Future<void> _returnToMe(BuildContext context) async {
    final p = phoneLocation.pos;
    final st = v.state;
    if (p == null || st.lat == null) return;
    final dist = const Distance().as(LengthUnit.Meter, LatLng(p.latitude, p.longitude), LatLng(st.lat!, st.lon!));
    final rtl = v.firmware.rtl!;
    // ArduCopter 4.7+ uses RTL_ALT_M (metres); older versions RTL_ALT (cm).
    final rtlAlt = v.params['RTL_ALT_M'] ?? (v.params['RTL_ALT'] != null ? v.params['RTL_ALT']! / 100 : null);
    final acc = p.accuracy;
    final ok = await confirm(
      context,
      title: st.armed ? 'Return to your phone?' : 'Set home to your phone?',
      body: st.armed
          ? 'Home moves to where your phone is now (${dist.toStringAsFixed(0)} m from the drone, phone GPS ±${acc.toStringAsFixed(0)} m), '
              'then the drone switches to $rtl, flies back${rtlAlt != null ? ' at ${rtlAlt.toStringAsFixed(0)} m' : ''} and lands there.\n\n'
              'Step a few metres away from where you are standing so it doesn\'t land on you. '
              'If you walk away afterwards it still goes to this spot.'
          : 'Home moves to where your phone is now (${dist.toStringAsFixed(0)} m from the drone, phone GPS ±${acc.toStringAsFixed(0)} m). '
              '$rtl and failsafes will bring the drone back here instead of where it was armed.',
      action: st.armed ? 'Return to me' : 'Set home',
      danger: st.armed,
    );
    if (!ok || !context.mounted) return;
    // Use the newest fix, in case the phone moved while the dialog was open.
    final now = phoneLocation.pos ?? p;
    String? err;
    if (st.armed) {
      err = await v.returnTo(now.latitude, now.longitude);
    } else {
      final alt = v.homeAltMsl;
      if (alt == null) {
        err = 'the vehicle hasn\'t reported its altitude yet';
      } else {
        final r = await v.setHome(now.latitude, now.longitude, alt);
        if (r != 0) err = r < 0 ? 'no answer from the vehicle' : kMavResult[r] ?? 'result $r';
      }
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(err == null
          ? (st.armed ? 'Returning to your phone' : 'Home set to your phone')
          : '${st.armed ? 'Return to me' : 'Set home'} failed: $err'),
      backgroundColor: err == null ? C.okSoft : C.dangerSoft,
    ));
  }

  Future<void> _setMode(BuildContext context, String mode) async {
    final r = await v.setMode(mode);
    if (context.mounted) _report(context, mode, r);
  }

  void _report(BuildContext context, String what, int r) {
    if (r == 0) return;
    final why = r < 0 ? 'no answer from the vehicle' : (kMavResult[r] ?? 'result $r');
    var msg = '$what: $why';
    final pre = v.state.prearm.keys.toList();
    if (r != 0 && what == 'Arm' && pre.isNotEmpty) msg += ' — ${pre.last}';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), backgroundColor: C.dangerSoft));
  }

  Future<void> _pickMode(BuildContext context) async {
    final names = v.firmware.modeNames();
    final quick = v.firmware.quickModes.where(names.contains).toSet();
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, scroll) => ListView(controller: scroll, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Flight mode', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          ),
          for (final n in names)
            ListTile(
              title: Text(n, style: TextStyle(fontWeight: quick.contains(n) ? FontWeight.w600 : FontWeight.normal)),
              trailing: n == v.state.mode ? const Icon(Icons.check, color: C.accentHi) : null,
              onTap: () => Navigator.pop(ctx, n),
            ),
        ]),
      ),
    );
    if (picked != null && context.mounted) await _setMode(context, picked);
  }
}

/// The mission being planned, shared by the Plan and Fly pages, plus QGC WPL 110 file reading / writing
/// (the Mission Planner / QGroundControl .waypoints format, same as the desktop app).
library;

import 'package:flutter/foundation.dart';

import '../core/vehicle.dart';

const Map<int, String> kMissionCmds = {16: 'Waypoint', 22: 'Takeoff', 19: 'Loiter (time)', 21: 'Land', 20: 'Return home'};

/// Commands with no position of their own.
bool cmdHasPosition(int cmd) => cmd != 20 && cmd != 22;

class MissionStore extends ChangeNotifier {
  final List<MissionItem> items = []; // without home (item 0)
  double defaultAlt = 20;
  bool autoTakeoff = true;
  bool autoRtl = true;

  void changed() => notifyListeners();

  void add(double lat, double lon) {
    items.add(MissionItem(16, lat, lon, defaultAlt));
    notifyListeners();
  }

  void setAll(List<MissionItem> list) {
    items
      ..clear()
      ..addAll(list);
    notifyListeners();
  }

  /// Items to send to the vehicle: home first, then take-off / return added if wanted.
  List<MissionItem> forVehicle(VehicleState st) {
    final hl = st.homeLat ?? st.lat ?? 0, hn = st.homeLon ?? st.lon ?? 0;
    final body = [for (final i in items) i.copy()];
    if (autoTakeoff && (body.isEmpty || body.first.cmd != 22)) {
      final first = body.where((i) => i.lat != 0 || i.lon != 0).firstOrNull;
      body.insert(0, MissionItem(22, 0, 0, first?.alt ?? defaultAlt, frame: first?.frame ?? kFrameGlobalRelAltInt));
    }
    if (autoRtl && (body.isEmpty || ![20, 21].contains(body.last.cmd))) {
      body.add(MissionItem(20, 0, 0, 0));
    }
    return [MissionItem(16, hl, hn, 0), ...body];
  }

  String toWpl(VehicleState st) {
    final out = StringBuffer('QGC WPL 110\n');
    final all = forVehicle(st);
    for (var seq = 0; seq < all.length; seq++) {
      final it = all[seq];
      out.write('$seq\t${seq == 0 ? 1 : 0}\t${seq == 0 ? 0 : const {5: 0, 6: 3, 11: 10}[it.frame] ?? it.frame}\t${it.cmd}\t${it.p1}\t${it.p2}\t${it.p3}\t${it.p4}\t'
          '${it.lat.toStringAsFixed(8)}\t${it.lon.toStringAsFixed(8)}\t${it.alt.toStringAsFixed(6)}\t1\n');
    }
    return out.toString();
  }

  /// Loads a .waypoints file. Throws FormatException if it isn't one.
  void fromWpl(String text) {
    final lines = text.split(RegExp(r'\r?\n'));
    if (lines.isEmpty || !lines.first.startsWith('QGC WPL')) throw const FormatException('not a QGC WPL file');
    final list = <MissionItem>[];
    for (final ln in lines.skip(1)) {
      final p = ln.split('\t');
      if (p.length < 12 || int.tryParse(p[0]) == 0) continue;
      list.add(MissionItem(int.parse(p[3]), double.parse(p[8]), double.parse(p[9]), double.parse(p[10]),
          p1: double.parse(p[4]), p2: double.parse(p[5]), p3: double.parse(p[6]), p4: double.parse(p[7]), frame: int.parse(p[2])));
    }
    setAll(list);
  }
}

final mission = MissionStore();

import 'package:flutter_test/flutter_test.dart';
import 'package:flightdeck_mobile/core/vehicle.dart';
import 'package:flightdeck_mobile/ui/mission.dart';

void main() {
  test('a low battery is not taken for a smaller full one', () {
    final st = VehicleState()..setVoltage(14.0);
    expect(st.cells, 4);
    st.setVoltage(25.2);
    st.setVoltage(20.4);
    expect(st.cells, 6);
    st.setVoltage(0);
    expect(st.cells, 0);
  });

  test('PX4 integer parameters', () {
    for (final (type, x) in [(6, 5.0), (6, -1.0), (6, 1000000.0), (2, -3.0), (3, 60000.0), (9, 0.5)]) {
      expect(paramDecode(paramEncode(x, type), type), x);
    }
  });

  test('take-off altitude comes from the first item with a position', () {
    final m = MissionStore()..setAll([MissionItem(178, 0, 0, 0, p2: 7, frame: 0), MissionItem(16, 1, 2, 30)]);
    final takeoff = m.forVehicle(VehicleState())[1];
    expect((takeoff.cmd, takeoff.alt, takeoff.frame), (22, 30.0, kFrameGlobalRelAltInt));
    expect(m.items[0].altRef, 'above home');
  });

  test('mission files keep altitude frames and all settings', () {
    final m = MissionStore()
      ..autoTakeoff = false
      ..autoRtl = false
      ..setAll([
        MissionItem(178, 0, 0, 0, p1: 1, p2: 7, p3: -1),
        MissionItem(16, 1.1, 2.1, 930, p4: 90, frame: 0),
      ]);
    m.fromWpl(m.toWpl(VehicleState()));
    expect(m.items[0].p2, 7);
    expect(m.items[0].altRef, 'above home');
    expect(m.items[1].frame, 0);
    expect(m.items[1].alt, 930);
    expect(m.items[1].p4, 90);
  });
}

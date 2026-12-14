import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flightdeck_mobile/core/vehicle.dart';
import 'package:flightdeck_mobile/ui/fly_page.dart';
import 'package:flightdeck_mobile/ui/messages_page.dart';
import 'package:flightdeck_mobile/ui/params_page.dart';
import 'package:flightdeck_mobile/ui/theme.dart';

Vehicle fakeVehicle() {
  final v = Vehicle();
  final st = v.state
    ..connected = true
    ..armed = true
    ..mode = 'ALT_HOLD'
    ..roll = 0.2
    ..pitch = -0.1
    ..heading = 274
    ..altRel = 123.4
    ..groundspeed = 14.2
    ..climb = -2.5
    ..battV = 15.12
    ..battPct = 47
    ..gpsFix = 3
    ..sats = 14
    ..hdop = 0.8
    ..rcCount = 16
    ..rcRssi = 180
    ..lat = 12.97
    ..lon = 77.59
    ..homeLat = 12.971
    ..homeLon = 77.591;
  st.prearm['Gyros inconsistent'] = DateTime.now();
  v.messages.add(StatusLine(DateTime.now(), 4, 'PreArm: Battery 1 below minimum arming voltage, a long one'));
  for (var i = 0; i < 50; i++) {
    v.params['SOME_LONG_PARAMETER_$i'] = i * 1.25;
  }
  return v;
}

void main() {
  for (final size in const [Size(360, 640), Size(412, 915), Size(915, 412)]) {
    testWidgets('pages fit at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final v = fakeVehicle();
      for (final page in [FlyPage(v), MessagesPage(v), ParamsPage(v)]) {
        await tester.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: page)));
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }
    });
  }
}

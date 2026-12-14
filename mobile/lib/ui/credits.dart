/// Credits and licences for things the app bundles or uses but didn't write itself. Flutter's licence page
/// already lists every Dart/Flutter package automatically; these add the data and map sources.
library;

import 'package:flutter/foundation.dart';

void registerCredits() {
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(['ArduPilot parameter descriptions'], '''
The parameter names, descriptions, ranges and units in assets/params/ are converted from ArduPilot's
parameter metadata (apm.pdef.xml, published at autotest.ardupilot.org).

Copyright the ArduPilot Dev Team and contributors. Licensed under the GNU General Public License v3.0.
Source: https://github.com/ArduPilot/ardupilot''');
    yield const LicenseEntryWithLineBreaks(['MAVLink message definitions'], '''
lib/mavlink/defs.dart is generated from the MAVLink message definitions shipped with pymavlink.

MAVLink: https://mavlink.io, https://github.com/mavlink/mavlink
The generated language bindings are MIT licensed; the definitions and pymavlink are LGPL-3.0.''');
    yield const LicenseEntryWithLineBreaks(['Map data'], '''
Satellite imagery: © Esri, Maxar, Earthstar Geographics (Esri World Imagery). Used under Esri's terms of use;
tiles are cached only as you view them.

Street map: © OpenStreetMap contributors, available under the Open Database License (ODbL).
https://www.openstreetmap.org/copyright. Tiles from tile.openstreetmap.org are used under the OSM tile usage
policy and are cached only as you view them, never bulk-downloaded.

Offline satellite imagery: Sentinel-2 cloudless 2016 (https://s2maps.eu) by EOX IT Services GmbH
(contains modified Copernicus Sentinel data 2016 & 2017), licensed under Creative Commons Attribution 4.0.''');
    yield const LicenseEntryWithLineBreaks(['Thanks'], '''
FlightDeck builds on the work of the ArduPilot, PX4 and MAVLink projects. Its mission (.waypoints) and
parameter (.param) files are compatible with Mission Planner and QGroundControl, and its tuning
calculator and log checks follow ArduPilot's published guidance. FlightDeck is an independent project and is
not affiliated with or endorsed by any of them.''');
  });
}

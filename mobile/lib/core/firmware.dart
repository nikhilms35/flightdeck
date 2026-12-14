/// Firmware knowledge, mirroring the desktop app's flightdeck/firmware.py.
library;

import '../mavlink/defs.dart';

const int kAutopilotArdupilot = 3;
const int kAutopilotPx4 = 12;
const int kModeFlagCustomModeEnabled = 1;

class Firmware {
  final String key;
  final String name;
  final String family; // ardupilot | px4
  final Map<int, String> modes; // ArduPilot: custom_mode -> name
  final List<String> quickModes;
  final String? rtl;
  final (String, String)? land; // (mode, button label)
  final String? guided;
  final String vehicle; // "drone", "plane"... for help text
  final List<String> setupPages;
  final List<String> pages; // extra pages that apply: Plan, Ports, Tune, Logs
  /// (channel param, slot param with {} for 1-6, fixed options or null to use the mode list)
  final (String, String, Map<int, String>?)? modeSwitch;
  final String notes;
  final String suggested;

  const Firmware({
    required this.key,
    required this.name,
    required this.family,
    required this.modes,
    required this.quickModes,
    this.rtl,
    this.land,
    this.guided,
    this.vehicle = 'vehicle',
    this.setupPages = const [],
    this.pages = const [],
    this.modeSwitch,
    this.notes = '',
    this.suggested = '',
  });

  bool has(String page) => pages.contains(page);

  bool get isPx4 => family == 'px4';

  String modeName(int baseMode, int customMode) {
    if (isPx4) return _px4ModeName(customMode);
    return modes[customMode] ?? 'MODE $customMode';
  }

  List<String> modeNames() {
    final names = isPx4 ? kPx4Modes.keys.toList() : modes.values.toList();
    final quick = quickModes.where(names.contains).toList();
    final rest = names.toSet().difference(quick.toSet()).toList()..sort();
    return [...quick, ...rest];
  }

  /// param1..param3 for MAV_CMD_DO_SET_MODE, or null if the firmware has no such mode.
  List<double>? setModeParams(String name) {
    if (isPx4) {
      final v = kPx4Modes[name];
      return v?.map((e) => e.toDouble()).toList();
    }
    final num = modes.entries.where((e) => e.value == name).map((e) => e.key).firstOrNull;
    if (num == null) return null;
    return [kModeFlagCustomModeEnabled.toDouble(), num.toDouble()];
  }

  static String _px4ModeName(int customMode) {
    final main = (customMode >> 16) & 0xff;
    final sub = (customMode >> 24) & 0xff;
    for (final e in kPx4Modes.entries) {
      if (e.value[1] == main && e.value[2] == sub) return e.key;
    }
    for (final e in kPx4Modes.entries) {
      if (e.value[1] == main) return e.key;
    }
    return 'MODE $main/$sub';
  }
}

const copter = Firmware(
  key: 'copter',
  name: 'ArduCopter',
  family: 'ardupilot',
  modes: kCopterModes,
  quickModes: ['STABILIZE', 'ALT_HOLD', 'LOITER', 'POSHOLD', 'RTL', 'LAND', 'ACRO', 'AUTO', 'GUIDED', 'BRAKE'],
  rtl: 'RTL',
  land: ('LAND', 'Land'),
  guided: 'GUIDED',
  vehicle: 'drone',
  modeSwitch: ('FLTMODE_CH', 'FLTMODE{}', null),
  setupPages: ['Frame', 'Accelerometer', 'Compass', 'Radio', 'Flight modes', 'Motor test', 'Motor direction',
      'Battery & failsafe', 'Geofence'],
  pages: ['Plan', 'Ports', 'Tune', 'Logs'],
  suggested: 'Suggested for a first flight: STABILIZE / ALT_HOLD / LOITER on a 3-position switch, '
      'and put RTL within easy reach.',
);
const _arduSetup = ['Accelerometer', 'Compass', 'Radio', 'Flight modes', 'Battery & failsafe', 'Geofence'];
const plane = Firmware(
  key: 'plane',
  name: 'ArduPlane',
  family: 'ardupilot',
  modes: kPlaneModes,
  quickModes: ['MANUAL', 'FBWA', 'FBWB', 'CRUISE', 'STABILIZE', 'LOITER', 'CIRCLE', 'RTL', 'AUTO', 'TAKEOFF',
      'AUTOTUNE', 'QSTABILIZE', 'QHOVER', 'QLOITER', 'QLAND', 'QRTL'],
  rtl: 'RTL',
  vehicle: 'plane',
  modeSwitch: ('FLTMODE_CH', 'FLTMODE{}', null),
  setupPages: _arduSetup,
  pages: ['Plan', 'Ports', 'Logs'],
  notes: 'ArduPlane: motor test, motor direction and Tune are for multirotors and are hidden. '
      'Check control surfaces move the right way in MANUAL before every first flight.',
  suggested: 'Suggested: MANUAL / FBWA / AUTO or RTL on a 3-position switch. FBWA is the easiest mode to fly a plane in.',
);
const rover = Firmware(
  key: 'rover',
  name: 'ArduRover',
  family: 'ardupilot',
  modes: kRoverModes,
  quickModes: ['MANUAL', 'ACRO', 'STEERING', 'HOLD', 'LOITER', 'AUTO', 'RTL', 'SMART_RTL', 'GUIDED'],
  rtl: 'RTL',
  land: ('HOLD', 'Hold'),
  guided: 'GUIDED',
  vehicle: 'rover',
  modeSwitch: ('MODE_CH', 'MODE{}', null),
  setupPages: _arduSetup,
  pages: ['Plan', 'Ports', 'Logs'],
  notes: 'ArduRover / boat: the multirotor motor pages and Tune are hidden.',
  suggested: 'Suggested: MANUAL / HOLD / AUTO on a 3-position switch, with RTL within reach.',
);
const sub = Firmware(
  key: 'sub',
  name: 'ArduSub',
  family: 'ardupilot',
  modes: kSubModes,
  quickModes: ['MANUAL', 'STABILIZE', 'ALT_HOLD', 'POSHOLD', 'ACRO', 'SURFACE', 'AUTO', 'GUIDED', 'CIRCLE'],
  land: ('SURFACE', 'Surface'),
  vehicle: 'sub',
  setupPages: ['Accelerometer', 'Compass', 'Battery & failsafe'],
  pages: ['Ports', 'Logs'],
  notes: 'ArduSub support is basic: telemetry, modes, parameters, logs and sensor calibration. '
      'ArduSub is flown with a joystick, so there is no mode-switch page.',
);
const px4 = Firmware(
  key: 'px4',
  name: 'PX4',
  family: 'px4',
  modes: {},
  quickModes: ['MANUAL', 'STABILIZED', 'ALTCTL', 'POSCTL', 'LOITER', 'MISSION', 'RTL', 'LAND', 'TAKEOFF', 'ACRO'],
  rtl: 'RTL',
  land: ('LAND', 'Land'),
  modeSwitch: ('RC_MAP_FLTMODE', 'COM_FLTMODE{}', kPx4SwitchModes),
  setupPages: ['Radio', 'Flight modes'],
  notes: 'PX4 support is basic: telemetry, map, mode changes, arming, radio check, the mode switch and the raw '
      'parameter list. Do sensor calibration, airframe and failsafe setup in QGroundControl.',
  suggested: 'Suggested: Position / Altitude / Manual (or Stabilized) on a 3-position switch, with Return within reach.',
);

const Map<int, String> kPx4SwitchModes = {
  -1: 'Unassigned', 0: 'Manual', 8: 'Stabilized', 6: 'Acro', 1: 'Altitude', 2: 'Position', 4: 'Hold', 3: 'Mission',
  5: 'Return', 11: 'Land', 10: 'Takeoff', 12: 'Follow Me', 13: 'Precision Land', 7: 'Offboard',
};

const Map<String, Firmware> allFirmware = {
  'copter': copter,
  'plane': plane,
  'rover': rover,
  'sub': sub,
  'px4': px4,
};

/// Firmware for a HEARTBEAT's autopilot and type, or null if unsupported.
Firmware? detectFirmware(int autopilot, int type) {
  if (autopilot == kAutopilotPx4) return px4;
  if (autopilot == kAutopilotArdupilot) {
    final key = kTypeToKey[type];
    return key == null ? null : allFirmware[key];
  }
  return null;
}

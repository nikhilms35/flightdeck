# FlightDeck Mobile

A phone companion to the FlightDeck desktop ground station, for ArduPilot (Copter, Plane, Rover, Sub) and PX4.
Written in Flutter, so the same code builds for Android and iOS.

It has every page of the desktop app except the 3D view and the Claude chat. The tabs are Fly, Plan, Params,
Messages and More. More holds Setup, Tune, Ports, Graphs and Logs. Pages that don't apply to the connected
firmware are hidden.

- **Fly**: satellite or street map with the vehicle, home, the planned mission and the fence circle. It shows an
  attitude indicator, altitude, speed, climb, distance home, battery (with cell count and per-cell voltage), GPS
  and RC link quality. You can change flight mode, arm and disarm, and use one-tap Return and Land. Pre-arm
  problems are shown when the vehicle won't arm. Long-press the map for **Fly here**, **Set home here** or **Add
  waypoint**. **To me** sets home to the phone's GPS position and returns there.
- **Offline maps**: download the area on screen while you have internet, so the map works on the Backpack's
  Wi-Fi, which has no internet. The download saves Sentinel-2 imagery (CC BY 4.0, 10 m per pixel), shown under
  the Esri layer. Esri and street tiles are saved only as you view them, because their terms don't allow bulk
  downloads. Pan and zoom around the field while online to have them sharp offline too.
- **Plan**: tap the map to add waypoints and edit each one. You can read and write the mission to the vehicle, and
  save or open mission files.
- **Params**: the full parameter list with search, descriptions and editing. **Save file** and **Load file**
  handle `.param` files. A loaded file shows only the values that differ, for you to review before writing.
- **Messages**: status text from the vehicle, coloured by severity, with an unread badge for warnings.
- **Setup**:
  - frame
  - accelerometer and compass calibration
  - radio calibration
  - flight modes
  - motor test and motor direction
  - failsafes
  - fence
- **Tune**: starting values from prop size and battery, rate PIDs, angles, filters, AutoTune and hover.
- **Ports**: what each serial port is used for, with presets for ELRS, SiK, GPS and others.
- **Graphs**: live vibration and other telemetry, up to 10 minutes.
- **Logs**: download dataflash logs (or open any `.bin`), keep and share them. Each log opens with the same
  automatic analysis as the desktop app (a verdict plus 14 checks), a timeline and free plotting. Over ELRS or
  Wi-Fi downloads run at a few kB/s; a USB OTG cable is much faster.

The screen stays on while connected.

## Connecting

| How | Android | iOS |
|---|---|---|
| **Wi-Fi (UDP)**: ELRS Backpack, SITL, other Wi-Fi telemetry bridges | Yes | Yes |
| **USB cable (OTG)**: flight controller or a USB telemetry radio | Yes | No (iOS doesn't allow USB serial) |

### ELRS Backpack (Wi-Fi)

1. Set the ELRS link mode to **MAVLink** on both the transmitter and receiver (ELRS 3.5+, Backpack 1.5+), and set
   the flight controller's serial port for the receiver to MAVLink (`SERIALn_PROTOCOL = 2`).
2. Put the Backpack in Wi-Fi mode and join its network on the phone (or put the Backpack on your phone's hotspot).
3. In FlightDeck tap **Connect → Connect over Wi-Fi** with listen port **14550**.

FlightDeck replies to whichever address is sending it telemetry, so there is nothing else to set. If a
bridge expects the ground station to talk first, fill in **Send to host:port**.

FlightDeck remembers a Wi-Fi connection and reconnects to it the next time the app opens.

### USB cable (Android)

Plug the flight controller (or a USB radio) into the phone with an OTG adapter, tap **Connect**, and pick it from
the list. Android asks for permission the first time. Flight controllers ignore the baud rate; telemetry radios
need the one they are set to (usually 57600).

## Install

### Android

Download `flightdeck-mobile-….apk` from the release and open it on the phone. Android will ask you to allow
installs from your browser or file manager the first time.

### iOS

There is no App Store build yet. To run it on an iPhone you need a Mac with Xcode:

```bash
cd mobile
flutter build ios          # then open ios/Runner.xcworkspace in Xcode, pick your team, and run
```

## Building

You need [Flutter](https://docs.flutter.dev/get-started/install) (3.50 or newer) and the Android SDK.

```bash
cd mobile
flutter pub get
flutter run                     # on a connected phone
flutter build apk --release     # build/app/outputs/flutter-apk/app-release.apk
```

### MAVLink definitions

`lib/mavlink/defs.dart` is generated from pymavlink, so the message layouts, CRCs and mode tables match the
desktop app exactly. After changing the message list in `tool/gen_mavlink.py`:

```bash
../.venv/bin/python tool/gen_mavlink.py
```

### Testing without a vehicle

`tool/sitl_check.dart` drives the app's MAVLink code against ArduPilot SITL over UDP: heartbeat, firmware
detection, telemetry, mode changes, arm/disarm, a full parameter download, mission write and read-back, Fly here,
return-to-phone, starting accelerometer calibration, reboot, and log download with analysis.

`tool/log_check.dart <log.bin>` runs the log analyzer on its own. Its report matches the desktop's
`python -m flightdeck.analyzer` line for line.

```bash
# in an ArduPilot checkout, after ./waf configure --board sitl && ./waf copter
build/sitl/bin/arducopter --model + --defaults Tools/autotest/default_params/copter.parm \
    --home 12.9716,77.5946,900,0 --serial0 udpclient:127.0.0.1:14550 -I0
# in mobile/
dart run tool/sitl_check.dart
```

To watch SITL in the app on a phone, send SITL to the phone instead: `--serial0 udpclient:<phone IP>:14550`.

## Licence and credits

MIT, like the desktop app. The app's **More → About & licences** screen lists every bundled package and data
source with its licence. See also [THIRD_PARTY.md](../THIRD_PARTY.md).

## Safety

This is hobby software and comes with no warranty. Always keep your radio in hand to take manual control, and
test with propellers removed. Arming and disarming always ask for confirmation; disarming while the vehicle
looks airborne warns that it will fall.

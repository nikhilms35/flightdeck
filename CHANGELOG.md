# Changelog

## Unreleased
- New FlightDeck Mobile app (Flutter, Android and iOS) in `mobile/`. It has every desktop page except the 3D view
  and the Claude chat: Fly, Plan, Params, Messages, Setup, Tune, Ports, Graphs and Logs. It also adds offline map
  tiles, Fly here and Set home from a map long-press, return-to-phone, `.param` save and load, and on-phone log
  download with the same analysis as the desktop. It connects over Wi-Fi UDP (ELRS Backpack) or USB OTG (Android).
  It copes with lossy links: commands, home and stream requests are retried, and the parameter download keeps
  going while it is still making progress. It has been tested against SITL but not yet on a real vehicle.
- Logs: new Analysis view. Opening a log runs an automatic health check (arming refusals, errors and failsafes,
  vibration and clipping, battery sag and failsafe settings, 5 V supply, motor saturation and balance, attitude
  tracking, EKF innovations, compass interference, GPS, RC link quality, CPU load, gyro notch). Each result has a
  Plot button that opens the matching chart at the right moment, and Copy report puts it on the clipboard as Markdown.
- Logs: new Timeline view. Altitude, battery, current, roll, pitch, motors, pilot sticks and vibration are stacked on
  one time axis under a flight-mode band, with arm/disarm, failsafes and crashes drawn through every chart. Buttons
  jump to the whole log, the armed part, or the last 10 seconds before disarm.
- Logs: corrupted parts of a log (common on SPI flash) no longer stretch the time axis or flood the terminal.
- Logs: parameters and the firmware version are read from the log.
- Maps follow each provider's terms. "Download this area" now saves Sentinel-2 cloudless 2016 imagery (CC BY 4.0),
  shown under the Esri layer when offline. Esri and OpenStreetMap tiles are only cached as you view them. The
  desktop "Dark" map is removed because CARTO now requires an API key. Map credits are fuller, the 3D view
  credits its terrain sources, and the User-Agent links to the project.
- Fixed, desktop and mobile:
  - A low battery could be shown as a full one with fewer cells (4S at 14.0 V as 3S), in green.
  - Reading a mission and writing it back lost some settings (such as the speed of a speed change) and treated
    altitudes above sea level as above home.
  - PX4 integer parameters were shown and written wrongly.
  - Connecting to another vehicle kept the last one's position, home and parameters.
  - Compasses could be labelled external when they aren't.
- Fixed, desktop:
  - Telemetry stayed frozen after the vehicle rebooted over a radio.
  - Setup could write its own defaults before parameters had loaded, or replace a value it didn't recognise. The
    failsafe form now writes only what you changed, and a failed write no longer reboots the vehicle.
  - A failed change to a small parameter could be reported as saved, and saved parameter files were rounded.
  - The reason a serial port can't be opened stays on screen. Repeated compass results are listed once.
- Added regression tests (`tests/` and `mobile/test/`).
- Credits and licences: THIRD_PARTY.md covers the mobile app and map data, the README has a Credits section, and
  the mobile app has an About & licences screen.

## 0.4.0 – 2026-11-26
- Works with ArduPlane, ArduRover, ArduSub and PX4 as well as ArduCopter. The firmware is detected from the vehicle,
  and can be overridden from the new firmware pill in the top bar.
- Mode lists, the Return/Land buttons, the mode-switch page and parameter descriptions follow the firmware.
  Setup and the main pages show only what applies.
- Motor test and motor direction support Hexa X/+, Octa X and Quad + as well as Quad X, with a frame preview.
- Battery, failsafe and geofence options come from the firmware's own parameter descriptions.
- Logs decode flight modes for the vehicle that wrote the log.
- Parameter description files are now gzipped (four vehicles in less space than one before).

## 0.3.0 – 2026-11-26
- Claude tab: ask Claude (via a local Claude Code install) about the live vehicle, parameters and logs; read-only.
- Flight modes: INAV-style range sliders with a live switch marker.
- Ports page for serial port and receiver setup.
- Red and black theme, and a Glass slider for window transparency (Linux and macOS).
- Serial ports are detected on Windows (COM) and macOS (/dev/cu.usbmodem); flight controllers are listed first.
- Install instructions for Windows and macOS.

## 0.2.0 – 2026-11-18
- First public release: Fly, Plan, 3D, Setup, Tune, Params, Graphs, Logs and Messages pages.
- MAVLink 2 over USB serial.
- Installable Python package (`flightdeck` command); assets moved into the package.
- Offline-capable map tile cache (Esri, OSM, Sentinel-2, MapTiler).

# Third-party components

FlightDeck's own code is MIT licensed (see `LICENSE`). The `flightdeck/assets/` folder bundles
these third-party files, each under its own license:

| Component | Path | License |
|---|---|---|
| Leaflet 1.9.4 | `flightdeck/assets/leaflet/` | BSD-2-Clause |
| CesiumJS | `flightdeck/assets/cesium/` | Apache-2.0 (see `flightdeck/assets/cesium/LICENSE.md`) |
| Qt WebChannel JS | `flightdeck/assets/qwebchannel.js` | LGPL-3.0 / GPL-2.0 / GPL-3.0 (see file header) |
| Inter font | `flightdeck/assets/fonts/InterVariable.ttf` | SIL OFL 1.1 (see `flightdeck/assets/fonts/Inter-LICENSE.txt`) |
| JetBrains Mono font | `flightdeck/assets/fonts/JetBrainsMono-*.ttf` | SIL OFL 1.1 (see `flightdeck/assets/fonts/JetBrainsMono-OFL.txt`) |
| ArduPilot parameter metadata (Copter, Plane, Rover, Sub) | `flightdeck/assets/*.apm.pdef.xml.gz` | GPL-3.0 (ArduPilot project, from autotest.ardupilot.org) |

Python dependencies (installed via `requirements.txt`, not bundled): PySide6 (LGPL-3.0),
pymavlink (LGPL-3.0), pyserial (BSD-3-Clause), pyqtgraph (MIT), NumPy (BSD-3-Clause).

## Map and elevation data (fetched at runtime, not bundled)

| Source | Used for | Terms | How FlightDeck uses it |
|---|---|---|---|
| Esri World Imagery | Satellite map | Esri terms of use; credit "© Esri, Maxar, Earthstar Geographics" | Cached as viewed, never bulk-downloaded |
| OpenStreetMap (tile.openstreetmap.org) | Street map | Data ODbL; [tile usage policy](https://operations.osmfoundation.org/policies/tiles/) | Cached as viewed, never bulk-downloaded; sends a User-Agent naming FlightDeck |
| Sentinel-2 cloudless 2016 by EOX | Offline satellite map | CC BY 4.0, contains modified Copernicus Sentinel data | The only imagery used for "download this area" |
| MapTiler Satellite (desktop, optional) | Sharper satellite map | MapTiler terms; your own API key | Cached as viewed, never bulk-downloaded |
| AWS Terrain Tiles (Tilezen) | 3D terrain (desktop) | [Per-source attribution](https://github.com/tilezen/joerd/blob/master/docs/attribution.md) (USGS, NOAA, Copernicus EU-DEM and others) | Cached and downloadable |

Every map shows its credit line on screen.

## FlightDeck Mobile (`mobile/`)

The mobile app is MIT licensed like the desktop app. It bundles:

| Component | Path | License |
|---|---|---|
| ArduPilot parameter metadata, converted to JSON | `mobile/assets/params/*.json.gz` | GPL-3.0 (ArduPilot project) |
| MAVLink message definitions, generated from pymavlink | `mobile/lib/mavlink/defs.dart` | MAVLink generated code: MIT (definitions LGPL-3.0) |

Flutter packages (compiled into the app): flutter_map (BSD-3-Clause), latlong2 (Apache-2.0),
usb_serial (BSD-3-Clause), shared_preferences, path_provider, material_ui (BSD-3-Clause, Flutter authors),
share_plus (BSD-3-Clause), wakelock_plus (BSD-3-Clause), geolocator (MIT), file_picker (MIT),
cupertino_icons (MIT). The app's **More → About & licences** screen lists all of them with their full licence
text, plus the data credits above.

## Acknowledgements

FlightDeck builds on the work of the [ArduPilot](https://ardupilot.org), [PX4](https://px4.io) and
[MAVLink](https://mavlink.io) projects. Mission (`.waypoints`) and parameter (`.param`) files are compatible with
Mission Planner and QGroundControl. The tuning calculator and log checks follow ArduPilot's published guidance. No
code from Mission Planner or QGroundControl is included. FlightDeck is an independent project and is not
affiliated with or endorsed by ArduPilot, PX4, Mission Planner or QGroundControl.

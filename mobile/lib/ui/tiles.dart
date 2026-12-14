/// Map tiles with an offline cache, like the desktop tile server: every tile viewed is saved on the phone,
/// and a visible area can be downloaded ahead of time for a flying field with no internet.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

class TileSource {
  final String key, name, url, attribution;
  final int maxZoom;
  final bool bulkOk; // whether the provider allows downloading an area ahead of time
  const TileSource(this.key, this.name, this.url, this.attribution, this.maxZoom, {this.bulkOk = false});
}

// Esri and OpenStreetMap tiles are only cached as you view them: OSM's tile policy forbids bulk "download this
// area" features, and Esri's terms don't clearly allow it outside ArcGIS. Area downloads use Sentinel-2 cloudless
// 2016 (CC BY 4.0), which is shown underneath the Esri layer wherever Esri tiles aren't saved.
const tileSources = [
  TileSource('sat', 'Satellite', 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
      'Imagery © Esri, Maxar, Earthstar Geographics', 19),
  TileSource('osm', 'Streets', 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', '© OpenStreetMap contributors', 19),
];
const offlineSource = TileSource(
    's2',
    'Satellite (Sentinel-2, 10 m)',
    'https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless_3857/default/g/{z}/{y}/{x}.jpg',
    'Sentinel-2 cloudless 2016 by EOX IT Services GmbH (CC BY 4.0), contains modified Copernicus Sentinel data',
    14,
    bulkOk: true);

const userAgent = 'FlightDeckMobile/0.3 (+https://github.com/nikhilms35/flightdeck)';

Directory? _cacheDir;
Future<Directory> cacheDir() async {
  if (_cacheDir != null) return _cacheDir!;
  final base = await getApplicationSupportDirectory();
  _cacheDir = Directory('${base.path}/tiles');
  await _cacheDir!.create(recursive: true);
  return _cacheDir!;
}

final HttpClient _http = HttpClient()
  ..userAgent = userAgent
  ..connectionTimeout = const Duration(seconds: 8);

String _url(TileSource s, int z, int x, int y) =>
    s.url.replaceAll('{z}', '$z').replaceAll('{x}', '$x').replaceAll('{y}', '$y');

/// Tile bytes from the cache, or downloaded (and saved). Null if offline and not cached.
Future<Uint8List?> fetchTile(TileSource s, int z, int x, int y, {bool network = true}) async {
  final dir = await cacheDir();
  final f = File('${dir.path}/${s.key}/$z/$x/$y');
  if (await f.exists()) return f.readAsBytes();
  if (!network) return null;
  try {
    final req = await _http.getUrl(Uri.parse(_url(s, z, x, y)));
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      await res.drain<void>();
      return null;
    }
    final b = await consolidateHttpClientResponseBytes(res);
    if (b.isEmpty) return null;
    await f.parent.create(recursive: true);
    await f.writeAsBytes(b, flush: false);
    return b;
  } catch (_) {
    return null;
  }
}

class CachedTileProvider extends TileProvider {
  final TileSource source;
  final bool network;
  CachedTileProvider(this.source, {this.network = true});

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      _TileImage(source, coordinates.z, coordinates.x, coordinates.y, network);
}

@immutable
class _TileImage extends ImageProvider<_TileImage> {
  final TileSource s;
  final int z, x, y;
  final bool network;
  const _TileImage(this.s, this.z, this.x, this.y, this.network);

  @override
  Future<_TileImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_TileImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final b = await fetchTile(s, z, x, y, network: network);
    if (b == null) throw StateError('tile $z/$x/$y unavailable');
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(b));
    final frame = await codec.getNextFrame();
    return ImageInfo(image: frame.image);
  }

  @override
  bool operator ==(Object other) => other is _TileImage && other.s.key == s.key && other.z == z && other.x == x && other.y == y && other.network == network;

  @override
  int get hashCode => Object.hash(s.key, z, x, y, network);
}

/// The map layers for [s]. Satellite gets the downloaded Sentinel-2 tiles underneath (from the phone only),
/// so a field saved for offline use still shows where no Esri tiles were viewed.
List<TileLayer> tileLayers(TileSource s) => [
      if (s.key == 'sat') tileLayer(offlineSource, network: false),
      tileLayer(s),
    ];

TileLayer tileLayer(TileSource s, {bool network = true}) => TileLayer(
      urlTemplate: s.url,
      userAgentPackageName: 'io.github.nikhilms35.flightdeck_mobile',
      maxNativeZoom: s.maxZoom,
      tileProvider: CachedTileProvider(s, network: network),
      // No red error tiles when offline: just leave the gap.
      errorTileCallback: (_, _, _) {},
    );

(int, int) _tileXY(double lat, double lon, int z) {
  final n = math.pow(2, z).toDouble();
  final x = ((lon + 180) / 360 * n).floor();
  final r = lat * math.pi / 180;
  final y = ((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * n).floor();
  return (x.clamp(0, n.toInt() - 1), y.clamp(0, n.toInt() - 1));
}

/// Tiles covering [b] from [minZ] to [maxZ].
List<(int, int, int)> tilesFor(LatLngBounds b, int minZ, int maxZ) {
  final out = <(int, int, int)>[];
  for (var z = minZ; z <= maxZ; z++) {
    final (x0, y0) = _tileXY(b.north, b.west, z);
    final (x1, y1) = _tileXY(b.south, b.east, z);
    for (var x = x0; x <= x1; x++) {
      for (var y = y0; y <= y1; y++) {
        out.add((z, x, y));
      }
    }
  }
  return out;
}

const maxDownloadTiles = 20000;

/// Downloads every tile of [tiles] that isn't cached yet, 6 at a time. Returns (done, failed).
Future<(int, int)> downloadTiles(TileSource s, List<(int, int, int)> tiles,
    {void Function(int done, int total, int failed)? progress, bool Function()? cancelled}) async {
  var done = 0, failed = 0, next = 0;
  Future<void> worker() async {
    while (next < tiles.length && !(cancelled?.call() ?? false)) {
      final t = tiles[next++];
      final b = await fetchTile(s, t.$1, t.$2, t.$3);
      if (b == null) failed++;
      done++;
      progress?.call(done, tiles.length, failed);
    }
  }

  await Future.wait([for (var i = 0; i < 6; i++) worker()]);
  return (done, failed);
}

/// (files, bytes) in the cache.
Future<(int, int)> cacheSize() async {
  final dir = await cacheDir();
  var n = 0, bytes = 0;
  await for (final e in dir.list(recursive: true, followLinks: false)) {
    if (e is File) {
      n++;
      bytes += await e.length();
    }
  }
  return (n, bytes);
}

Future<void> clearCache() async {
  final dir = await cacheDir();
  if (await dir.exists()) await dir.delete(recursive: true);
  _cacheDir = null;
}

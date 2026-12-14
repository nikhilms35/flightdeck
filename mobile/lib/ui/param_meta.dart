/// Parameter descriptions, units, ranges and options, from the same ArduPilot files the desktop app bundles
/// (converted by tool/gen_param_meta.py).
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ParamMeta {
  final String human, doc, units, range, increment;
  final bool reboot;
  final Map<double, String> values;
  final Map<int, String> bits;
  const ParamMeta({
    this.human = '',
    this.doc = '',
    this.units = '',
    this.range = '',
    this.increment = '',
    this.reboot = false,
    this.values = const {},
    this.bits = const {},
  });

  /// (min, max) from a range like "0 100", or null.
  (double, double)? get limits {
    final parts = range.trim().split(RegExp(r'\s+'));
    if (parts.length != 2) return null;
    final a = double.tryParse(parts[0]), b = double.tryParse(parts[1]);
    return a == null || b == null ? null : (a, b);
  }

  factory ParamMeta.fromJson(Map<String, dynamic> j) => ParamMeta(
        human: j['h'] ?? '',
        doc: j['d'] ?? '',
        units: j['u'] ?? '',
        range: j['r'] ?? '',
        increment: j['i'] ?? '',
        reboot: j['rb'] == 1,
        values: {
          for (final e in ((j['v'] ?? const {}) as Map).entries) double.parse(e.key as String): e.value as String,
        },
        bits: {for (final e in ((j['b'] ?? const {}) as Map).entries) int.parse(e.key as String): e.value as String},
      );
}

final Map<String, Map<String, ParamMeta>> _cache = {};

/// Descriptions for a firmware key (copter, plane, rover, sub). Empty for PX4 and anything unknown.
Future<Map<String, ParamMeta>> loadParamMeta(String key) async {
  if (_cache.containsKey(key)) return _cache[key]!;
  Map<String, ParamMeta> meta = {};
  try {
    final data = await rootBundle.load('assets/params/$key.json.gz');
    final raw = GZipCodec().decode(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    final j = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
    meta = {for (final e in j.entries) e.key: ParamMeta.fromJson(e.value as Map<String, dynamic>)};
  } catch (_) {
    // No file for this firmware.
  }
  _cache[key] = meta;
  return meta;
}

String fmtParam(double x) {
  if (x == x.roundToDouble() && x.abs() < 1e9) return x.toInt().toString();
  var s = x.toStringAsPrecision(7);
  if (s.contains('.') && !s.contains('e')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return s;
}

/// Descriptions for the vehicle's current firmware, shared by every page. Listen to rebuild when they load.
final ValueNotifier<Map<String, ParamMeta>> currentMeta = ValueNotifier(const {});
String? _currentKey;

/// Starts loading descriptions for [key] if they aren't the current ones yet.
void ensureMeta(String key) {
  if (key == _currentKey) return;
  _currentKey = key;
  loadParamMeta(key).then((m) {
    if (_currentKey == key) currentMeta.value = m;
  });
}

/// Reader for ArduPilot DataFlash .bin logs, giving every numeric field as an array keyed by message type
/// (instance messages such as BAT[0] / IMU[1] separately), like the desktop LogData built on pymavlink's DFReader.
/// Pure Dart so it can run in a background isolate and in tests.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'firmware.dart';

class _Fmt {
  final int type, length;
  final String name, format;
  final List<String> columns;
  final List<int> codes;
  late final int timeIdx = columns.indexOf('TimeUS');
  int instanceField = -1;
  _Fmt(this.type, this.length, this.name, this.format, this.columns) : codes = format.codeUnits;
}

class LogSeries {
  final Float64List t;
  final Map<String, Float64List> f;
  LogSeries(this.t, this.f);
}

class LogData {
  final Map<String, LogSeries> msgs = {};
  final List<(double, String)> modes = [];
  final List<(double, String)> texts = [];
  final Map<String, double> params = {};
  String fwText = '';
  Firmware firmware = copter;
  int badBytes = 0;
  int badTime = 0;

  LogSeries? rec(String msg) => msgs[msg] ?? msgs['$msg[0]'];

  /// (t, values) for MSG.field with NaNs removed, or null.
  (Float64List, Float64List)? col(String msg, String field) {
    final r = rec(msg);
    final v = r?.f[field];
    if (r == null || v == null || r.t.isEmpty) return null;
    var n = 0;
    for (final x in v) {
      if (x.isFinite) n++;
    }
    if (n == 0) return null;
    if (n == v.length) return (r.t, v);
    final t2 = Float64List(n), v2 = Float64List(n);
    var j = 0;
    for (var i = 0; i < v.length; i++) {
      if (v[i].isFinite) {
        t2[j] = r.t[i];
        v2[j++] = v[i];
      }
    }
    return (t2, v2);
  }

  double get end {
    var e = 0.0;
    for (final r in msgs.values) {
      if (r.t.isNotEmpty) e = math.max(e, r.t.last);
    }
    return e;
  }

  /// Every "MSG.field" with data, for the plot picker.
  List<String> get fieldNames => [
    for (final e in (msgs.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))
      for (final f in e.value.f.keys) '${e.key}.$f',
  ];
}

class _Raw {
  final List<int> g = [];
  final List<String> names = [];
  final List<int> idx = [];
  final List<List<double>> data = [];
}

/// Parses a whole log. [progress] gets 0..1. [defaultFw] decodes mode numbers when the log doesn't say.
LogData parseDataflash(Uint8List b, {void Function(double)? progress, Firmware? defaultFw}) {
  final d = LogData();
  final bd = ByteData.sublistView(b);
  final fmts = <int, _Fmt>{
    128: _Fmt(128, 89, 'FMT', 'BBnNZ', ['Type', 'Length', 'Name', 'Format', 'Columns']),
  };
  final raw = <String, _Raw>{};
  final tus = <double>[];
  final rawModes = <(int, int)>[];
  final rawTexts = <(int, String)>[];
  Firmware? fw;
  var g = 0;
  var o = 0;
  var lastProgress = 0;

  String str(int off, int len) {
    var end = off;
    while (end < off + len && b[end] != 0) {
      end++;
    }
    return latin1.decode(b.sublist(off, end), allowInvalid: true).trim();
  }

  // Pass 0 reads only the format messages (FMT, FMTU), so instance fields are known before any data
  // message is stored (FMTU often comes after the first records). Pass 1 reads everything.
  for (var pass = 0; pass < 2; pass++) {
    o = 0;
    var pendingBad = 0;
    while (o + 3 <= b.length) {
      if (b[o] != 0xA3 || b[o + 1] != 0x95) {
        pendingBad++;
        o++;
        continue;
      }
      final type = b[o + 2];
      final fmt = fmts[type];
      if (fmt == null || o + fmt.length > b.length) {
        pendingBad++;
        o++;
        continue;
      }
      // Count skipped bytes only when we resync on a good record, not trailing junk at the end of the file.
      if (pass == 1) d.badBytes += pendingBad;
      pendingBad = 0;
      final start = o + 3;
      o += fmt.length;
      if (pass == 0 && type != 128 && fmt.name != 'FMTU') continue;
      if (pass == 1 && o - lastProgress > 2000000) {
        lastProgress = o;
        progress?.call(o / b.length);
      }

      // decode fields
      final vals = <Object>[];
      var p = start;
      var ok = true;
      for (final c in fmt.codes) {
        switch (c) {
          case 0x62:
            vals.add(bd.getInt8(p));
            p += 1;
          case 0x42 || 0x4D:
            vals.add(bd.getUint8(p));
            p += 1;
          case 0x68:
            vals.add(bd.getInt16(p, Endian.little));
            p += 2;
          case 0x48:
            vals.add(bd.getUint16(p, Endian.little));
            p += 2;
          case 0x63:
            vals.add(bd.getInt16(p, Endian.little) / 100.0);
            p += 2;
          case 0x43:
            vals.add(bd.getUint16(p, Endian.little) / 100.0);
            p += 2;
          case 0x69:
            vals.add(bd.getInt32(p, Endian.little));
            p += 4;
          case 0x49:
            vals.add(bd.getUint32(p, Endian.little));
            p += 4;
          case 0x65:
            vals.add(bd.getInt32(p, Endian.little) / 100.0);
            p += 4;
          case 0x45:
            vals.add(bd.getUint32(p, Endian.little) / 100.0);
            p += 4;
          case 0x4C:
            vals.add(bd.getInt32(p, Endian.little) / 1e7);
            p += 4;
          case 0x66:
            vals.add(bd.getFloat32(p, Endian.little));
            p += 4;
          case 0x64:
            vals.add(bd.getFloat64(p, Endian.little));
            p += 8;
          case 0x71:
            vals.add(bd.getInt64(p, Endian.little));
            p += 8;
          case 0x51:
            vals.add(bd.getUint64(p, Endian.little));
            p += 8;
          case 0x6E:
            vals.add(str(p, 4));
            p += 4;
          case 0x4E:
            vals.add(str(p, 16));
            p += 16;
          case 0x5A:
            vals.add(str(p, 64));
            p += 64;
          case 0x61:
            vals.add('');
            p += 64;
          default:
            ok = false;
        }
        if (!ok || p > o) {
          ok = false;
          break;
        }
      }
      if (!ok) continue;

      final name = fmt.name;
      if (name == 'FMT') {
        if (pass == 1) continue;
        final t = vals[0] as int;
        final cols = (vals[4] as String).split(',');
        fmts[t] = _Fmt(t, vals[1] as int, vals[2] as String, vals[3] as String, cols);
        continue;
      }
      if (name == 'FMTU') {
        if (pass == 1) continue;
        // FmtType, UnitIds, MultIds: a '#' unit marks the instance field
        final ti = fmt.columns.indexOf('FmtType');
        final ui = fmt.columns.indexOf('UnitIds');
        if (ti >= 0 && ui >= 0) {
          final target = fmts[(vals[ti] as num).toInt()];
          final units = vals[ui] as String;
          final k = units.indexOf('#');
          if (target != null && k >= 0) target.instanceField = k;
        }
        continue;
      }
      if (name == 'UNIT' || name == 'MULT') continue;
      if (name == 'PARM') {
        final ni = fmt.columns.indexOf('Name'), vi = fmt.columns.indexOf('Value');
        if (ni >= 0 && vi >= 0) d.params[vals[ni] as String] = (vals[vi] as num).toDouble();
        continue;
      }
      final tIdx = fmt.timeIdx;
      if (tIdx < 0) continue;
      final t = (vals[tIdx] as num).toDouble();

      if (name == 'MODE') {
        var mi = fmt.columns.indexOf('ModeNum');
        if (mi < 0) mi = fmt.columns.indexOf('Mode');
        if (mi >= 0) rawModes.add((g, (vals[mi] as num).toInt()));
      }
      if (name == 'MSG' || name == 'ERR' || name == 'EV') {
        String txt;
        if (name == 'MSG') {
          final mi = fmt.columns.indexOf('Message');
          txt = mi >= 0 ? vals[mi] as String : '';
          if (fw == null) {
            for (final (n, key) in [
              ('ArduCopter', 'copter'),
              ('ArduPlane', 'plane'),
              ('ArduRover', 'rover'),
              ('Rover', 'rover'),
              ('ArduSub', 'sub'),
            ]) {
              if (txt.startsWith(n)) {
                fw = allFirmware[key];
                d.fwText = txt;
                break;
              }
            }
          }
        } else {
          txt = [
            for (var i = 0; i < fmt.columns.length && i < vals.length; i++)
              if (i != tIdx) '${fmt.columns[i]}=${vals[i]}',
          ].join(', ');
        }
        rawTexts.add((g, '$name: $txt'));
      }
      var key = name;
      if (fmt.instanceField >= 0 && fmt.instanceField < vals.length) key = '$name[${vals[fmt.instanceField]}]';
      final r = raw.putIfAbsent(key, () {
        final rr = _Raw();
        for (var i = 0; i < fmt.columns.length && i < vals.length; i++) {
          if (i != tIdx && vals[i] is num) {
            rr.names.add(fmt.columns[i]);
            rr.idx.add(i);
            rr.data.add(<double>[]);
          }
        }
        return rr;
      });
      r.g.add(g);
      for (var k = 0; k < r.idx.length; k++) {
        final i = r.idx[k];
        final x = i < vals.length ? vals[i] : null;
        r.data[k].add(x is num ? x.toDouble() : double.nan);
      }
      tus.add(t);
      g++;
    }
  }

  // Drop records whose timestamp is far from the running median around them (corrupt SPI-flash records).
  final n = tus.length;
  final good = List<bool>.filled(n, true);
  const half = 8, tol = 5e6;
  final win = <double>[];
  for (var i = 0; i < n; i++) {
    win.clear();
    for (var k = i - half; k <= i + half; k++) {
      win.add(tus[k.clamp(0, n - 1)]);
    }
    win.sort();
    good[i] = (tus[i] - win[half]).abs() < tol;
  }
  var t0 = n > 0 ? tus[0] : 0.0;
  for (var i = 0; i < n; i++) {
    if (good[i]) {
      t0 = tus[i];
      break;
    }
  }
  d.badTime = good.where((x) => !x).length;

  for (final e in raw.entries) {
    final keep = [
      for (var i = 0; i < e.value.g.length; i++)
        if (good[e.value.g[i]]) i,
    ];
    if (keep.isEmpty) continue;
    final t = Float64List(keep.length);
    for (var j = 0; j < keep.length; j++) {
      t[j] = (tus[e.value.g[keep[j]]] - t0) / 1e6;
    }
    final f = <String, Float64List>{};
    for (var k = 0; k < e.value.names.length; k++) {
      final src = e.value.data[k];
      final a = Float64List(keep.length);
      for (var j = 0; j < keep.length; j++) {
        a[j] = src[keep[j]];
      }
      f[e.value.names[k]] = a;
    }
    d.msgs[e.key] = LogSeries(t, f);
  }
  d.firmware = fw ?? defaultFw ?? copter;
  for (final (gi, txt) in rawTexts) {
    if (good[gi]) d.texts.add(((tus[gi] - t0) / 1e6, txt));
  }
  for (final (gi, num) in rawModes) {
    if (good[gi]) d.modes.add(((tus[gi] - t0) / 1e6, d.firmware.modes[num] ?? (d.firmware.isPx4 ? '$num' : '?')));
  }
  progress?.call(1);
  return d;
}

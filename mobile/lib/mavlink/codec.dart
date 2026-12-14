/// Minimal MAVLink 1/2 framing: parse incoming bytes into messages and encode outgoing MAVLink 2 frames.
/// Only the messages listed in defs.dart are decoded; everything else is skipped after its CRC can't be
/// checked (unknown CRC extra), which is fine for a ground station that only needs a subset.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'defs.dart';
import 'spec.dart';

class MavMessage {
  final String name;
  final int id;
  final int sysId;
  final int compId;
  final Map<String, dynamic> f;
  MavMessage(this.name, this.id, this.sysId, this.compId, this.f);

  dynamic operator [](String k) => f[k];

  @override
  String toString() => '$name($sysId/$compId) $f';
}

int _crcAccumulate(int b, int crc) {
  var tmp = (b ^ (crc & 0xff)) & 0xff;
  tmp = (tmp ^ (tmp << 4)) & 0xff;
  return ((crc >> 8) ^ (tmp << 8) ^ (tmp << 3) ^ (tmp >> 4)) & 0xffff;
}

int x25(Iterable<int> bytes, [int crc = 0xffff]) {
  for (final b in bytes) {
    crc = _crcAccumulate(b, crc);
  }
  return crc;
}

Map<String, dynamic> decodePayload(MsgSpec spec, Uint8List payload) {
  // MAVLink 2 trims trailing zeros, so pad back to the full length.
  final full = Uint8List(spec.length);
  full.setRange(0, payload.length.clamp(0, spec.length), payload);
  final bd = ByteData.sublistView(full);
  final out = <String, dynamic>{};
  var o = 0;
  for (final fs in spec.fields) {
    if (fs.type == FT.char && fs.arrayLen > 0) {
      final raw = full.sublist(o, o + fs.arrayLen);
      final end = raw.indexOf(0);
      out[fs.name] = latin1.decode(end < 0 ? raw : raw.sublist(0, end));
      o += fs.arrayLen;
      continue;
    }
    if (fs.arrayLen > 0) {
      final list = <num>[];
      for (var i = 0; i < fs.arrayLen; i++) {
        list.add(_read(bd, o, fs.type));
        o += ftSize(fs.type);
      }
      out[fs.name] = list;
    } else {
      out[fs.name] = _read(bd, o, fs.type);
      o += ftSize(fs.type);
    }
  }
  return out;
}

num _read(ByteData bd, int o, FT t) => switch (t) {
      FT.u8 || FT.char => bd.getUint8(o),
      FT.i8 => bd.getInt8(o),
      FT.u16 => bd.getUint16(o, Endian.little),
      FT.i16 => bd.getInt16(o, Endian.little),
      FT.u32 => bd.getUint32(o, Endian.little),
      FT.i32 => bd.getInt32(o, Endian.little),
      FT.u64 => bd.getUint64(o, Endian.little),
      FT.i64 => bd.getInt64(o, Endian.little),
      FT.f32 => bd.getFloat32(o, Endian.little),
      FT.f64 => bd.getFloat64(o, Endian.little),
    };

void _write(ByteData bd, int o, FT t, num v) {
  switch (t) {
    case FT.u8 || FT.char:
      bd.setUint8(o, v.toInt() & 0xff);
    case FT.i8:
      bd.setInt8(o, v.toInt());
    case FT.u16:
      bd.setUint16(o, v.toInt() & 0xffff, Endian.little);
    case FT.i16:
      bd.setInt16(o, v.toInt(), Endian.little);
    case FT.u32:
      bd.setUint32(o, v.toInt() & 0xffffffff, Endian.little);
    case FT.i32:
      bd.setInt32(o, v.toInt(), Endian.little);
    case FT.u64:
      bd.setUint64(o, v.toInt(), Endian.little);
    case FT.i64:
      bd.setInt64(o, v.toInt(), Endian.little);
    case FT.f32:
      bd.setFloat32(o, v.toDouble(), Endian.little);
    case FT.f64:
      bd.setFloat64(o, v.toDouble(), Endian.little);
  }
}

Uint8List encodePayload(MsgSpec spec, Map<String, dynamic> values) {
  final buf = Uint8List(spec.length);
  final bd = ByteData.sublistView(buf);
  var o = 0;
  for (final fs in spec.fields) {
    final v = values[fs.name];
    if (fs.type == FT.char && fs.arrayLen > 0) {
      final s = latin1.encode((v ?? '') as String);
      buf.setRange(o, o + s.length.clamp(0, fs.arrayLen), s);
      o += fs.arrayLen;
    } else if (fs.arrayLen > 0) {
      final list = (v ?? const <num>[]) as List;
      for (var i = 0; i < fs.arrayLen; i++) {
        _write(bd, o, fs.type, i < list.length ? list[i] as num : 0);
        o += ftSize(fs.type);
      }
    } else {
      _write(bd, o, fs.type, (v ?? 0) as num);
      o += ftSize(fs.type);
    }
  }
  return buf;
}

/// Encodes MAVLink 2 frames from one source system/component.
class MavEncoder {
  final int sysId;
  final int compId;
  int _seq = 0;
  MavEncoder({this.sysId = 255, this.compId = 190});

  Uint8List encode(String name, Map<String, dynamic> values) {
    final spec = kMsgSpecs.values.firstWhere((s) => s.name == name);
    var payload = encodePayload(spec, values);
    var len = payload.length;
    while (len > 1 && payload[len - 1] == 0) {
      len--;
    }
    payload = payload.sublist(0, len);
    final header = <int>[
      len, 0, 0, _seq, sysId, compId, //
      spec.id & 0xff, (spec.id >> 8) & 0xff, (spec.id >> 16) & 0xff,
    ];
    _seq = (_seq + 1) & 0xff;
    var crc = x25(header);
    crc = x25(payload, crc);
    crc = _crcAccumulate(spec.crcExtra, crc);
    return Uint8List.fromList([0xFD, ...header, ...payload, crc & 0xff, crc >> 8]);
  }
}

/// Incremental parser for a byte stream (serial) or datagrams (UDP). Accepts MAVLink 1 and 2.
class MavParser {
  final _buf = <int>[];
  int crcErrors = 0;
  int received = 0;

  List<MavMessage> feed(List<int> data) {
    _buf.addAll(data);
    final out = <MavMessage>[];
    while (true) {
      final start = _buf.indexWhere((b) => b == 0xFD || b == 0xFE);
      if (start < 0) {
        _buf.clear();
        break;
      }
      if (start > 0) _buf.removeRange(0, start);
      final v2 = _buf[0] == 0xFD;
      final hdr = v2 ? 10 : 6;
      if (_buf.length < hdr) break;
      final len = _buf[1];
      final signed = v2 && (_buf[2] & 0x01) != 0;
      final total = hdr + len + 2 + (signed ? 13 : 0);
      if (_buf.length < total) break;
      final frame = _buf.sublist(0, total);
      final id = v2 ? frame[7] | (frame[8] << 8) | (frame[9] << 16) : frame[5];
      final spec = kMsgSpecs[id];
      final extra = spec?.crcExtra ?? kCrcExtra[id];
      if (extra == null) {
        _buf.removeAt(0); // not a message we know at all: probably a false start byte
        continue;
      }
      var crc = x25(frame.sublist(1, hdr + len));
      crc = _crcAccumulate(extra, crc);
      final got = frame[hdr + len] | (frame[hdr + len + 1] << 8);
      if (crc != got) {
        crcErrors++;
        _buf.removeAt(0); // resync on the next start byte
        continue;
      }
      _buf.removeRange(0, total);
      if (spec == null) continue; // valid, but not one we decode
      final sys = v2 ? frame[5] : frame[3];
      final comp = v2 ? frame[6] : frame[4];
      final payload = Uint8List.fromList(frame.sublist(hdr, hdr + len));
      received++;
      out.add(MavMessage(spec.name, id, sys, comp, decodePayload(spec, payload)));
    }
    return out;
  }
}

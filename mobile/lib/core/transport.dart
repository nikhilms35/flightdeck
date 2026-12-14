/// Byte transports a Vehicle can talk over. Pure Dart (dart:io) so it also runs in tests and tools.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

abstract class Transport {
  /// Incoming bytes.
  Stream<Uint8List> get data;

  /// Short description shown in the status bar, e.g. "UDP :14550".
  String get label;

  Future<void> send(Uint8List bytes);
  Future<void> close();
}

/// Listens on a UDP port (14550 by default, what the ELRS Backpack and SITL send to) and replies to whoever
/// sent the last datagram. Optionally also sends to a fixed host:port, for setups that expect the GCS to
/// talk first.
class UdpTransport implements Transport {
  final int localPort;
  final InternetAddress? fixedHost;
  final int? fixedPort;

  RawDatagramSocket? _sock;
  InternetAddress? _peer;
  int? _peerPort;
  final _ctrl = StreamController<Uint8List>.broadcast();

  UdpTransport({this.localPort = 14550, this.fixedHost, this.fixedPort});

  static Future<UdpTransport> open({int localPort = 14550, String? host, int? port}) async {
    InternetAddress? addr;
    if (host != null && host.isNotEmpty) {
      addr = InternetAddress.tryParse(host) ?? (await InternetAddress.lookup(host)).first;
    }
    final t = UdpTransport(localPort: localPort, fixedHost: addr, fixedPort: port);
    await t._bind();
    return t;
  }

  Future<void> _bind() async {
    final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, localPort, reuseAddress: true);
    s.broadcastEnabled = true;
    _sock = s;
    s.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      Datagram? d;
      while ((d = s.receive()) != null) {
        _peer = d!.address;
        _peerPort = d.port;
        _ctrl.add(d.data);
      }
    });
  }

  @override
  Stream<Uint8List> get data => _ctrl.stream;

  @override
  String get label {
    final peer = _peer != null ? ' ← ${_peer!.address}' : '';
    return fixedHost != null ? 'UDP ${fixedHost!.address}:$fixedPort' : 'UDP :$localPort$peer';
  }

  @override
  Future<void> send(Uint8List bytes) async {
    final s = _sock;
    if (s == null) return;
    if (_peer != null) {
      s.send(bytes, _peer!, _peerPort!);
    } else if (fixedHost != null) {
      s.send(bytes, fixedHost!, fixedPort!);
    }
  }

  @override
  Future<void> close() async {
    _sock?.close();
    _sock = null;
    await _ctrl.close();
  }
}

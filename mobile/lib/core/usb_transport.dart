/// USB OTG serial (Android only): a flight controller plugged straight into the phone, or a USB telemetry radio.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:usb_serial/usb_serial.dart';

import 'transport.dart';

/// USB vendor IDs of common flight controller / telemetry chips, used to sort the device list.
const _fcVendors = {0x1209, 0x2DAE, 0x0483, 0x26AC, 0x3162, 0x35A7}; // ArduPilot, CubePilot, STM32, 3DR, Holybro, SpeedyBee
const _radioVendors = {0x0403, 0x10C4, 0x1A86}; // FTDI, CP210x, CH340

bool get usbSupported => Platform.isAndroid;

int usbRank(UsbDevice d) => _fcVendors.contains(d.vid) ? 0 : (_radioVendors.contains(d.vid) ? 1 : 2);

String usbLabel(UsbDevice d) {
  final name = d.productName ?? d.manufacturerName ?? 'USB device';
  final vp = '${(d.vid ?? 0).toRadixString(16).padLeft(4, '0')}:${(d.pid ?? 0).toRadixString(16).padLeft(4, '0')}';
  return '$name ($vp)';
}

Future<List<UsbDevice>> listUsbDevices() async {
  if (!usbSupported) return [];
  final list = await UsbSerial.listDevices();
  list.sort((a, b) => usbRank(a).compareTo(usbRank(b)));
  return list;
}

class UsbTransport implements Transport {
  final UsbPort _port;
  final String _name;
  final int baud;
  final _ctrl = StreamController<Uint8List>.broadcast();
  StreamSubscription? _sub;

  UsbTransport._(this._port, this._name, this.baud);

  /// Opens [device]. Android shows its own USB permission prompt the first time.
  static Future<UsbTransport> open(UsbDevice device, {int baud = 115200}) async {
    final port = await device.create();
    if (port == null) throw Exception('Could not open ${usbLabel(device)}');
    if (!await port.open()) throw Exception('USB permission denied or the device is busy');
    await port.setDTR(true);
    await port.setRTS(true);
    await port.setPortParameters(baud, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
    final t = UsbTransport._(port, device.productName ?? 'USB', baud);
    t._sub = port.inputStream?.listen(t._ctrl.add, onError: t._ctrl.addError, onDone: () {
      t._ctrl.addError(Exception('USB device unplugged'));
    });
    return t;
  }

  @override
  Stream<Uint8List> get data => _ctrl.stream;

  @override
  String get label => 'USB $_name @ $baud';

  @override
  Future<void> send(Uint8List bytes) => _port.write(bytes);

  @override
  Future<void> close() async {
    await _sub?.cancel();
    await _port.close();
    await _ctrl.close();
  }
}

/// The phone's own GPS position, for the map and for "Return to me".
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

class PhoneLocation extends ChangeNotifier {
  Position? pos;
  String status = 'Starting…';
  StreamSubscription<Position>? _sub;
  Timer? _stale;

  /// Good enough to send a drone to: a recent fix within 15 m.
  bool get usable =>
      pos != null && pos!.accuracy <= 15 && DateTime.now().difference(pos!.timestamp).inSeconds < 10;

  Future<void> start() async {
    if (_sub != null) return;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        status = 'Location is turned off on the phone';
        notifyListeners();
        // Try again later in case the user turns it on.
        Future.delayed(const Duration(seconds: 10), start);
        return;
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
        status = 'Location permission not given';
        notifyListeners();
        return;
      }
      status = 'Waiting for phone GPS…';
      notifyListeners();
      _sub = Geolocator.getPositionStream(
        locationSettings: defaultTargetPlatform == TargetPlatform.android
            ? AndroidSettings(accuracy: LocationAccuracy.best, intervalDuration: const Duration(seconds: 1))
            : const LocationSettings(accuracy: LocationAccuracy.best),
      ).listen((x) {
        pos = x;
        status = 'Phone GPS ±${x.accuracy.toStringAsFixed(0)} m';
        notifyListeners();
      }, onError: (e) {
        status = 'Phone GPS error: $e';
        notifyListeners();
      });
      // Re-check freshness every few seconds so "usable" goes false if updates stop.
      _stale = Timer.periodic(const Duration(seconds: 3), (_) => notifyListeners());
    } catch (e) {
      status = 'Phone GPS unavailable: $e';
      notifyListeners();
    }
  }

  /// Asks again after the user denied the permission once.
  Future<void> retry() async {
    await _sub?.cancel();
    _sub = null;
    _stale?.cancel();
    await start();
  }
}

final phoneLocation = PhoneLocation();

import 'dart:async';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

class PositionSample {
  const PositionSample({
    required this.lat,
    required this.lon,
    required this.elev,
    required this.accuracyM,
    required this.speedMps,
    required this.timestampMs,
  });

  final double lat;
  final double lon;
  final int elev;
  final double accuracyM;
  final double speedMps;
  final int timestampMs;
}

class TelemetryPermissionStatus {
  const TelemetryPermissionStatus({
    required this.locationServiceEnabled,
    required this.locationWhenInUseGranted,
    required this.locationAlwaysGranted,
    required this.notificationGranted,
    required this.batteryOptimizationIgnored,
  });

  final bool locationServiceEnabled;
  final bool locationWhenInUseGranted;
  final bool locationAlwaysGranted;
  final bool notificationGranted;
  final bool batteryOptimizationIgnored;

  bool get readyForTrail => locationServiceEnabled && locationWhenInUseGranted;
}

abstract class TelemetryProvider {
  Stream<PositionSample> get positionStream;
  Stream<double?> get headingStream;

  Future<TelemetryPermissionStatus> checkPermissions();
  Future<TelemetryPermissionStatus> requestPermissions({bool requestBatteryExemption = true});
  Future<int> getBatteryLevel();
  Future<PositionSample?> getCurrentPosition();
  Future<void> start({bool sosMode = false});
  Future<void> stop();
}

/// Real device GPS + Magnetometer Compass + Battery reader for Android/iOS.
class HardwareTelemetryProvider implements TelemetryProvider {
  HardwareTelemetryProvider({Battery? battery}) : _battery = battery ?? Battery();

  final Battery _battery;
  final _posCtrl = StreamController<PositionSample>.broadcast();
  final _headCtrl = StreamController<double?>.broadcast();

  StreamSubscription<Position>? _geoSub;
  StreamSubscription<CompassEvent>? _compassSub;

  @override
  Stream<PositionSample> get positionStream => _posCtrl.stream;

  @override
  Stream<double?> get headingStream => _headCtrl.stream;

  @override
  Future<TelemetryPermissionStatus> checkPermissions() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    final whenInUse = await Permission.locationWhenInUse.isGranted;
    final always = await Permission.locationAlways.isGranted;
    final notif = await Permission.notification.isGranted;
    final batteryExemption = defaultTargetPlatform == TargetPlatform.android
        ? await Permission.ignoreBatteryOptimizations.isGranted
        : true;

    return TelemetryPermissionStatus(
      locationServiceEnabled: serviceEnabled,
      locationWhenInUseGranted: whenInUse,
      locationAlwaysGranted: always,
      notificationGranted: notif,
      batteryOptimizationIgnored: batteryExemption,
    );
  }

  @override
  Future<TelemetryPermissionStatus> requestPermissions({bool requestBatteryExemption = true}) async {
    await Permission.notification.request();
    final whenInUseStatus = await Permission.locationWhenInUse.request();
    if (whenInUseStatus.isGranted) {
      await Permission.locationAlways.request();
    }
    if (requestBatteryExemption && defaultTargetPlatform == TargetPlatform.android) {
      await Permission.ignoreBatteryOptimizations.request();
    }
    return checkPermissions();
  }

  @override
  Future<int> getBatteryLevel() async {
    try {
      return await _battery.batteryLevel;
    } catch (_) {
      return 100;
    }
  }

  @override
  Future<PositionSample?> getCurrentPosition() async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );
      return _mapPosition(pos);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> start({bool sosMode = false}) async {
    await stop();

    final settings = defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(
            accuracy: sosMode ? LocationAccuracy.bestForNavigation : LocationAccuracy.high,
            distanceFilter: sosMode ? 3 : 10,
            intervalDuration: Duration(seconds: sosMode ? 5 : 20),
          )
        : LocationSettings(
            accuracy: sosMode ? LocationAccuracy.bestForNavigation : LocationAccuracy.high,
            distanceFilter: sosMode ? 3 : 10,
          );

    _geoSub = Geolocator.getPositionStream(locationSettings: settings).listen(
      (pos) {
        if (!_posCtrl.isClosed) _posCtrl.add(_mapPosition(pos));
      },
      onError: (_) {},
    );

    final compassEvents = FlutterCompass.events;
    if (compassEvents != null) {
      _compassSub = compassEvents.listen(
        (ev) {
          if (!_headCtrl.isClosed) _headCtrl.add(ev.heading);
        },
        onError: (_) {},
      );
    }
  }

  @override
  Future<void> stop() async {
    await _geoSub?.cancel();
    await _compassSub?.cancel();
    _geoSub = null;
    _compassSub = null;
  }

  PositionSample _mapPosition(Position pos) {
    return PositionSample(
      lat: pos.latitude,
      lon: pos.longitude,
      elev: pos.altitude.round(),
      accuracyM: pos.accuracy,
      speedMps: pos.speed,
      timestampMs: pos.timestamp.millisecondsSinceEpoch,
    );
  }

  Future<void> dispose() async {
    await stop();
    await _posCtrl.close();
    await _headCtrl.close();
  }
}

/// Deterministic mock telemetry provider for widget & unit tests without real sensors.
class MockTelemetryProvider implements TelemetryProvider {
  final _posCtrl = StreamController<PositionSample>.broadcast();
  final _headCtrl = StreamController<double?>.broadcast();

  int batteryLevelValue = 85;
  TelemetryPermissionStatus permissions = const TelemetryPermissionStatus(
    locationServiceEnabled: true,
    locationWhenInUseGranted: true,
    locationAlwaysGranted: true,
    notificationGranted: true,
    batteryOptimizationIgnored: true,
  );
  PositionSample? latestSample;

  @override
  Stream<PositionSample> get positionStream => _posCtrl.stream;

  @override
  Stream<double?> get headingStream => _headCtrl.stream;

  @override
  Future<TelemetryPermissionStatus> checkPermissions() async => permissions;

  @override
  Future<TelemetryPermissionStatus> requestPermissions({bool requestBatteryExemption = true}) async =>
      permissions;

  @override
  Future<int> getBatteryLevel() async => batteryLevelValue;

  @override
  Future<PositionSample?> getCurrentPosition() async => latestSample;

  @override
  Future<void> start({bool sosMode = false}) async {}

  @override
  Future<void> stop() async {}

  void emitPosition(PositionSample sample) {
    latestSample = sample;
    _posCtrl.add(sample);
  }

  void emitHeading(double? headingDeg) {
    _headCtrl.add(headingDeg);
  }

  Future<void> dispose() async {
    await _posCtrl.close();
    await _headCtrl.close();
  }
}

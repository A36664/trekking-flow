import 'dart:async';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:geolocator/geolocator.dart';
import 'adaptive_polling.dart';

@pragma('vm:entry-point')
void trekStartCallback() {
  FlutterForegroundTask.setTaskHandler(TrekTaskHandler());
}

/// Runs inside Android Foreground Service isolate so GPS + Adaptive Polling keep working
/// reliably when the phone screen is turned off inside a pocket on the trail.
class TrekTaskHandler extends TaskHandler {
  final AdaptivePollingEngine _polling = AdaptivePollingEngine();
  final Battery _battery = Battery();
  bool _isSos = false;
  String _tripCode = 'TN-1412';

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    final savedCode = await FlutterForegroundTask.getData<String>(key: 'tripCode');
    if (savedCode != null && savedCode.isNotEmpty) {
      _tripCode = savedCode;
    }
    _polling.reset();
  }

  @override
  Future<void> onRepeatEvent(DateTime timestamp) async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: _isSos ? LocationAccuracy.bestForNavigation : LocationAccuracy.high,
          timeLimit: const Duration(seconds: 7),
        ),
      );
      int bat = 100;
      try {
        bat = await _battery.batteryLevel;
      } catch (_) {}

      final nowSec = timestamp.millisecondsSinceEpoch ~/ 1000;
      final decision = _polling.evaluate(
        lat: pos.latitude,
        lon: pos.longitude,
        batteryPct: bat,
        isSosActive: _isSos,
        nowEpochSec: nowSec,
      );

      await FlutterForegroundTask.updateService(
        notificationTitle: _isSos
            ? 'SOS ĐANG BẬT · Đoàn $_tripCode'
            : 'Trekking Flow · Đoàn $_tripCode',
        notificationText:
            'GPS ±${pos.accuracy.round()}m · Cao ${pos.altitude.round()}m · Pin $bat%',
      );

      if (decision.shouldSend) {
        FlutterForegroundTask.sendDataToMain({
          'lat': pos.latitude,
          'lon': pos.longitude,
          'elev': pos.altitude.round(),
          'accuracyM': pos.accuracy,
          'batteryPct': bat,
          'reason': decision.reason,
          'timestampMs': timestamp.millisecondsSinceEpoch,
        });
      }
    } catch (_) {
      // Skip cycle cleanly if satellite lock is temporarily lost under dense canopy.
    }
  }

  @override
  void onReceiveData(Object data) {
    if (data is Map && data['sos'] is bool) {
      _isSos = data['sos'] as bool;
    }
    if (data is Map && data['tripCode'] is String) {
      _tripCode = data['tripCode'] as String;
    }
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

abstract class ForegroundServiceBridge {
  Future<bool> isRunning();
  Future<void> start(String tripCode);
  Future<void> setSosMode(bool active);
  Future<void> stop();
}

class NoopForegroundServiceBridge implements ForegroundServiceBridge {
  bool running = false;
  bool sosMode = false;

  @override
  Future<bool> isRunning() async => running;

  @override
  Future<void> start(String tripCode) async {
    running = true;
  }

  @override
  Future<void> setSosMode(bool active) async {
    sosMode = active;
  }

  @override
  Future<void> stop() async {
    running = false;
    sosMode = false;
  }
}

class TrekForegroundController implements ForegroundServiceBridge {
  bool _initialized = false;

  void init() {
    if (_initialized || defaultTargetPlatform != TargetPlatform.android) return;
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'trekking_flow_bg',
        channelName: 'Trekking Flow GPS & Mesh',
        channelDescription: 'Giữ GPS và truyền vị trí đoàn ổn định khi tắt màn hình trong rừng.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(15000),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: false,
        // Keep the service (and therefore the process + cached FlutterEngine running BLE)
        // alive when the user swipes the app away from Recents.
        stopWithTask: false,
      ),
    );
    _initialized = true;
  }

  @override
  Future<bool> isRunning() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    return FlutterForegroundTask.isRunningService;
  }

  @override
  Future<void> start(String tripCode) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    init();
    await FlutterForegroundTask.saveData(key: 'tripCode', value: tripCode);

    if (await FlutterForegroundTask.isRunningService) {
      FlutterForegroundTask.sendDataToTask({'tripCode': tripCode});
      return;
    }

    await FlutterForegroundTask.startService(
      serviceId: 4041,
      serviceTypes: const [ForegroundServiceTypes.location],
      notificationTitle: 'Trekking Flow · Đoàn $tripCode',
      notificationText: 'Đang giữ GPS chạy nền ổn định...',
      callback: trekStartCallback,
    );
  }

  @override
  Future<void> setSosMode(bool active) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (await FlutterForegroundTask.isRunningService) {
      FlutterForegroundTask.sendDataToTask({'sos': active});
    }
  }

  @override
  Future<void> stop() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }
}

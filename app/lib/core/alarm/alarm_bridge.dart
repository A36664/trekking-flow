import 'package:flutter/services.dart';

enum AlarmLevel {
  /// Insistent alarm sound + long vibration, ongoing until cleared (SOS / cần hỗ trợ).
  sos,

  /// Single heads-up notification + short vibration (tụt đoàn, lạc track, Bluetooth tắt...).
  warn,
}

/// Raises loud, lock-screen-visible alarms so a phone in a pocket still alerts its owner.
abstract class AlarmBridge {
  /// Returns false when the OS blocks notifications (vibration backup still fires on Android).
  Future<bool> raise({
    required int id,
    required String title,
    required String body,
    required AlarmLevel level,
  });

  Future<void> cancel(int id);
  Future<void> cancelAll();
  Future<bool> notificationsEnabled();
}

/// Talks to `MeshNativeBridge.kt` over `vn.trekkingflow/alarm`. Never throws: an alarm failure
/// must not break the mesh pipeline.
class MethodChannelAlarmBridge implements AlarmBridge {
  static const _channel = MethodChannel('vn.trekkingflow/alarm');

  @override
  Future<bool> raise({
    required int id,
    required String title,
    required String body,
    required AlarmLevel level,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('raise', {
        'id': id,
        'title': title,
        'body': body,
        'level': level.name,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> cancel(int id) async {
    try {
      await _channel.invokeMethod<void>('cancel', {'id': id});
    } catch (_) {}
  }

  @override
  Future<void> cancelAll() async {
    try {
      await _channel.invokeMethod<void>('cancelAll');
    } catch (_) {}
  }

  @override
  Future<bool> notificationsEnabled() async {
    try {
      return (await _channel.invokeMethod<bool>('notificationsEnabled')) ?? false;
    } catch (_) {
      return false;
    }
  }
}

class RaisedAlarm {
  const RaisedAlarm(this.id, this.title, this.body, this.level);

  final int id;
  final String title;
  final String body;
  final AlarmLevel level;
}

/// In-memory alarm bridge for tests and non-Android hosts.
class RecordingAlarmBridge implements AlarmBridge {
  final List<RaisedAlarm> raised = [];
  final Set<int> active = {};

  @override
  Future<bool> raise({
    required int id,
    required String title,
    required String body,
    required AlarmLevel level,
  }) async {
    raised.add(RaisedAlarm(id, title, body, level));
    active.add(id);
    return true;
  }

  @override
  Future<void> cancel(int id) async {
    active.remove(id);
  }

  @override
  Future<void> cancelAll() async {
    active.clear();
  }

  @override
  Future<bool> notificationsEnabled() async => true;
}

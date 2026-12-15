import '../geo/geo_engine.dart';

class AdaptivePollingConfig {
  const AdaptivePollingConfig({
    this.normalMaxIntervalSec = 45,
    this.idleIntervalSec = 120,
    this.sosIntervalSec = 8,
    this.minMoveMeters = 15.0,
    this.minMoveCooldownSec = 15,
    this.idleAfterSec = 180,
    this.lowBatteryPct = 20,
  });

  final int normalMaxIntervalSec;
  final int idleIntervalSec;
  final int sosIntervalSec;
  final double minMoveMeters;
  final int minMoveCooldownSec;
  final int idleAfterSec;
  final int lowBatteryPct;
}

class BroadcastDecision {
  const BroadcastDecision({
    required this.shouldSend,
    required this.reason,
    required this.recommendedIntervalSec,
  });

  final bool shouldSend;
  final String reason;
  final int recommendedIntervalSec;
}

/// Decides when to transmit a 20-byte position packet to balance trail accuracy
/// against 8-10 hour mountain battery life.
class AdaptivePollingEngine {
  AdaptivePollingEngine({this.config = const AdaptivePollingConfig()});

  final AdaptivePollingConfig config;

  double? _lastSentLat;
  double? _lastSentLon;
  int? _lastSentEpochSec;
  int? _lastMovedEpochSec;

  void reset() {
    _lastSentLat = null;
    _lastSentLon = null;
    _lastSentEpochSec = null;
    _lastMovedEpochSec = null;
  }

  BroadcastDecision evaluate({
    required double lat,
    required double lon,
    required int batteryPct,
    required bool isSosActive,
    required int nowEpochSec,
  }) {
    if (_lastSentLat == null || _lastSentLon == null || _lastSentEpochSec == null) {
      _recordSent(lat, lon, nowEpochSec, moved: true);
      return BroadcastDecision(
        shouldSend: true,
        reason: 'initial_fix',
        recommendedIntervalSec: isSosActive ? config.sosIntervalSec : config.normalMaxIntervalSec,
      );
    }

    final elapsed = nowEpochSec - _lastSentEpochSec!;
    final movedMeters = GeoEngine.haversineMeters(_lastSentLat!, _lastSentLon!, lat, lon);

    if (movedMeters >= config.minMoveMeters) {
      _lastMovedEpochSec = nowEpochSec;
    }

    if (isSosActive) {
      if (elapsed >= config.sosIntervalSec) {
        _recordSent(lat, lon, nowEpochSec, moved: movedMeters >= 5);
        return BroadcastDecision(
          shouldSend: true,
          reason: 'sos_high_rate',
          recommendedIntervalSec: config.sosIntervalSec,
        );
      }
      return BroadcastDecision(
        shouldSend: false,
        reason: 'sos_cooldown',
        recommendedIntervalSec: config.sosIntervalSec,
      );
    }

    final lowPowerMultiplier = batteryPct <= config.lowBatteryPct ? 1.5 : 1.0;
    final idleDuration = nowEpochSec - (_lastMovedEpochSec ?? _lastSentEpochSec!);
    final isStationary = idleDuration >= config.idleAfterSec;

    final maxInterval = ((isStationary ? config.idleIntervalSec : config.normalMaxIntervalSec) *
            lowPowerMultiplier)
        .round();

    if (movedMeters >= config.minMoveMeters && elapsed >= config.minMoveCooldownSec) {
      _recordSent(lat, lon, nowEpochSec, moved: true);
      return BroadcastDecision(
        shouldSend: true,
        reason: 'distance_delta_${movedMeters.round()}m',
        recommendedIntervalSec: maxInterval,
      );
    }

    if (elapsed >= maxInterval) {
      _recordSent(lat, lon, nowEpochSec, moved: false);
      return BroadcastDecision(
        shouldSend: true,
        reason: isStationary ? 'idle_heartbeat' : 'normal_heartbeat',
        recommendedIntervalSec: maxInterval,
      );
    }

    return BroadcastDecision(
      shouldSend: false,
      reason: 'throttled',
      recommendedIntervalSec: maxInterval,
    );
  }

  void _recordSent(double lat, double lon, int nowEpochSec, {required bool moved}) {
    _lastSentLat = lat;
    _lastSentLon = lon;
    _lastSentEpochSec = nowEpochSec;
    if (moved || _lastMovedEpochSec == null) {
      _lastMovedEpochSec = nowEpochSec;
    }
  }
}

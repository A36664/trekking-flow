import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:trekking_flow/core/app_controller.dart';
import 'package:trekking_flow/core/background/adaptive_polling.dart';
import 'package:trekking_flow/core/background/device_telemetry_service.dart';
import 'package:trekking_flow/core/background/trek_foreground_service.dart';
import 'package:trekking_flow/core/geo/gpx_parser.dart';
import 'package:trekking_flow/core/identity/device_identity.dart';

void main() {
  test('AdaptivePollingEngine balances movement accuracy, idle throttling, low battery, and SOS', () {
    final engine = AdaptivePollingEngine();

    // 1. First fix always sends
    final d1 = engine.evaluate(
      lat: 11.57000,
      lon: 108.53000,
      batteryPct: 85,
      isSosActive: false,
      nowEpochSec: 1000,
    );
    expect(d1.shouldSend, true);
    expect(d1.reason, 'initial_fix');

    // 2. Stationary after 10s -> throttled
    final d2 = engine.evaluate(
      lat: 11.57001,
      lon: 108.53000,
      batteryPct: 85,
      isSosActive: false,
      nowEpochSec: 1010,
    );
    expect(d2.shouldSend, false);

    // 3. Moved > 20m after 20s (> 15s cooldown) -> distance_delta triggers immediate send
    final d3 = engine.evaluate(
      lat: 11.57025,
      lon: 108.53000,
      batteryPct: 85,
      isSosActive: false,
      nowEpochSec: 1020,
    );
    expect(d3.shouldSend, true);
    expect(d3.reason, startsWith('distance_delta_'));

    // 4. Normal heartbeat after 45s without movement
    final d4 = engine.evaluate(
      lat: 11.57025,
      lon: 108.53000,
      batteryPct: 85,
      isSosActive: false,
      nowEpochSec: 1065,
    );
    expect(d4.shouldSend, true);
    expect(d4.reason, 'normal_heartbeat');

    // 5. Stationary >= 180s + low battery (15%) stretches heartbeat to 180s
    final d5TooEarly = engine.evaluate(
      lat: 11.57025,
      lon: 108.53000,
      batteryPct: 15,
      isSosActive: false,
      nowEpochSec: 1210, // 145s after last send (1065), stationary 190s
    );
    expect(d5TooEarly.shouldSend, false);
    expect(d5TooEarly.recommendedIntervalSec, 180);

    final d5Idle = engine.evaluate(
      lat: 11.57025,
      lon: 108.53000,
      batteryPct: 15,
      isSosActive: false,
      nowEpochSec: 1245, // 180s after last send
    );
    expect(d5Idle.shouldSend, true);
    expect(d5Idle.reason, 'idle_heartbeat');

    // 6. SOS overrides low-battery throttling and triggers every 8s
    final d6Sos = engine.evaluate(
      lat: 11.57025,
      lon: 108.53000,
      batteryPct: 15,
      isSosActive: true,
      nowEpochSec: 1254,
    );
    expect(d6Sos.shouldSend, true);
    expect(d6Sos.reason, 'sos_high_rate');
    expect(d6Sos.recommendedIntervalSec, 8);
  });

  test('TrekAppController consumes MockTelemetryProvider GPS, battery, and compass into formation', () async {
    final gpxXml = File('assets/tracks/ta-nang-sample.gpx').readAsStringSync();
    final track = GpxParser.parse(gpxXml);
    final mockTelemetry = MockTelemetryProvider()..batteryLevelValue = 67;
    final mockForeground = NoopForegroundServiceBridge();

    final ctrl = TrekAppController(
      identityStore: InMemoryIdentityStore(),
      telemetryProvider: mockTelemetry,
      foregroundController: mockForeground,
    );
    await ctrl.initialize(initialTrack: track);

    await ctrl.toggleRealTelemetry(true);
    expect(ctrl.useRealTelemetry, true);
    expect(mockForeground.running, true);

    mockTelemetry.emitPosition(const PositionSample(
      lat: 11.57350,
      lon: 108.53050,
      elev: 1318,
      accuracyM: 5.5,
      speedMps: 1.1,
      timestampMs: 1700000000000,
    ));
    mockTelemetry.emitHeading(215.0);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(ctrl.lastRealGps?.elev, 1318);
    expect(ctrl.realBatteryPct, 67);
    expect(ctrl.deviceHeadingDeg, 215.0);
    expect(ctrl.lastBroadcastReason, 'initial_fix');
    expect((ctrl.selfMember!.lat - 11.57350).abs(), lessThan(1e-5));

    await ctrl.toggleRealTelemetry(false);
    expect(ctrl.useRealTelemetry, false);

    ctrl.dispose();
    await mockTelemetry.dispose();
  });
}

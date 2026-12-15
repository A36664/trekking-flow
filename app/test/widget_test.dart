import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:trekking_flow/core/alarm/alarm_bridge.dart';
import 'package:trekking_flow/core/app_controller.dart';
import 'package:trekking_flow/core/background/device_telemetry_service.dart';
import 'package:trekking_flow/core/background/trek_foreground_service.dart';
import 'package:trekking_flow/core/geo/gpx_parser.dart';
import 'package:trekking_flow/core/identity/device_identity.dart';
import 'package:trekking_flow/main.dart';

void main() {
  final gpxXml = File('assets/tracks/ta-nang-sample.gpx').readAsStringSync();
  final sampleTrack = GpxParser.parse(gpxXml);

  testWidgets('Full T1->T4 UI workflow works offline with 16 members, QR, SOS hold & Rescue', (tester) async {
    final mockTelemetry = MockTelemetryProvider()..batteryLevelValue = 78;
    final mockForeground = NoopForegroundServiceBridge();
    final controller = TrekAppController(
      identityStore: InMemoryIdentityStore(),
      telemetryProvider: mockTelemetry,
      foregroundController: mockForeground,
      alarmBridge: RecordingAlarmBridge(),
    );
    await controller.initialize(initialTrack: sampleTrack);

    await tester.pumpWidget(TrekkingFlowApp(controller: controller));
    await tester.pumpAndSettle();

    // T1: Device ID badge, real telemetry switch & Sunlight toggle
    expect(find.textContaining('ID máy: #M-'), findsOneWidget);
    expect(find.text('Chuẩn bị vào rừng'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('realTelemetrySwitch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('realTelemetrySwitch')));
    await tester.pumpAndSettle();
    expect(controller.useRealTelemetry, true);
    await tester.tap(find.byKey(const Key('realTelemetrySwitch')));
    await tester.pumpAndSettle();
    expect(controller.useRealTelemetry, false);

    await tester.tap(find.byIcon(Icons.wb_sunny_outlined));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.dark_mode), findsOneWidget);

    // T1: Pre-trip diagnostics modal
    final diagBtn = find.byKey(const Key('diagnosticsButton'));
    await tester.ensureVisible(diagBtn);
    await tester.pumpAndSettle();
    await tester.tap(diagBtn);
    await tester.pumpAndSettle();
    expect(find.text('Chẩn đoán trước chuyến đi'), findsOneWidget);
    await tester.tap(find.text('Đã hiểu'));
    await tester.pumpAndSettle();

    // T1: Create QR trip dialog as Leader
    final createTripFinder = find.textContaining('Tạo đoàn');
    await tester.scrollUntilVisible(
      createTripFinder,
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(createTripFinder);
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    await tester.tap(find.text('Mở bản đồ'));
    await tester.pumpAndSettle();

    // T2: Map screen, 16-member chain, DS(16), and gap simulation
    expect(find.textContaining('16/16 kết nối'), findsOneWidget);
    await tester.tap(find.text('DS (16)'));
    await tester.pumpAndSettle();
    expect(find.text('Đội hình 16 thành viên (Đầu → Cuối)'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Giả lập tụt #12'));
    await tester.pumpAndSettle();
    expect(find.textContaining('hở đội hình'), findsOneWidget);

    // T3: Alert & 2s SOS hold
    await tester.tap(find.text('Cảnh báo'));
    await tester.pumpAndSettle();
    expect(find.text('Phát cảnh báo'), findsOneWidget);

    await tester.tap(find.text('Cần hỗ trợ / Đuối sức'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Đã phát gói 24B'), findsOneWidget);
    expect(find.textContaining('Người gần nhất'), findsWidgets);

    // Test 2-second hold for SOS (pump past arena delay so AnimationController starts, then 2.1s)
    final sosFinder = find.byKey(const Key('sosHoldButton'));
    final gesture = await tester.startGesture(tester.getCenter(sosFinder));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('ĐÃ PHÁT SOS KHẨN CẤP'), findsOneWidget);

    // T4: Rescue screen & offline compass
    final openT4Finder = find.text('Mở màn hình T4');
    await tester.ensureVisible(openT4Finder);
    await tester.pumpAndSettle();
    await tester.tap(openT4Finder);
    await tester.pumpAndSettle();
    expect(find.textContaining('CẦN HỖ TRỢ'), findsOneWidget);
    expect(find.text('LA BÀN OFFLINE (KHÔNG CẦN MẠNG)'), findsOneWidget);

    await tester.ensureVisible(find.textContaining('Tôi đang tới hỗ trợ'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Tôi đang tới hỗ trợ'));
    await tester.pumpAndSettle();
    expect(find.textContaining('đang tới hỗ trợ'), findsOneWidget);

    await tester.ensureVisible(find.text('Đã gặp nhau'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Đã gặp nhau'));
    await tester.pumpAndSettle();
    expect(find.text('Đoàn đang an toàn'), findsOneWidget);

    controller.dispose();
    await mockTelemetry.dispose();
  });
}

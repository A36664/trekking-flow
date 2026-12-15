import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trekking_flow/core/alarm/alarm_bridge.dart';
import 'package:trekking_flow/core/app_controller.dart';
import 'package:trekking_flow/core/background/device_telemetry_service.dart';
import 'package:trekking_flow/core/background/trek_foreground_service.dart';
import 'package:trekking_flow/core/geo/geo_models.dart';
import 'package:trekking_flow/core/geo/gpx_parser.dart';
import 'package:trekking_flow/core/identity/device_identity.dart';
import 'package:trekking_flow/core/storage/offline_pack_manager.dart';
import 'package:trekking_flow/core/storage/trek_database.dart';
import 'package:trekking_flow/core/transport/ble_transport.dart';
import 'package:trekking_flow/core/transport/mesh_transport.dart';
import 'package:trekking_flow/core/transport/packet_codec.dart';

import 'mesh_transport_test.dart' show VirtualBleMeshNetwork, VirtualBleRadioAdapter;

/// Field-readiness (P0) scenarios: shared PSK after "Tạo đoàn", SOS retry until ACK,
/// loud alarm on the receiving phone, Bluetooth on/off, duplicate member number,
/// resume after restart and JSON log export.
void main() {
  final gpxXml = File('assets/tracks/ta-nang-sample.gpx').readAsStringSync();
  final sampleTrack = GpxParser.parse(gpxXml);

  setUpAll(() {
    sqfliteFfiInit();
  });

  BleTransport fastBle(VirtualBleRadioAdapter radio) => BleTransport(
        radioAdapter: radio,
        advertiseWindow: const Duration(milliseconds: 2),
        relayJitter: false,
        scanRetryDelay: const Duration(milliseconds: 10),
      );

  TrekAppController buildController({
    required BleTransport ble,
    required RecordingAlarmBridge alarm,
    TrekDatabase? database,
    OfflinePackManager? packManager,
    MockTelemetryProvider? telemetry,
  }) {
    return TrekAppController(
      identityStore: InMemoryIdentityStore(),
      database: database,
      bleTransport: ble,
      telemetryProvider: telemetry ?? MockTelemetryProvider(),
      foregroundController: NoopForegroundServiceBridge(),
      packManager: packManager,
      alarmBridge: alarm,
      bluetoothPermissionRequester: () async => true,
      alertRetryInterval: const Duration(milliseconds: 40),
      alertRetrySlowInterval: const Duration(milliseconds: 40),
      formationAlarmCooldown: Duration.zero,
    );
  }

  test('Leader QR PSK = Leader mesh PSK; SOS retries until Leader ACK; Leader phone alarms', () async {
    final net = VirtualBleMeshNetwork();
    final leaderRadio = net.addNode('leader');
    final memberRadio = net.addNode('member');
    net.connectBidirectional('leader', 'member');

    final leaderAlarm = RecordingAlarmBridge();
    final memberAlarm = RecordingAlarmBridge();
    final leader = buildController(ble: fastBle(leaderRadio), alarm: leaderAlarm);
    final member = buildController(ble: fastBle(memberRadio), alarm: memberAlarm);

    try {
      await leader.initialize(initialTrack: sampleTrack);
      await member.initialize(initialTrack: sampleTrack);

      final pack = await leader.createTripAsLeader(tripCode: 'FT-01', tripName: 'Field test');
      // Bug fixed: the Leader session must use the PSK printed in the QR.
      expect(leader.session.tripCode, 'FT-01');
      expect(leader.session.meshPskHex, pack.meshPskHex);
      expect(leader.selfMemberId, 1);
      expect(leader.session.selfMemberId, 1);

      await leader.setTransportMode(TransportMode.bleMesh);
      await member.setTransportMode(TransportMode.bleMesh);
      await member.joinTripFromQr(pack.qrString);
      await member.setSelfMemberId(5);
      expect(member.session.selfMemberId, 5);
      expect(member.session.meshPskHex, pack.meshPskHex);

      // Leader is out of range for the first transmission(s).
      leaderRadio.deaf = true;
      member.triggerAlert(AlertCode.sos);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(member.isRetryingAlert, isTrue);
      expect(leader.activeAlert, isNull);
      final sendsWhileDeaf = member.alertRetrySends;
      expect(sendsWhileDeaf, greaterThan(1));

      // Leader comes back in range: a retry gets through, Leader ACKs, retries stop.
      leaderRadio.deaf = false;
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(leader.activeAlert?.packet.senderId, 5);
      expect(leader.activeAlert?.packet.alertCode, AlertCode.sos);
      expect(member.activeAlert?.leaderAck, isTrue);
      expect(member.isRetryingAlert, isFalse);

      // Leader phone: exactly one loud SOS alarm despite several retries.
      final sosAlarms = leaderAlarm.raised
          .where((a) => a.id == TrekAppController.sosAlarmId && a.level == AlarmLevel.sos)
          .toList();
      expect(sosAlarms.length, 1);
      expect(sosAlarms.single.title, contains('#5'));
      expect(leader.isAlarmRinging, isTrue);
      // The sender never alarms itself.
      expect(memberAlarm.raised.where((a) => a.id == TrekAppController.sosAlarmId), isEmpty);

      // Leader taps "Tôi đang tới hỗ trợ" → siren stops, victim sees responder.
      leader.markGoing();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(leader.isAlarmRinging, isFalse);
      expect(member.activeAlert?.responderGoingId, 1);

      // Victim clears the incident → Leader's alarm notification is cancelled.
      member.clearAlertAndResetIncident();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(leader.activeAlert, isNull);
      expect(leaderAlarm.active.contains(TrekAppController.sosAlarmId), isFalse);
    } finally {
      leader.dispose();
      member.dispose();
    }
  });

  test('Bluetooth off → warning + alarm, back on → scanning resumes; duplicate member id detected', () async {
    final net = VirtualBleMeshNetwork();
    final radio = net.addNode('me');
    final intruderRadio = net.addNode('intruder');
    net.connectBidirectional('me', 'intruder');

    final alarm = RecordingAlarmBridge();
    final ctrl = buildController(ble: fastBle(radio), alarm: alarm);
    final intruder = fastBle(intruderRadio);

    try {
      await ctrl.initialize(initialTrack: sampleTrack);
      await ctrl.setTransportMode(TransportMode.bleMesh);
      await ctrl.setSelfMemberId(7);
      expect(ctrl.bluetoothOff, isFalse);

      radio.setEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.bluetoothOff, isTrue);
      expect(alarm.active.contains(TrekAppController.radioAlarmId), isTrue);
      final diag = await ctrl.runPreTripDiagnostics();
      expect(diag.firstWhere((d) => d.title.contains('Mesh')).ok, isFalse);

      radio.setEnabled(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ctrl.bluetoothOff, isFalse);
      expect(radio.scanning, isTrue);
      expect(alarm.active.contains(TrekAppController.radioAlarmId), isFalse);

      // Another phone wrongly configured with OUR number (#7).
      await intruder.start(TrekSession(
        tripCode: ctrl.session.tripCode,
        meshPskHex: ctrl.session.meshPskHex,
        selfMemberId: 9,
        track: sampleTrack,
      ));
      await intruder.broadcastPosition(PositionPacket(
        memberId: 7,
        seq: 4242,
        lat: sampleTrack.points[3].lat,
        lon: sampleTrack.points[3].lon,
        elev: sampleTrack.points[3].elev,
        batteryPct: 60,
        role: MemberRole.mem,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ctrl.memberIdConflict, 7);
      expect(alarm.active.contains(TrekAppController.conflictAlarmId), isTrue);

      // Re-numbering clears the conflict.
      await ctrl.setSelfMemberId(11);
      expect(ctrl.memberIdConflict, isNull);
    } finally {
      await intruder.dispose();
      ctrl.dispose();
    }
  });

  test('Trip, member number & BLE mode survive restart; field log exports TX/RX/alerts as JSON', () async {
    final tempDir = await Directory.systemTemp.createTemp('trek_resume_');
    final dbPath = p.join(tempDir.path, 'trek.db');
    final packsDir = p.join(tempDir.path, 'offline_packs');

    final net = VirtualBleMeshNetwork();
    final radio = net.addNode('leader');
    final peerRadio = net.addNode('peer');
    net.connectBidirectional('leader', 'peer');
    final peer = fastBle(peerRadio);

    final db1 = TrekDatabase(defaultPath: dbPath, defaultFactory: databaseFactoryFfi);
    final ctrl1 = buildController(
      ble: fastBle(radio),
      alarm: RecordingAlarmBridge(),
      database: db1,
      packManager: OfflinePackManager(baseDirResolver: () async => packsDir),
    );

    late String psk;
    try {
      await ctrl1.initialize(initialTrack: sampleTrack);
      expect(ctrl1.restoredFromSavedTrip, isFalse);
      final pack = await ctrl1.createTripAsLeader(tripCode: 'RS-77', tripName: 'Resume test');
      psk = pack.meshPskHex;
      await ctrl1.setTransportMode(TransportMode.bleMesh);

      // Peer #3 talks to us so the journal has RX entries.
      await peer.start(TrekSession(tripCode: 'RS-77', meshPskHex: psk, selfMemberId: 3, track: sampleTrack));
      await peer.broadcastPosition(PositionPacket(
        memberId: 3,
        seq: 100,
        lat: sampleTrack.points[2].lat,
        lon: sampleTrack.points[2].lon,
        elev: sampleTrack.points[2].elev,
        batteryPct: 70,
        role: MemberRole.mem,
      ));
      ctrl1.triggerAlert(AlertCode.hazard);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(ctrl1.sessionPacketCount, greaterThan(0));

      final logFile = await ctrl1.buildFieldLogFile();
      final json = jsonDecode(await logFile.readAsString()) as Map<String, dynamic>;
      expect(json['format'], 'trekking-flow-field-log/v1');
      expect((json['trip'] as Map)['tripCode'], 'RS-77');
      expect((json['device'] as Map)['memberId'], 1);
      final stats = json['stats'] as Map<String, dynamic>;
      expect(stats['tx'] as int, greaterThan(0));
      expect(stats['rx'] as int, greaterThan(0));
      expect((stats['rxBySender'] as Map).containsKey('#3'), isTrue);
      expect(((stats['rxBySender'] as Map)['#3'] as Map)['rssiAvg'], -68);
      final alerts = json['alerts'] as List;
      expect(alerts.any((a) => (a as Map)['alertCode'] == AlertCode.hazard), isTrue);
      expect(logFile.path, startsWith(p.join(tempDir.path, 'exports')));
    } finally {
      await peer.dispose();
      await db1.close();
      ctrl1.dispose();
    }

    // ---- "Phone restarts": new controller, same database file ----
    final radio2 = VirtualBleMeshNetwork().addNode('leader2');
    final db2 = TrekDatabase(defaultPath: dbPath, defaultFactory: databaseFactoryFfi);
    final ctrl2 = buildController(
      ble: fastBle(radio2),
      alarm: RecordingAlarmBridge(),
      database: db2,
      packManager: OfflinePackManager(baseDirResolver: () async => packsDir),
    );
    try {
      await ctrl2.initialize(initialTrack: sampleTrack);
      expect(ctrl2.restoredFromSavedTrip, isTrue);
      expect(ctrl2.session.tripCode, 'RS-77');
      expect(ctrl2.session.meshPskHex, psk);
      expect(ctrl2.selfMemberId, 1);
      expect(ctrl2.leaderQrPack?.meshPskHex, psk);

      await ctrl2.resumeDone;
      expect(ctrl2.transportMode, TransportMode.bleMesh);
      expect(radio2.scanning, isTrue);
      // Last-known position of #3 restored from SQLite.
      expect(ctrl2.formation.ordered.any((m) => m.id == 3), isTrue);

      final logs = await db2.getPacketLogs('RS-77');
      expect(logs.any((l) => l.direction == PacketDirection.rx.name), isTrue);
    } finally {
      await db2.close();
      ctrl2.dispose();
      await tempDir.delete(recursive: true);
    }
  });

  test('Leader gets one heads-up per NEW formation problem (not idle), sim alarms from others ring', () async {
    final alarm = RecordingAlarmBridge();
    final ctrl = TrekAppController(
      identityStore: InMemoryIdentityStore(),
      telemetryProvider: MockTelemetryProvider(),
      foregroundController: NoopForegroundServiceBridge(),
      alarmBridge: alarm,
      formationAlarmCooldown: Duration.zero,
    );
    try {
      await ctrl.initialize(initialTrack: sampleTrack);
      await ctrl.createTripAsLeader(tripCode: 'SIM-1', tripName: 'Sim');
      ctrl.simulateGapIncident();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final formation = alarm.raised.where((a) => a.id == TrekAppController.formationAlarmId).toList();
      expect(formation, isNotEmpty);
      expect(formation.first.level, AlarmLevel.warn);
      final countAfterGap = formation.length;

      // Same problems again → no new alarm.
      ctrl.stepSimulation(1);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        alarm.raised.where((a) => a.id == TrekAppController.formationAlarmId).length,
        countAfterGap,
      );

      // Simulated #12 SOS reaches the Leader phone → loud alarm.
      ctrl.triggerAlert(AlertCode.sos, fromMemberId: 12);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        alarm.raised.any((a) => a.id == TrekAppController.sosAlarmId && a.level == AlarmLevel.sos),
        isTrue,
      );
      await ctrl.silenceAlarm();
      expect(ctrl.isAlarmRinging, isFalse);
    } finally {
      ctrl.dispose();
    }
  });

  test('PacketCodec ACK bit helpers used by retry logic', () {
    var mask = PacketCodec.setAckBit(0, 5);
    expect(PacketCodec.hasAckBit(mask, 5), isTrue);
    mask = PacketCodec.setAckBit(mask, 1);
    expect(PacketCodec.hasAckBit(mask, 1), isTrue);
    expect(PacketCodec.hasAckBit(mask, 8), isFalse);
  });
}

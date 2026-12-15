import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trekking_flow/core/geo/geo_engine.dart';
import 'package:trekking_flow/core/geo/geo_models.dart';
import 'package:trekking_flow/core/geo/gpx_parser.dart';
import 'package:trekking_flow/core/identity/device_identity.dart';
import 'package:trekking_flow/core/storage/trek_database.dart';
import 'package:trekking_flow/core/transport/mesh_transport.dart';
import 'package:trekking_flow/core/transport/packet_codec.dart';
import 'package:trekking_flow/core/transport/sim_transport.dart';

Uint8List _hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _bytesToCompactHex(Uint8List bytes) {
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

void main() {
  final gpxXml = File('assets/tracks/ta-nang-sample.gpx').readAsStringSync();

  test('GpxParser extracts coordinates, distances, and elevation gain', () {
    final track = GpxParser.parse(gpxXml);
    expect(track.points.length, 26);
    expect(track.totalDistM, greaterThan(2000));
    expect(track.totalDistM, lessThan(3500));
    expect(track.elevGainM, greaterThan(250));
    expect(track.elevLossM, greaterThan(100));
  });

  test('IdentityManager & QrJoinCodec keep QR payload under 1500 bytes without login', () async {
    final track = GpxParser.parse(gpxXml);
    final idMgr = IdentityManager(InMemoryIdentityStore());
    final leader = await idMgr.getOrCreate(
      defaultName: 'Anh Hùng',
      defaultRole: MemberRole.lead,
    );

    expect(leader.deviceId, matches(RegExp(r'^#M-[0-9A-F]{4}$')));
    final sameLeader = await idMgr.getOrCreate();
    expect(sameLeader.deviceId, leader.deviceId);

    final qr = QrJoinCodec.createQrJoinPack(
      tripCode: 'TN-1412',
      tripName: 'Ta Nang',
      leaderDeviceId: leader.deviceId,
      mapPackId: 'ta-nang-v1',
      trackPoints: track.points,
      toleranceMeters: 25,
    );

    expect(qr.byteLength, lessThan(1500));
    final parsed = QrJoinCodec.parseQrJoinPack(qr.qrString);
    expect(parsed.tripCode, 'TN-1412');
    expect(parsed.leaderDeviceId, leader.deviceId);
    expect(parsed.track.points.length, greaterThanOrEqualTo(2));
    expect(
      GeoEngine.haversineMeters(
        parsed.track.points.first.lat,
        parsed.track.points.first.lon,
        track.points.first.lat,
        track.points.first.lon,
      ),
      lessThan(2),
    );

    final simplified = GpxParser.simplifyTrack(track.points, toleranceMeters: 15);
    final reDecoded = GpxParser.decodeCompactTrack(GpxParser.encodeCompactTrack(simplified));
    expect(reDecoded.points.length, simplified.length);
  });

  test('GeoEngine bearingDegrees, cardinalDirectionVi, and snapToTrack work accurately', () {
    expect(GeoEngine.cardinalDirectionVi(GeoEngine.bearingDegrees(11.57, 108.53, 11.58, 108.53)), 'Bắc');
    expect(GeoEngine.cardinalDirectionVi(GeoEngine.bearingDegrees(11.57, 108.53, 11.57, 108.54)), 'Đông');
    expect(GeoEngine.cardinalDirectionVi(GeoEngine.bearingDegrees(11.57, 108.53, 11.56, 108.52)), 'Tây Nam');

    final switchback = GpxParser.buildTrackMetrics('Switchback', const [
      TrackPoint(lat: 11.5700, lon: 108.5300, elev: 1000),
      TrackPoint(lat: 11.5720, lon: 108.5300, elev: 1050),
      TrackPoint(lat: 11.5720, lon: 108.5315, elev: 1100),
      TrackPoint(lat: 11.5700, lon: 108.5315, elev: 1150),
    ]);

    final onTrail = GeoEngine.snapToTrack(11.5710, 108.5315, switchback.points);
    expect(onTrail.offTrackM, lessThan(2));
    expect(onTrail.trackDistM, greaterThan(400));

    final offTrail = GeoEngine.snapToTrack(11.5710, 108.5323, switchback.points);
    expect(offTrail.offTrackM, inInclusiveRange(75, 100));
  });

  test('PacketCodec matches exact JS wire bytes for 20B position & 24B alert + rejects CRC errors', () {
    const jsPosHex = '11000c002a06e51bab40afda18053e290c000cc2';
    const jsAltHex = '12000c006301000b000106e51b3040afd850053e0004010f';

    final posBytes = PacketCodec.encodePositionPacket(const PositionPacket(
      memberId: 12,
      seq: 42,
      lat: 11.5678123,
      lon: 108.5266456,
      elev: 1342,
      batteryPct: 41,
      role: MemberRole.mem,
      isIdle: true,
      gpsValid: true,
      ageSec: 12,
    ));
    expect(posBytes.length, PacketCodec.positionPacketBytes);
    expect(_bytesToCompactHex(posBytes), jsPosHex);

    final posDec = PacketCodec.decodePositionPacket(_hexToBytes(jsPosHex));
    expect(posDec.memberId, 12);
    expect(posDec.seq, 42);
    expect((posDec.lat - 11.5678123).abs(), lessThan(1e-6));
    expect((posDec.lon - 108.5266456).abs(), lessThan(1e-6));
    expect(posDec.elev, 1342);
    expect(posDec.batteryPct, 41);
    expect(posDec.role, MemberRole.mem);
    expect(posDec.isIdle, true);

    final badPos = Uint8List.fromList(posBytes);
    badPos[7] ^= 0xff;
    expect(() => PacketCodec.decodePositionPacket(badPos), throwsFormatException);

    var mask = PacketCodec.setAckBit(0, 1);
    mask = PacketCodec.setAckBit(mask, 11);
    final alertBytes = PacketCodec.encodeAlertPacket(AlertPacket(
      senderId: 12,
      seq: 99,
      alertCode: AlertCode.sos,
      targetResponderId: 11,
      leaderId: 1,
      lat: 11.5678,
      lon: 108.5266,
      elev: 1342,
      ackMask: mask,
    ));
    expect(alertBytes.length, PacketCodec.alertPacketBytes);
    expect(_bytesToCompactHex(alertBytes), jsAltHex);

    final alertDec = PacketCodec.decodeAlertPacket(_hexToBytes(jsAltHex));
    expect(alertDec.alertCode, AlertCode.sos);
    expect(alertDec.targetResponderId, 11);
    expect(PacketCodec.hasAckBit(alertDec.ackMask, 1), true);
    expect(PacketCodec.hasAckBit(alertDec.ackMask, 11), true);
    expect(PacketCodec.hasAckBit(alertDec.ackMask, 5), false);

    final badAlt = Uint8List.fromList(alertBytes);
    badAlt[10] ^= 0x01;
    expect(() => PacketCodec.decodeAlertPacket(badAlt), throwsFormatException);
  });

  test('analyzeFormation and findNearestResponder skip lost members and select nearest', () {
    final track = GpxParser.parse(gpxXml);
    final members = [
      MemberState(id: 1, name: 'Hùng', role: MemberRole.lead, lat: track.points[12].lat, lon: track.points[12].lon, elev: track.points[12].elev, batteryPct: 85, ageSec: 5),
      MemberState(id: 11, name: 'Nam', role: MemberRole.mem, lat: track.points[9].lat, lon: track.points[9].lon, elev: track.points[9].elev, batteryPct: 60, ageSec: 8),
      MemberState(id: 12, name: 'Lan', role: MemberRole.mem, lat: track.points[7].lat, lon: track.points[7].lon, elev: track.points[7].elev, batteryPct: 41, ageSec: 10, idleSec: 420, alertCode: AlertCode.needHelp),
      MemberState(id: 13, name: 'Phúc', role: MemberRole.mem, lat: track.points[8].lat, lon: track.points[8].lon, elev: track.points[8].elev, batteryPct: 70, ageSec: 250),
      MemberState(id: 16, name: 'Đạt', role: MemberRole.sweep, lat: track.points[4].lat, lon: track.points[4].lon, elev: track.points[4].elev, batteryPct: 88, ageSec: 12),
    ];

    final formation = GeoEngine.analyzeFormation(members, track.points);
    expect(formation.ordered.first.id, 1);
    expect(formation.ordered.last.id, 16);
    expect(formation.anomalies.any((a) => a.type == AnomalyType.formationGap), true);
    expect(formation.anomalies.any((a) => a.type == AnomalyType.idle && a.memberId == 12), true);
    expect(formation.anomalies.any((a) => a.type == AnomalyType.lostSignal && a.memberId == 13), true);

    final routing = GeoEngine.findNearestResponder(12, members, track.points);
    expect(routing.nearest?.responderId, 11);
    expect(routing.leader?.responderId, 1);
    expect(routing.nearest!.straightDistM, lessThan(routing.leader!.straightDistM));
  });

  test('TrekDatabase persists trips, members, and alerts offline in SQLite', () async {
    sqfliteFfiInit();
    final db = TrekDatabase();
    await db.open(dbPath: inMemoryDatabasePath, factory: databaseFactoryFfi);

    await db.saveTrip(const TripRecord(
      tripCode: 'TN-1412',
      tripName: 'Ta Nang',
      leaderDeviceId: '#M-A1B2',
      mapPackId: 'ta-nang-v1',
      meshPskHex: '00112233445566778899aabbccddeeff',
      compactTrack: '1157800,10853400,1180;-80,-60,25',
      createdAtMs: 1700000000000,
    ));

    final trip = await db.getLatestTrip();
    expect(trip?.tripCode, 'TN-1412');

    await db.upsertMembers('TN-1412', const [
      MemberState(id: 1, name: 'Hùng', role: MemberRole.lead, lat: 11.578, lon: 108.534, elev: 1180, batteryPct: 82, lastSeenMs: 1700000010000),
      MemberState(id: 12, name: 'Lan', role: MemberRole.mem, lat: 11.568, lon: 108.526, elev: 1340, batteryPct: 41, lastSeenMs: 1700000005000, alertCode: AlertCode.sos),
    ]);

    final storedMembers = await db.getMembers('TN-1412', nowMs: 1700000020000);
    expect(storedMembers.length, 2);
    expect(storedMembers[1].ageSec, 15);
    expect(storedMembers[1].alertCode, AlertCode.sos);

    final alertId = await db.insertAlert(const AlertLogEntry(
      tripCode: 'TN-1412',
      senderId: 12,
      senderName: 'Lan',
      alertCode: AlertCode.sos,
      targetResponderId: 11,
      leaderId: 1,
      lat: 11.568,
      lon: 108.526,
      elev: 1340,
      ackMask: 1,
      createdAtMs: 1700000015000,
    ));
    await db.updateAlertAck(alertId, PacketCodec.setAckBit(1, 11));
    await db.markResponderGoing(alertId, 11);

    final alerts = await db.getAlerts('TN-1412');
    expect(alerts.length, 1);
    expect(PacketCodec.hasAckBit(alerts.first.ackMask, 11), true);
    expect(alerts.first.responderGoingId, 11);

    await db.close();
  });

  test('SimTransport executes full 16-member trek, off-track, SOS and responder ACK workflow', () async {
    final track = GpxParser.parse(gpxXml);
    final sim = SimTransport();
    await sim.start(TrekSession(
      tripCode: 'TN-1412',
      meshPskHex: '00112233445566778899aabbccddeeff',
      selfMemberId: 8,
      track: track,
    ));

    expect(sim.currentMembers.length, 16);

    sim.step(60);
    for (final id in [12, 13, 14, 15, 16]) {
      sim.stopMember(id);
    }
    sim.step(180);

    var formation = GeoEngine.analyzeFormation(sim.currentMembers, track.points);
    expect(formation.anomalies.any((a) => a.type == AnomalyType.formationGap), true);

    sim.driftOffTrack(12, metersEast: 95);
    formation = GeoEngine.analyzeFormation(sim.currentMembers, track.points);
    expect(formation.anomalies.any((a) => a.type == AnomalyType.offTrack && a.memberId == 12), true);

    final alert = sim.triggerAlert(12, AlertCode.sos);
    expect(alert.nearestAck, true);
    expect(alert.leaderAck, true);
    expect(alert.routing.nearest, isNotNull);

    final responderId = alert.routing.nearest!.responderId;
    sim.markResponderGoing(responderId);
    expect(sim.currentAlert?.responderGoingId, responderId);

    await sim.dispose();
  });
}

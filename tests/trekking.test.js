import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import {
  ALERT_CODE,
  analyzeFormation,
  bearingDegrees,
  cardinalDirectionVi,
  findNearestResponder,
  haversineMeters,
  snapToTrack,
} from '../engine/src/geo-engine.js';
import {
  buildTrackMetrics,
  decodeCompactTrack,
  encodeCompactTrack,
  parseGpx,
  simplifyTrack,
} from '../engine/src/gpx.js';
import {
  createDeviceIdentity,
  createQrJoinPack,
  parseQrJoinPack,
} from '../engine/src/identity.js';
import {
  ALERT_PACKET_BYTES,
  POSITION_PACKET_BYTES,
  decodeAlertPacket,
  decodePositionPacket,
  encodeAlertPacket,
  encodePositionPacket,
  hasAckBit,
  setAckBit,
} from '../engine/src/packet-codec.js';
import { TrekkingSimulator } from '../engine/src/simulator.js';

const here = dirname(fileURLToPath(import.meta.url));
const gpxXml = readFileSync(join(here, '../tools/map-builder/tracks/ta-nang-sample.gpx'), 'utf8');

test('parseGpx extracts coordinates, distances, and elevation gain', () => {
  const track = parseGpx(gpxXml);
  assert.equal(track.points.length, 26);
  assert.ok(track.totalDistM > 2000 && track.totalDistM < 3500);
  assert.ok(track.elevGainM > 250);
  assert.ok(track.elevLossM > 100);
});

test('simplifyTrack + compact encoding keeps QR join pack under 1500 bytes', () => {
  const track = parseGpx(gpxXml);
  const leader = createDeviceIdentity('Anh Hung', 'lead');
  assert.match(leader.deviceId, /^#M-[0-9A-F]{4}$/);

  const qr = createQrJoinPack({
    tripCode: 'TN-1412',
    tripName: 'Ta Nang',
    leaderDeviceId: leader.deviceId,
    mapPackId: 'ta-nang-v1',
    trackPoints: track.points,
    toleranceMeters: 25,
  });

  assert.ok(qr.byteLength < 1500, `QR size ${qr.byteLength} should fit in a single QR code`);
  const parsed = parseQrJoinPack(qr.qrString);
  assert.equal(parsed.tripCode, 'TN-1412');
  assert.equal(parsed.leaderDeviceId, leader.deviceId);
  assert.ok(parsed.track.points.length >= 2);
  assert.ok(haversineMeters(parsed.track.points[0], track.points[0]) < 2);

  const rawSimplified = simplifyTrack(track.points, 15);
  const reDecoded = decodeCompactTrack(encodeCompactTrack(rawSimplified));
  assert.equal(reDecoded.points.length, rawSimplified.length);
});

test('bearingDegrees and cardinalDirectionVi calculate accurate directions', () => {
  const a = { lat: 11.57, lon: 108.53 };
  const north = { lat: 11.58, lon: 108.53 };
  const east = { lat: 11.57, lon: 108.54 };
  const sw = { lat: 11.56, lon: 108.52 };

  assert.ok(bearingDegrees(a, north) < 1 || bearingDegrees(a, north) > 359);
  assert.equal(cardinalDirectionVi(bearingDegrees(a, north)), 'Bắc');
  assert.equal(cardinalDirectionVi(bearingDegrees(a, east)), 'Đông');
  assert.equal(cardinalDirectionVi(bearingDegrees(a, sw)), 'Tây Nam');
});

test('snapToTrack handles off-track deviation and switchback trail ordering', () => {
  const track = buildTrackMetrics('Switchback', [
    { lat: 11.5700, lon: 108.5300, elev: 1000 },
    { lat: 11.5720, lon: 108.5300, elev: 1050 },
    { lat: 11.5720, lon: 108.5315, elev: 1100 },
    { lat: 11.5700, lon: 108.5315, elev: 1150 },
  ]);

  const onTrail = snapToTrack({ lat: 11.5710, lon: 108.5315 }, track.points);
  assert.ok(onTrail.offTrackM < 2);
  assert.ok(onTrail.trackDistM > 400);

  const offTrail = snapToTrack({ lat: 11.5710, lon: 108.5323 }, track.points);
  assert.ok(offTrail.offTrackM > 75 && offTrail.offTrackM < 100);
});

test('binary 20B position and 24B alert packets round-trip and reject CRC corruption', () => {
  const posBytes = encodePositionPacket({
    memberId: 12,
    seq: 42,
    lat: 11.5678123,
    lon: 108.5266456,
    elev: 1342,
    batteryPct: 41,
    role: 'mem',
    isIdle: true,
    gpsValid: true,
    ageSec: 12,
  });

  assert.equal(posBytes.length, POSITION_PACKET_BYTES);
  const posDec = decodePositionPacket(posBytes);
  assert.equal(posDec.memberId, 12);
  assert.equal(posDec.seq, 42);
  assert.ok(Math.abs(posDec.lat - 11.5678123) < 1e-6);
  assert.ok(Math.abs(posDec.lon - 108.5266456) < 1e-6);
  assert.equal(posDec.elev, 1342);
  assert.equal(posDec.batteryPct, 41);
  assert.equal(posDec.role, 'mem');
  assert.equal(posDec.isIdle, true);

  const corruptedPos = new Uint8Array(posBytes);
  corruptedPos[7] ^= 0xff;
  assert.throws(() => decodePositionPacket(corruptedPos), /CRC mismatch/);

  let mask = setAckBit(0, 1);
  mask = setAckBit(mask, 11);
  mask = setAckBit(mask, 24);
  const alertBytes = encodeAlertPacket({
    senderId: 12,
    seq: 99,
    alertCode: ALERT_CODE.SOS,
    targetResponderId: 11,
    leaderId: 1,
    lat: 11.5678,
    lon: 108.5266,
    elev: 1342,
    ackMask: mask,
  });

  assert.equal(alertBytes.length, ALERT_PACKET_BYTES);
  const alertDec = decodeAlertPacket(alertBytes);
  assert.equal(alertDec.alertCode, ALERT_CODE.SOS);
  assert.equal(alertDec.targetResponderId, 11);
  assert.equal(hasAckBit(alertDec.ackMask, 1), true);
  assert.equal(hasAckBit(alertDec.ackMask, 11), true);
  assert.equal(hasAckBit(alertDec.ackMask, 24), true);
  assert.equal(hasAckBit(alertDec.ackMask, 5), false);

  const corruptedAlert = new Uint8Array(alertBytes);
  corruptedAlert[10] ^= 0x01;
  assert.throws(() => decodeAlertPacket(corruptedAlert), /CRC mismatch/);
});

test('analyzeFormation and findNearestResponder select nearest reachable responder + leader', () => {
  const track = parseGpx(gpxXml);
  const members = [
    { id: 1, name: 'Hung', role: 'lead', lat: track.points[12].lat, lon: track.points[12].lon, elev: track.points[12].elev, batteryPct: 85, ageSec: 5 },
    { id: 11, name: 'Nam', role: 'mem', lat: track.points[9].lat, lon: track.points[9].lon, elev: track.points[9].elev, batteryPct: 60, ageSec: 8 },
    { id: 12, name: 'Lan', role: 'mem', lat: track.points[7].lat, lon: track.points[7].lon, elev: track.points[7].elev, batteryPct: 41, ageSec: 10, idleSec: 420, alertCode: ALERT_CODE.NEED_HELP },
    { id: 13, name: 'Phuc', role: 'mem', lat: track.points[8].lat, lon: track.points[8].lon, elev: track.points[8].elev, batteryPct: 70, ageSec: 250 }, // Lost signal (>180s) -> must be skipped!
    { id: 16, name: 'Dat', role: 'sweep', lat: track.points[4].lat, lon: track.points[4].lon, elev: track.points[4].elev, batteryPct: 88, ageSec: 12 },
  ];

  const formation = analyzeFormation(members, track.points, { gapThresholdM: 120 });
  assert.equal(formation.ordered[0].id, 1);
  assert.equal(formation.ordered[formation.ordered.length - 1].id, 16);
  assert.ok(formation.anomalies.some((a) => a.type === 'FORMATION_GAP'));
  assert.ok(formation.anomalies.some((a) => a.type === 'IDLE' && a.memberId === 12));
  assert.ok(formation.anomalies.some((a) => a.type === 'LOST_SIGNAL' && a.memberId === 13));

  const routing = findNearestResponder(12, members, track.points);
  assert.equal(routing.nearest.responderId, 11, 'Should skip lost-signal #13 and pick reachable #11');
  assert.equal(routing.leader.responderId, 1);
  assert.ok(routing.nearest.straightDistM < routing.leader.straightDistM);
});

test('TrekkingSimulator runs full 16-member movement, off-track, SOS and responder workflow', () => {
  const track = parseGpx(gpxXml);
  const sim = new TrekkingSimulator(track);

  let snap = sim.getSnapshot(8);
  assert.equal(snap.formation.ordered.length, 16);
  assert.equal(snap.formation.connectedCount, 16);

  sim.step(60);
  sim.stopMember(12);
  sim.stopMember(13);
  sim.stopMember(14);
  sim.stopMember(15);
  sim.stopMember(16);
  sim.step(180);

  snap = sim.getSnapshot(1);
  assert.ok(snap.formation.anomalies.some((a) => a.type === 'FORMATION_GAP'));

  sim.driftOffTrack(12, 95);
  snap = sim.getSnapshot(1);
  assert.ok(snap.formation.anomalies.some((a) => a.type === 'OFF_TRACK' && a.memberId === 12));

  const alert = sim.triggerAlert(12, ALERT_CODE.SOS);
  assert.equal(alert.nearestAck, true);
  assert.equal(alert.leaderAck, true);
  assert.ok(alert.routing.nearest);

  sim.markResponderGoing(alert.routing.nearest.responderId);
  assert.equal(sim.getSnapshot(1).activeAlert.responderGoingId, alert.routing.nearest.responderId);
});

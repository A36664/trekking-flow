import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseGpx } from '../engine/src/gpx.js';
import { ALERT_CODE } from '../engine/src/geo-engine.js';
import { createDeviceIdentity, createQrJoinPack } from '../engine/src/identity.js';
import { TrekkingSimulator } from '../engine/src/simulator.js';

const here = dirname(fileURLToPath(import.meta.url));
const gpxXml = readFileSync(join(here, '../tools/map-builder/tracks/ta-nang-sample.gpx'), 'utf8');
const track = parseGpx(gpxXml);

const leaderId = createDeviceIdentity('Hung', 'lead');
const qr = createQrJoinPack({
  tripCode: 'TN-1412',
  tripName: track.name,
  leaderDeviceId: leaderId.deviceId,
  mapPackId: 'ta-nang-lam-dong-v1',
  trackPoints: track.points,
});

console.log('=== TREKKING FLOW · CLI SIMULATOR ===');
console.log(`Track: ${track.name} | Total: ${track.totalDistM} m | +${track.elevGainM}m / -${track.elevLossM}m`);
console.log(`Leader Device: ${leaderId.deviceId} | QR payload: ${qr.byteLength} bytes (${qr.simplifiedPointCount} pts)`);

const sim = new TrekkingSimulator(track);
sim.step(60); // 1 minute normal hike
sim.stopMember(12); // #12 Lan stops
sim.step(300); // 5 minutes later -> gap + idle detected!

let snap = sim.getSnapshot(1);
console.log(`\n[t=${snap.elapsedSec}s] Connected: ${snap.formation.connectedCount}/16 | Spread: ${snap.formation.totalSpreadM}m`);
console.log('Anomalies:', snap.formation.anomalies);

const alert = sim.triggerAlert(12, ALERT_CODE.NEED_HELP);
console.log(`\n[SOS/HELP] From #${alert.senderId} ${alert.senderName} | Packet: 24 bytes (${alert.hex})`);
if (alert.routing.nearest) {
  const n = alert.routing.nearest;
  console.log(` -> Nearest responder: #${n.responderId} ${n.responderName} | Dist: ${n.straightDistM}m | Elev: ${n.elevDiffM >= 0 ? '+' : ''}${n.elevDiffM}m | Bearing: ${n.bearingDeg}° (${n.directionVi}) | ACK: ${alert.nearestAck}`);
}
if (alert.routing.leader) {
  const l = alert.routing.leader;
  console.log(` -> Leader notified: #${l.responderId} ${l.responderName} | Dist: ${l.straightDistM}m | Bearing: ${l.bearingDeg}° (${l.directionVi}) | ACK: ${alert.leaderAck}`);
}

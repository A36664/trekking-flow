import {
  ALERT_CODE,
  analyzeFormation,
  findNearestResponder,
  interpolateAtTrackDist,
} from './geo-engine.js';
import {
  decodeAlertPacket,
  decodePositionPacket,
  encodeAlertPacket,
  encodePositionPacket,
  hasAckBit,
  setAckBit,
} from './packet-codec.js';

const ROSTER_NAMES = [
  { id: 1, name: 'Hùng', role: 'lead' },
  { id: 2, name: 'Vy', role: 'mem' },
  { id: 3, name: 'Khánh', role: 'mem' },
  { id: 4, name: 'Thảo', role: 'mem' },
  { id: 5, name: 'Đức', role: 'mem' },
  { id: 6, name: 'An', role: 'mem' },
  { id: 7, name: 'Linh', role: 'mem' },
  { id: 8, name: 'Tuấn', role: 'mem' },
  { id: 9, name: 'Bình', role: 'mem' },
  { id: 10, name: 'Hà', role: 'mem' },
  { id: 11, name: 'Nam', role: 'mem' },
  { id: 12, name: 'Lan', role: 'mem' },
  { id: 13, name: 'Phúc', role: 'mem' },
  { id: 14, name: 'My', role: 'mem' },
  { id: 15, name: 'Sơn', role: 'mem' },
  { id: 16, name: 'Đạt', role: 'sweep' },
];

/**
 * Simulates 16 trekkers moving along a real GPX track, exchanging 20-byte position
 * packets and 24-byte alert packets through an offline mesh transport model.
 */
export class TrekkingSimulator {
  /**
   * @param {{ points: Array<{lat:number, lon:number, elev:number, cumDistM:number}>, totalDistM: number }} track
   * @param {{ formationConfig?: object }} [opts]
   */
  constructor(track, opts = {}) {
    this.track = track;
    this.formationConfig = opts.formationConfig || {};
    this.elapsedSec = 0;
    this.seq = 1;
    this.packetLog = [];
    this.activeAlert = null;

    this.reset();
  }

  reset() {
    this.elapsedSec = 0;
    this.seq = 1;
    this.packetLog = [];
    this.activeAlert = null;

    // Place 16 members initially from ~520m (Leader) down to ~140m (Chốt đoàn)
    this.members = ROSTER_NAMES.map((info, idx) => {
      const startDist = Math.max(20, 520 - idx * 25);
      const pos = interpolateAtTrackDist(this.track.points, startDist);
      return {
        ...info,
        distM: startDist,
        speedMps: 1.05 - (idx % 3) * 0.03,
        lat: pos.lat,
        lon: pos.lon,
        elev: pos.elev,
        offTrackLonDelta: 0,
        batteryPct: 92 - (idx % 5) * 6,
        idleSec: 0,
        ageSec: 0,
        stopped: false,
        alertCode: ALERT_CODE.NONE,
      };
    });
  }

  /**
   * Advance simulation by dtSec seconds and serialize/deserialize position packets.
   * @param {number} [dtSec=10]
   */
  step(dtSec = 10) {
    this.elapsedSec += dtSec;
    const maxDist = Math.max(0, this.track.totalDistM - 20);

    for (const m of this.members) {
      if (m.stopped) {
        m.idleSec += dtSec;
      } else {
        m.idleSec = 0;
        m.distM = Math.min(maxDist, m.distM + m.speedMps * dtSec);
      }

      const pos = interpolateAtTrackDist(this.track.points, m.distM);
      m.lat = pos.lat;
      m.lon = pos.lon + m.offTrackLonDelta;
      m.elev = pos.elev;
      m.batteryPct = Math.max(5, m.batteryPct - dtSec * 0.002);

      // Encode and decode through 20-byte binary codec to enforce exact wire fidelity
      const rawPacket = encodePositionPacket({
        memberId: m.id,
        seq: this.seq++,
        lat: m.lat,
        lon: m.lon,
        elev: m.elev,
        batteryPct: m.batteryPct,
        role: m.role,
        isIdle: m.idleSec >= 60,
        gpsValid: true,
        ageSec: m.ageSec,
      });
      const decoded = decodePositionPacket(rawPacket);
      m.lat = decoded.lat;
      m.lon = decoded.lon;
      m.elev = decoded.elev;
    }

    if (this.activeAlert) {
      const victim = this.members.find((m) => m.id === this.activeAlert.senderId);
      if (victim) {
        this.activeAlert.routing = findNearestResponder(
          victim.id,
          this.members,
          this.track.points,
        );
      }
    }
  }

  stopMember(memberId) {
    const m = this.members.find((x) => x.id === memberId);
    if (!m) throw new Error(`Member ${memberId} not found`);
    m.stopped = true;
  }

  resumeMember(memberId) {
    const m = this.members.find((x) => x.id === memberId);
    if (!m) throw new Error(`Member ${memberId} not found`);
    m.stopped = false;
    m.idleSec = 0;
    m.offTrackLonDelta = 0;
  }

  driftOffTrack(memberId, metersEast = 90) {
    const m = this.members.find((x) => x.id === memberId);
    if (!m) throw new Error(`Member ${memberId} not found`);
    const mPerDegLon = 111412.84 * Math.cos((m.lat * Math.PI) / 180);
    m.offTrackLonDelta = metersEast / mPerDegLon;
    m.lon += m.offTrackLonDelta;
  }

  triggerAlert(memberId, alertCode = ALERT_CODE.NEED_HELP) {
    const victim = this.members.find((x) => x.id === memberId);
    if (!victim) throw new Error(`Member ${memberId} not found`);

    victim.stopped = true;
    victim.alertCode = alertCode;

    const routing = findNearestResponder(victim.id, this.members, this.track.points);
    const nearestId = routing.nearest?.responderId ?? 0;
    const leaderId = routing.leader?.responderId ?? 1;

    let ackMask = 0;
    if (nearestId) ackMask = setAckBit(ackMask, nearestId);
    if (leaderId) ackMask = setAckBit(ackMask, leaderId);

    const rawAlert = encodeAlertPacket({
      senderId: victim.id,
      seq: this.seq++,
      alertCode,
      targetResponderId: nearestId,
      leaderId,
      lat: victim.lat,
      lon: victim.lon,
      elev: victim.elev,
      ackMask,
    });
    const decoded = decodeAlertPacket(rawAlert);

    this.activeAlert = {
      ...decoded,
      senderName: victim.name,
      nearestAck: nearestId ? hasAckBit(decoded.ackMask, nearestId) : false,
      leaderAck: leaderId ? hasAckBit(decoded.ackMask, leaderId) : false,
      responderGoingId: null,
      routing,
      hex: Array.from(rawAlert, (b) => b.toString(16).padStart(2, '0')).join(' '),
    };

    this.packetLog.unshift({
      elapsedSec: this.elapsedSec,
      type: 'ALERT_24B',
      from: `#${victim.id} ${victim.name}`,
      bytes: rawAlert.length,
      hex: this.activeAlert.hex,
    });
    if (this.packetLog.length > 12) this.packetLog.pop();

    return this.activeAlert;
  }

  markResponderGoing(responderId) {
    if (!this.activeAlert) return null;
    const responder = this.members.find((m) => m.id === responderId);
    if (!responder) throw new Error(`Responder ${responderId} not found`);

    this.activeAlert.responderGoingId = responderId;
    const raw = encodeAlertPacket({
      senderId: responderId,
      seq: this.seq++,
      alertCode: ALERT_CODE.RESPONDER_GOING,
      targetResponderId: this.activeAlert.senderId,
      leaderId: this.activeAlert.leaderId,
      lat: responder.lat,
      lon: responder.lon,
      elev: responder.elev,
      ackMask: setAckBit(this.activeAlert.ackMask, responderId),
    });

    this.packetLog.unshift({
      elapsedSec: this.elapsedSec,
      type: 'GOING_24B',
      from: `#${responder.id} ${responder.name}`,
      bytes: raw.length,
      hex: Array.from(raw, (b) => b.toString(16).padStart(2, '0')).join(' '),
    });
    if (this.packetLog.length > 12) this.packetLog.pop();

    return this.activeAlert;
  }

  clearAlert() {
    for (const m of this.members) {
      m.alertCode = ALERT_CODE.NONE;
      m.stopped = false;
      m.idleSec = 0;
      m.offTrackLonDelta = 0;
    }
    this.activeAlert = null;
  }

  getSnapshot(viewerId = 8) {
    const formation = analyzeFormation(this.members, this.track.points, this.formationConfig);
    const viewer = formation.ordered.find((m) => m.id === viewerId) || formation.ordered[0];

    return {
      elapsedSec: this.elapsedSec,
      viewer,
      formation,
      activeAlert: this.activeAlert,
      packetLog: this.packetLog,
      samplePositionPacketBytes: 20,
    };
  }
}

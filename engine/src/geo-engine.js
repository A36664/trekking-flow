const EARTH_RADIUS_M = 6371000;
const DEG_TO_RAD = Math.PI / 180;
const RAD_TO_DEG = 180 / Math.PI;

export const ALERT_CODE = {
  NONE: 0,
  SOS: 1,
  NEED_HELP: 2,
  LOST_TRAIL: 3,
  HAZARD: 4,
  RESPONDER_GOING: 5,
  ACK_RECEIVED: 6,
};

export const ROLE_CODE = {
  mem: 0,
  lead: 1,
  sweep: 2,
};

export const ROLE_FROM_CODE = ['mem', 'lead', 'sweep'];

export const DEFAULT_FORMATION_CONFIG = {
  gapThresholdM: 120,
  offTrackThresholdM: 60,
  idleThresholdSec: 300,
  lostSignalSec: 180,
};

/**
 * Great-circle Haversine distance in meters between two WGS84 points.
 * @param {{lat:number, lon:number}} a
 * @param {{lat:number, lon:number}} b
 */
export function haversineMeters(a, b) {
  const dLat = (b.lat - a.lat) * DEG_TO_RAD;
  const dLon = (b.lon - a.lon) * DEG_TO_RAD;
  const lat1 = a.lat * DEG_TO_RAD;
  const lat2 = b.lat * DEG_TO_RAD;
  const sinLat = Math.sin(dLat / 2);
  const sinLon = Math.sin(dLon / 2);
  const h = sinLat * sinLat + Math.cos(lat1) * Math.cos(lat2) * sinLon * sinLon;
  return 2 * EARTH_RADIUS_M * Math.asin(Math.min(1, Math.sqrt(h)));
}

/**
 * Forward compass bearing in degrees [0, 360) from point A to point B.
 * @param {{lat:number, lon:number}} from
 * @param {{lat:number, lon:number}} to
 */
export function bearingDegrees(from, to) {
  const lat1 = from.lat * DEG_TO_RAD;
  const lat2 = to.lat * DEG_TO_RAD;
  const dLon = (to.lon - from.lon) * DEG_TO_RAD;
  const y = Math.sin(dLon) * Math.cos(lat2);
  const x = Math.cos(lat1) * Math.sin(lat2) - Math.sin(lat1) * Math.cos(lat2) * Math.cos(dLon);
  return ((Math.atan2(y, x) * RAD_TO_DEG) + 360) % 360;
}

const CARDINALS_VI = ['Bắc', 'Đông Bắc', 'Đông', 'Đông Nam', 'Nam', 'Tây Nam', 'Tây', 'Tây Bắc'];

/**
 * Convert numeric compass bearing into Vietnamese cardinal label.
 * @param {number} deg
 */
export function cardinalDirectionVi(deg) {
  const normalized = ((deg % 360) + 360) % 360;
  const idx = Math.round(normalized / 45) % 8;
  return CARDINALS_VI[idx];
}

/**
 * Interpolate coordinates and elevation along GPX track at given cumulative distance.
 * @param {Array<{lat:number, lon:number, elev:number, cumDistM:number}>} trackPoints
 * @param {number} targetDistM
 */
export function interpolateAtTrackDist(trackPoints, targetDistM) {
  if (!trackPoints || trackPoints.length === 0) {
    throw new Error('Track points cannot be empty');
  }
  if (trackPoints.length === 1 || targetDistM <= 0) {
    return { ...trackPoints[0], cumDistM: 0 };
  }
  const last = trackPoints[trackPoints.length - 1];
  if (targetDistM >= last.cumDistM) {
    return { ...last };
  }

  for (let i = 0; i < trackPoints.length - 1; i++) {
    const a = trackPoints[i];
    const b = trackPoints[i + 1];
    if (targetDistM >= a.cumDistM && targetDistM <= b.cumDistM) {
      const segLen = b.cumDistM - a.cumDistM;
      const t = segLen > 0 ? (targetDistM - a.cumDistM) / segLen : 0;
      return {
        lat: a.lat + (b.lat - a.lat) * t,
        lon: a.lon + (b.lon - a.lon) * t,
        elev: Math.round(a.elev + (b.elev - a.elev) * t),
        cumDistM: targetDistM,
      };
    }
  }
  return { ...last };
}

/**
 * Snap a GPS coordinate to the closest segment on the GPX trail polyline.
 * Returns cumulative distance along the trail and perpendicular off-track distance.
 * @param {{lat:number, lon:number, elev?:number}} point
 * @param {Array<{lat:number, lon:number, elev:number, cumDistM:number}>} trackPoints
 */
export function snapToTrack(point, trackPoints) {
  if (!trackPoints || trackPoints.length === 0) {
    throw new Error('Track points cannot be empty');
  }
  if (trackPoints.length === 1) {
    return {
      segmentIndex: 0,
      trackDistM: 0,
      offTrackM: haversineMeters(point, trackPoints[0]),
      projected: { ...trackPoints[0] },
    };
  }

  let best = {
    segmentIndex: 0,
    trackDistM: 0,
    offTrackM: Infinity,
    projected: trackPoints[0],
  };

  const mPerDegLat = 111132.92;
  const mPerDegLon = 111412.84 * Math.cos(point.lat * DEG_TO_RAD);

  for (let i = 0; i < trackPoints.length - 1; i++) {
    const a = trackPoints[i];
    const b = trackPoints[i + 1];

    const bx = (b.lon - a.lon) * mPerDegLon;
    const by = (b.lat - a.lat) * mPerDegLat;
    const px = (point.lon - a.lon) * mPerDegLon;
    const py = (point.lat - a.lat) * mPerDegLat;

    const lenSq = bx * bx + by * by;
    const t = lenSq > 0 ? Math.max(0, Math.min(1, (px * bx + py * by) / lenSq)) : 0;

    const proj = {
      lat: a.lat + (b.lat - a.lat) * t,
      lon: a.lon + (b.lon - a.lon) * t,
      elev: Math.round(a.elev + (b.elev - a.elev) * t),
    };

    const offTrackM = haversineMeters(point, proj);
    if (offTrackM < best.offTrackM) {
      const segLen = b.cumDistM - a.cumDistM;
      best = {
        segmentIndex: i,
        trackDistM: a.cumDistM + segLen * t,
        offTrackM,
        projected: proj,
      };
    }
  }

  return best;
}

/**
 * Analyze the linear formation (10-20 members) along the GPX route.
 * Sorts members from front-most (highest trail progress) to rear-most,
 * calculates inter-member gaps, elevation changes, and anomaly alerts.
 *
 * @param {Array<object>} members
 * @param {Array<object>} trackPoints
 * @param {Partial<typeof DEFAULT_FORMATION_CONFIG>} [userConfig]
 */
export function analyzeFormation(members, trackPoints, userConfig = {}) {
  const cfg = { ...DEFAULT_FORMATION_CONFIG, ...userConfig };
  if (!members || members.length === 0) {
    return {
      ordered: [],
      links: [],
      anomalies: [],
      totalSpreadM: 0,
      connectedCount: 0,
      leader: null,
      sweeper: null,
    };
  }

  const enriched = members.map((m) => {
    const snap = snapToTrack(m, trackPoints);
    const ageSec = m.ageSec ?? 0;
    const idleSec = m.idleSec ?? 0;
    const alertCode = m.alertCode ?? ALERT_CODE.NONE;

    const isOffTrack = snap.offTrackM >= cfg.offTrackThresholdM;
    const isIdle = idleSec >= cfg.idleThresholdSec;
    const isLost = ageSec >= cfg.lostSignalSec;
    const hasActiveAlert = alertCode === ALERT_CODE.SOS
      || alertCode === ALERT_CODE.NEED_HELP
      || alertCode === ALERT_CODE.LOST_TRAIL;

    return {
      ...m,
      trackDistM: snap.trackDistM,
      offTrackM: Math.round(snap.offTrackM),
      isOffTrack,
      isIdle,
      isLost,
      hasActiveAlert,
    };
  });

  // Sort from front of pack (largest cumulative trail distance) to rear
  const ordered = [...enriched].sort((a, b) => b.trackDistM - a.trackDistM);

  const links = [];
  const anomalies = [];

  for (let i = 0; i < ordered.length; i++) {
    const cur = ordered[i];
    if (cur.hasActiveAlert) {
      anomalies.push({ type: 'ALERT', memberId: cur.id, memberName: cur.name, alertCode: cur.alertCode });
    }
    if (cur.isOffTrack) {
      anomalies.push({ type: 'OFF_TRACK', memberId: cur.id, memberName: cur.name, offTrackM: cur.offTrackM });
    }
    if (cur.isIdle) {
      anomalies.push({ type: 'IDLE', memberId: cur.id, memberName: cur.name, idleSec: cur.idleSec });
    }
    if (cur.isLost) {
      anomalies.push({ type: 'LOST_SIGNAL', memberId: cur.id, memberName: cur.name, ageSec: cur.ageSec });
    }

    if (i < ordered.length - 1) {
      const next = ordered[i + 1];
      const trailGapM = Math.max(0, Math.round(cur.trackDistM - next.trackDistM));
      const straightGapM = Math.round(haversineMeters(cur, next));
      const elevDiffM = Math.round(cur.elev - next.elev);
      const isGapAlert = trailGapM >= cfg.gapThresholdM;

      links.push({
        fromId: cur.id,
        toId: next.id,
        trailGapM,
        straightGapM,
        elevDiffM,
        isGapAlert,
      });

      if (isGapAlert) {
        anomalies.push({
          type: 'FORMATION_GAP',
          fromId: cur.id,
          toId: next.id,
          trailGapM,
        });
      }
    }
  }

  const totalSpreadM = ordered.length >= 2
    ? Math.max(0, Math.round(ordered[0].trackDistM - ordered[ordered.length - 1].trackDistM))
    : 0;

  const leader = ordered.find((m) => m.role === 'lead') || ordered[0];
  const sweeper = ordered.find((m) => m.role === 'sweep') || ordered[ordered.length - 1];
  const connectedCount = ordered.filter((m) => !m.isLost).length;

  return {
    ordered,
    links,
    anomalies,
    totalSpreadM,
    connectedCount,
    leader,
    sweeper,
  };
}

function buildGuidance(responder, victim, trackPoints) {
  const straightDistM = Math.round(haversineMeters(responder, victim));
  const respSnap = snapToTrack(responder, trackPoints);
  const vicSnap = snapToTrack(victim, trackPoints);
  const trailDistM = Math.round(Math.abs(respSnap.trackDistM - vicSnap.trackDistM));
  const elevDiffM = Math.round((victim.elev ?? 0) - (responder.elev ?? 0));
  const bearingDeg = Math.round(bearingDegrees(responder, victim));

  return {
    responderId: responder.id,
    responderName: responder.name,
    responderRole: responder.role,
    straightDistM,
    trailDistM,
    elevDiffM,
    bearingDeg,
    directionVi: cardinalDirectionVi(bearingDeg),
  };
}

/**
 * Route an alert to the nearest reachable member (preferring non-leader healthy members first,
 * falling back to anyone reachable) AND compute separate guidance for the Leader.
 *
 * @param {number} victimId
 * @param {Array<object>} members
 * @param {Array<object>} trackPoints
 * @param {{ lostSignalSec?: number, minBatteryPct?: number }} [options]
 */
export function findNearestResponder(victimId, members, trackPoints, options = {}) {
  const lostSignalSec = options.lostSignalSec ?? DEFAULT_FORMATION_CONFIG.lostSignalSec;
  const minBatteryPct = options.minBatteryPct ?? 10;

  const victim = members.find((m) => m.id === victimId);
  if (!victim) throw new Error(`Victim member ${victimId} not found`);

  const leader = members.find((m) => m.role === 'lead' && m.id !== victimId) || null;
  const leaderGuidance = leader ? buildGuidance(leader, victim, trackPoints) : null;

  const reachableOthers = members.filter((m) =>
    m.id !== victimId
    && (m.ageSec ?? 0) < lostSignalSec
    && (m.alertCode ?? ALERT_CODE.NONE) !== ALERT_CODE.SOS
  );

  // Prefer healthy battery (>minBatteryPct); fallback to all reachable if everyone is low
  const healthy = reachableOthers.filter((m) => (m.batteryPct ?? 100) >= minBatteryPct);
  const pool = healthy.length > 0 ? healthy : reachableOthers;

  if (pool.length === 0) {
    return { victim, nearest: null, leader: leaderGuidance };
  }

  const ranked = pool
    .map((cand) => buildGuidance(cand, victim, trackPoints))
    .sort((a, b) => a.straightDistM - b.straightDistM);

  return {
    victim,
    nearest: ranked[0],
    candidates: ranked.slice(0, 3),
    leader: leaderGuidance,
  };
}

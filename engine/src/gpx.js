import { haversineMeters } from './geo-engine.js';

/**
 * Parse GPX XML string into normalized track points with cumulative distances.
 * Zero external dependencies so it runs identically in Node.js and browsers.
 * @param {string} xmlString
 * @returns {{ name: string, points: Array<{lat:number, lon:number, elev:number, cumDistM:number}>, totalDistM: number, elevGainM: number, elevLossM: number }}
 */
export function parseGpx(xmlString) {
  if (typeof xmlString !== 'string' || !xmlString.trim()) {
    throw new Error('GPX input must be a non-empty XML string');
  }

  const nameMatch = xmlString.match(/<trk>\s*<name>([\s\S]*?)<\/name>/i)
    || xmlString.match(/<metadata>[\s\S]*?<name>([\s\S]*?)<\/name>/i);
  const name = nameMatch ? nameMatch[1].trim() : 'Unnamed Track';

  const trkptRegex = /<trkpt\b([^>]*)>([\s\S]*?)<\/trkpt>|<trkpt\b([^>]*)\/>/gi;
  const rawPoints = [];
  let match;

  while ((match = trkptRegex.exec(xmlString)) !== null) {
    const attrs = match[1] || match[3] || '';
    const body = match[2] || '';
    const latMatch = attrs.match(/\blat\s*=\s*["']([^"']+)["']/i);
    const lonMatch = attrs.match(/\blon\s*=\s*["']([^"']+)["']/i);
    if (!latMatch || !lonMatch) continue;

    const lat = Number(latMatch[1]);
    const lon = Number(lonMatch[1]);
    if (!Number.isFinite(lat) || !Number.isFinite(lon)) continue;

    const eleMatch = body.match(/<ele>\s*([^<\s]+)\s*<\/ele>/i);
    const elev = eleMatch && Number.isFinite(Number(eleMatch[1])) ? Number(eleMatch[1]) : 0;
    rawPoints.push({ lat, lon, elev });
  }

  if (rawPoints.length === 0) {
    throw new Error('No valid <trkpt> coordinates found in GPX');
  }

  return buildTrackMetrics(name, rawPoints);
}

/**
 * Compute cumulative track distance and elevation gain/loss for raw coordinates.
 * @param {string} name
 * @param {Array<{lat:number, lon:number, elev?:number}>} rawPoints
 */
export function buildTrackMetrics(name, rawPoints) {
  let cumDistM = 0;
  let elevGainM = 0;
  let elevLossM = 0;
  const points = rawPoints.map((pt, idx) => {
    const elev = Number.isFinite(pt.elev) ? pt.elev : 0;
    if (idx > 0) {
      const prev = rawPoints[idx - 1];
      cumDistM += haversineMeters(prev, pt);
      const prevElev = Number.isFinite(prev.elev) ? prev.elev : 0;
      const dElev = elev - prevElev;
      if (dElev > 0) elevGainM += dElev;
      else elevLossM += Math.abs(dElev);
    }
    return {
      lat: pt.lat,
      lon: pt.lon,
      elev: Math.round(elev),
      cumDistM,
    };
  });

  return {
    name,
    points,
    totalDistM: Math.round(cumDistM),
    elevGainM: Math.round(elevGainM),
    elevLossM: Math.round(elevLossM),
  };
}

function perpendicularDistanceMeters(p, a, b) {
  const rad = Math.PI / 180;
  const meanLatRad = ((a.lat + b.lat) / 2) * rad;
  const mPerDegLat = 111132.92;
  const mPerDegLon = 111412.84 * Math.cos(meanLatRad);

  const ax = (a.lon - a.lon) * mPerDegLon;
  const ay = (a.lat - a.lat) * mPerDegLat;
  const bx = (b.lon - a.lon) * mPerDegLon;
  const by = (b.lat - a.lat) * mPerDegLat;
  const px = (p.lon - a.lon) * mPerDegLon;
  const py = (p.lat - a.lat) * mPerDegLat;

  const dx = bx - ax;
  const dy = by - ay;
  const lenSq = dx * dx + dy * dy;
  if (lenSq === 0) return Math.hypot(px, py);

  const t = Math.max(0, Math.min(1, (px * dx + py * dy) / lenSq));
  return Math.hypot(px - t * dx, py - t * dy);
}

/**
 * Douglas-Peucker simplification so a trail track fits comfortably inside a single QR code.
 * @param {Array<{lat:number, lon:number, elev?:number}>} points
 * @param {number} toleranceMeters
 */
export function simplifyTrack(points, toleranceMeters = 18) {
  if (points.length <= 2) return points.slice();

  let maxDist = 0;
  let splitIdx = 0;
  const first = points[0];
  const last = points[points.length - 1];

  for (let i = 1; i < points.length - 1; i++) {
    const dist = perpendicularDistanceMeters(points[i], first, last);
    if (dist > maxDist) {
      maxDist = dist;
      splitIdx = i;
    }
  }

  if (maxDist > toleranceMeters) {
    const left = simplifyTrack(points.slice(0, splitIdx + 1), toleranceMeters);
    const right = simplifyTrack(points.slice(splitIdx), toleranceMeters);
    return [...left.slice(0, -1), ...right];
  }
  return [first, last];
}

/**
 * Delta-encode simplified track into compact ASCII string for QR pairing.
 * Precision: 1e-5 deg (~1.1 m), elevation in meters.
 * @param {Array<{lat:number, lon:number, elev?:number}>} points
 */
export function encodeCompactTrack(points) {
  if (!points.length) return '';
  let prevLat = 0;
  let prevLon = 0;
  let prevEle = 0;
  const parts = [];

  for (const pt of points) {
    const iLat = Math.round(pt.lat * 1e5);
    const iLon = Math.round(pt.lon * 1e5);
    const iEle = Math.round(pt.elev || 0);
    parts.push(`${iLat - prevLat},${iLon - prevLon},${iEle - prevEle}`);
    prevLat = iLat;
    prevLon = iLon;
    prevEle = iEle;
  }
  return parts.join(';');
}

/**
 * Decode compact QR track string back into track points with metrics.
 * @param {string} encoded
 * @param {string} name
 */
export function decodeCompactTrack(encoded, name = 'Shared QR Track') {
  if (!encoded) throw new Error('Empty compact track string');
  let latAcc = 0;
  let lonAcc = 0;
  let eleAcc = 0;
  const raw = encoded.split(';').map((seg) => {
    const [dLat, dLon, dEle] = seg.split(',').map(Number);
    if (!Number.isFinite(dLat) || !Number.isFinite(dLon) || !Number.isFinite(dEle)) {
      throw new Error(`Invalid compact track segment: ${seg}`);
    }
    latAcc += dLat;
    lonAcc += dLon;
    eleAcc += dEle;
    return {
      lat: latAcc / 1e5,
      lon: lonAcc / 1e5,
      elev: eleAcc,
    };
  });
  return buildTrackMetrics(name, raw);
}

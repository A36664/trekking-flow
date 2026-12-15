import { decodeCompactTrack, encodeCompactTrack, simplifyTrack } from './gpx.js';

function randomBytes(length) {
  const arr = new Uint8Array(length);
  if (globalThis.crypto && typeof globalThis.crypto.getRandomValues === 'function') {
    globalThis.crypto.getRandomValues(arr);
  } else {
    for (let i = 0; i < length; i++) arr[i] = Math.floor(Math.random() * 256);
  }
  return arr;
}

function toHex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

/**
 * Generate a local device identity without any cloud account or login.
 * Stored locally on the phone; includes a human-readable short tag like "#M-7A29".
 */
export function createDeviceIdentity(displayName = 'Thành viên', role = 'mem') {
  const keyBytes = randomBytes(16);
  const fullId = toHex(keyBytes);
  const shortHex = fullId.slice(0, 4).toUpperCase();
  const shortNum = ((keyBytes[0] << 8) | keyBytes[1]) & 0x7fff || 1001;

  return {
    deviceId: `#M-${shortHex}`,
    deviceFingerprint: fullId,
    shortNum,
    displayName,
    role,
  };
}

/**
 * Create a compact QR Join Payload produced by the Leader's phone at the trailhead.
 * Contains trip code, 128-bit Mesh Pre-Shared Key (PSK), map pack ID, and simplified GPX track.
 * Designed to stay small enough (< 1.5 KB) to scan offline with a single QR code.
 *
 * @param {{ tripCode: string, tripName: string, leaderDeviceId: string, mapPackId: string, trackPoints: Array<{lat:number, lon:number, elev:number}>, toleranceMeters?: number }} opts
 */
export function createQrJoinPack(opts) {
  const simplified = simplifyTrack(opts.trackPoints, opts.toleranceMeters ?? 25);
  const compactTrack = encodeCompactTrack(simplified);
  const pskHex = toHex(randomBytes(16));

  const payload = {
    v: 1,
    c: opts.tripCode,
    n: opts.tripName,
    l: opts.leaderDeviceId,
    m: opts.mapPackId,
    k: pskHex,
    t: compactTrack,
  };

  const json = JSON.stringify(payload);
  return {
    qrString: `TF1:${json}`,
    byteLength: json.length + 4,
    simplifiedPointCount: simplified.length,
    payload,
  };
}

/**
 * Parse a scanned offline QR Join string on a Member's device.
 * @param {string} qrString
 */
export function parseQrJoinPack(qrString) {
  if (typeof qrString !== 'string' || !qrString.startsWith('TF1:')) {
    throw new Error('Invalid TrekkingFlow QR prefix');
  }
  const parsed = JSON.parse(qrString.slice(4));
  if (parsed.v !== 1 || !parsed.c || !parsed.k || !parsed.t) {
    throw new Error('Incomplete QR join pack');
  }
  const track = decodeCompactTrack(parsed.t, parsed.n || parsed.c);
  return {
    tripCode: parsed.c,
    tripName: parsed.n || parsed.c,
    leaderDeviceId: parsed.l,
    mapPackId: parsed.m,
    meshPskHex: parsed.k,
    track,
  };
}

import { ALERT_CODE, ROLE_CODE, ROLE_FROM_CODE } from './geo-engine.js';

export const PACKET_VERSION = 1;
export const MSG_TYPE_POSITION = 0x01;
export const MSG_TYPE_ALERT = 0x02;

export const POSITION_PACKET_BYTES = 20;
export const ALERT_PACKET_BYTES = 24;

/**
 * Standard CRC-8/MAXIM-like polynomial (0x07) for lightweight radio integrity check.
 * @param {Uint8Array} bytes
 * @param {number} length
 */
export function computeCrc8(bytes, length) {
  let crc = 0x00;
  for (let i = 0; i < length; i++) {
    crc ^= bytes[i];
    for (let bit = 0; bit < 8; bit++) {
      crc = (crc & 0x80) !== 0 ? ((crc << 1) ^ 0x07) & 0xff : (crc << 1) & 0xff;
    }
  }
  return crc;
}

/**
 * Encode a compact 20-byte binary Position Packet for LoRa / BLE broadcast.
 * Layout:
 *  [0]     version (high nibble) | msgType (low nibble)
 *  [1..2]  memberId (uint16 BE)
 *  [3..4]  seq (uint16 BE)
 *  [5..8]  lat * 1e7 (int32 BE)
 *  [9..12] lon * 1e7 (int32 BE)
 *  [13..14] elevM (int16 BE)
 *  [15]    batteryPct (uint8, 0..100)
 *  [16]    flags (bits 0..1: roleCode, bit 2: isIdle, bit 3: gpsValid)
 *  [17..18] ageSec (uint16 BE)
 *  [19]    crc8
 *
 * @param {{memberId:number, seq:number, lat:number, lon:number, elev:number, batteryPct:number, role:string, isIdle?:boolean, gpsValid?:boolean, ageSec?:number}} p
 * @returns {Uint8Array}
 */
export function encodePositionPacket(p) {
  const buf = new ArrayBuffer(POSITION_PACKET_BYTES);
  const view = new DataView(buf);
  const bytes = new Uint8Array(buf);

  const roleCode = ROLE_CODE[p.role] ?? 0;
  const flags = (roleCode & 0x03)
    | ((p.isIdle ? 1 : 0) << 2)
    | (((p.gpsValid ?? true) ? 1 : 0) << 3);

  view.setUint8(0, ((PACKET_VERSION & 0x0f) << 4) | (MSG_TYPE_POSITION & 0x0f));
  view.setUint16(1, p.memberId & 0xffff, false);
  view.setUint16(3, (p.seq ?? 0) & 0xffff, false);
  view.setInt32(5, Math.round(p.lat * 1e7), false);
  view.setInt32(9, Math.round(p.lon * 1e7), false);
  view.setInt16(13, Math.max(-32768, Math.min(32767, Math.round(p.elev ?? 0))), false);
  view.setUint8(15, Math.max(0, Math.min(100, Math.round(p.batteryPct ?? 100))));
  view.setUint8(16, flags);
  view.setUint16(17, Math.max(0, Math.min(65535, Math.round(p.ageSec ?? 0))), false);
  view.setUint8(19, computeCrc8(bytes, POSITION_PACKET_BYTES - 1));

  return bytes;
}

/**
 * Decode and CRC-verify a 20-byte binary Position Packet.
 * @param {Uint8Array} bytes
 */
export function decodePositionPacket(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.length !== POSITION_PACKET_BYTES) {
    throw new Error(`Expected ${POSITION_PACKET_BYTES}-byte position packet`);
  }
  const expectedCrc = computeCrc8(bytes, POSITION_PACKET_BYTES - 1);
  if (bytes[19] !== expectedCrc) {
    throw new Error('Position packet CRC mismatch');
  }

  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const header = view.getUint8(0);
  const version = (header >> 4) & 0x0f;
  const msgType = header & 0x0f;
  if (msgType !== MSG_TYPE_POSITION) {
    throw new Error(`Unexpected msgType ${msgType} for position packet`);
  }

  const flags = view.getUint8(16);
  const roleCode = flags & 0x03;

  return {
    version,
    msgType,
    memberId: view.getUint16(1, false),
    seq: view.getUint16(3, false),
    lat: view.getInt32(5, false) / 1e7,
    lon: view.getInt32(9, false) / 1e7,
    elev: view.getInt16(13, false),
    batteryPct: view.getUint8(15),
    role: ROLE_FROM_CODE[roleCode] ?? 'mem',
    isIdle: Boolean((flags >> 2) & 0x01),
    gpsValid: Boolean((flags >> 3) & 0x01),
    ageSec: view.getUint16(17, false),
  };
}

/**
 * Set a member bit (1-based member ID 1..24) inside a 24-bit ACK bitmask.
 * @param {number} mask
 * @param {number} memberId
 */
export function setAckBit(mask, memberId) {
  if (memberId < 1 || memberId > 24) return mask;
  return (mask | (1 << (memberId - 1))) >>> 0;
}

/**
 * Check whether memberId (1..24) has acknowledged inside the 24-bit mask.
 * @param {number} mask
 * @param {number} memberId
 */
export function hasAckBit(mask, memberId) {
  if (memberId < 1 || memberId > 24) return false;
  return Boolean((mask >>> (memberId - 1)) & 1);
}

/**
 * Encode a compact 24-byte Alert / SOS / Responder ACK Packet.
 * Layout:
 *  [0]     version | msgType (0x02)
 *  [1..2]  senderId (uint16 BE)
 *  [3..4]  seq (uint16 BE)
 *  [5]     alertCode (uint8)
 *  [6..7]  targetResponderId (uint16 BE, 0 if broadcast)
 *  [8..9]  leaderId (uint16 BE)
 *  [10..13] lat * 1e7 (int32 BE)
 *  [14..17] lon * 1e7 (int32 BE)
 *  [18..19] elevM (int16 BE)
 *  [20..22] ackBitmask (uint24 BE, supports up to 24 members)
 *  [23]    crc8
 *
 * @param {{senderId:number, seq:number, alertCode:number, targetResponderId?:number, leaderId?:number, lat:number, lon:number, elev:number, ackMask?:number}} a
 * @returns {Uint8Array}
 */
export function encodeAlertPacket(a) {
  const buf = new ArrayBuffer(ALERT_PACKET_BYTES);
  const view = new DataView(buf);
  const bytes = new Uint8Array(buf);

  const mask = (a.ackMask ?? 0) >>> 0;

  view.setUint8(0, ((PACKET_VERSION & 0x0f) << 4) | (MSG_TYPE_ALERT & 0x0f));
  view.setUint16(1, a.senderId & 0xffff, false);
  view.setUint16(3, (a.seq ?? 0) & 0xffff, false);
  view.setUint8(5, (a.alertCode ?? ALERT_CODE.SOS) & 0xff);
  view.setUint16(6, (a.targetResponderId ?? 0) & 0xffff, false);
  view.setUint16(8, (a.leaderId ?? 1) & 0xffff, false);
  view.setInt32(10, Math.round(a.lat * 1e7), false);
  view.setInt32(14, Math.round(a.lon * 1e7), false);
  view.setInt16(18, Math.max(-32768, Math.min(32767, Math.round(a.elev ?? 0))), false);
  view.setUint8(20, (mask >>> 16) & 0xff);
  view.setUint8(21, (mask >>> 8) & 0xff);
  view.setUint8(22, mask & 0xff);
  view.setUint8(23, computeCrc8(bytes, ALERT_PACKET_BYTES - 1));

  return bytes;
}

/**
 * Decode and CRC-verify a 24-byte Alert / SOS Packet.
 * @param {Uint8Array} bytes
 */
export function decodeAlertPacket(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.length !== ALERT_PACKET_BYTES) {
    throw new Error(`Expected ${ALERT_PACKET_BYTES}-byte alert packet`);
  }
  const expectedCrc = computeCrc8(bytes, ALERT_PACKET_BYTES - 1);
  if (bytes[23] !== expectedCrc) {
    throw new Error('Alert packet CRC mismatch');
  }

  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const header = view.getUint8(0);
  const version = (header >> 4) & 0x0f;
  const msgType = header & 0x0f;
  if (msgType !== MSG_TYPE_ALERT) {
    throw new Error(`Unexpected msgType ${msgType} for alert packet`);
  }

  const ackMask = ((view.getUint8(20) << 16) | (view.getUint8(21) << 8) | view.getUint8(22)) >>> 0;

  return {
    version,
    msgType,
    senderId: view.getUint16(1, false),
    seq: view.getUint16(3, false),
    alertCode: view.getUint8(5),
    targetResponderId: view.getUint16(6, false),
    leaderId: view.getUint16(8, false),
    lat: view.getInt32(10, false) / 1e7,
    lon: view.getInt32(14, false) / 1e7,
    elev: view.getInt16(18, false),
    ackMask,
  };
}

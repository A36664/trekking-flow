import 'dart:typed_data';
import '../geo/geo_models.dart';

class PositionPacket {
  const PositionPacket({
    this.version = PacketCodec.packetVersion,
    this.msgType = PacketCodec.msgTypePosition,
    required this.memberId,
    required this.seq,
    required this.lat,
    required this.lon,
    required this.elev,
    required this.batteryPct,
    required this.role,
    this.isIdle = false,
    this.gpsValid = true,
    this.ageSec = 0,
  });

  final int version;
  final int msgType;
  final int memberId;
  final int seq;
  final double lat;
  final double lon;
  final int elev;
  final int batteryPct;
  final MemberRole role;
  final bool isIdle;
  final bool gpsValid;
  final int ageSec;
}

class AlertPacket {
  const AlertPacket({
    this.version = PacketCodec.packetVersion,
    this.msgType = PacketCodec.msgTypeAlert,
    required this.senderId,
    required this.seq,
    required this.alertCode,
    this.targetResponderId = 0,
    this.leaderId = 1,
    required this.lat,
    required this.lon,
    required this.elev,
    this.ackMask = 0,
  });

  final int version;
  final int msgType;
  final int senderId;
  final int seq;
  final int alertCode;
  final int targetResponderId;
  final int leaderId;
  final double lat;
  final double lon;
  final int elev;
  final int ackMask;
}

/// Binary 20-byte position & 24-byte alert codec compatible byte-for-byte with JS `packet-codec.js`.
class PacketCodec {
  static const int packetVersion = 1;
  static const int msgTypePosition = 0x01;
  static const int msgTypeAlert = 0x02;

  static const int positionPacketBytes = 20;
  static const int alertPacketBytes = 24;

  static int computeCrc8(Uint8List bytes, int length) {
    var crc = 0x00;
    for (var i = 0; i < length; i++) {
      crc ^= bytes[i];
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) & 0xff : (crc << 1) & 0xff;
      }
    }
    return crc;
  }

  static Uint8List encodePositionPacket(PositionPacket p) {
    final bytes = Uint8List(positionPacketBytes);
    final bd = ByteData.sublistView(bytes);

    final flags = (p.role.code & 0x03) |
        ((p.isIdle ? 1 : 0) << 2) |
        ((p.gpsValid ? 1 : 0) << 3);

    bd.setUint8(0, ((packetVersion & 0x0f) << 4) | (msgTypePosition & 0x0f));
    bd.setUint16(1, p.memberId & 0xffff, Endian.big);
    bd.setUint16(3, p.seq & 0xffff, Endian.big);
    bd.setInt32(5, (p.lat * 1e7).round(), Endian.big);
    bd.setInt32(9, (p.lon * 1e7).round(), Endian.big);
    bd.setInt16(13, p.elev.clamp(-32768, 32767), Endian.big);
    bd.setUint8(15, p.batteryPct.clamp(0, 100));
    bd.setUint8(16, flags);
    bd.setUint16(17, p.ageSec.clamp(0, 65535), Endian.big);
    bd.setUint8(19, computeCrc8(bytes, positionPacketBytes - 1));

    return bytes;
  }

  static PositionPacket decodePositionPacket(Uint8List bytes) {
    if (bytes.length != positionPacketBytes) {
      throw FormatException('Expected $positionPacketBytes-byte position packet');
    }
    final expectedCrc = computeCrc8(bytes, positionPacketBytes - 1);
    if (bytes[19] != expectedCrc) {
      throw const FormatException('Position packet CRC mismatch');
    }

    final bd = ByteData.sublistView(bytes);
    final header = bd.getUint8(0);
    final version = (header >> 4) & 0x0f;
    final msgType = header & 0x0f;
    if (msgType != msgTypePosition) {
      throw FormatException('Unexpected msgType $msgType for position packet');
    }

    final flags = bd.getUint8(16);
    return PositionPacket(
      version: version,
      msgType: msgType,
      memberId: bd.getUint16(1, Endian.big),
      seq: bd.getUint16(3, Endian.big),
      lat: bd.getInt32(5, Endian.big) / 1e7,
      lon: bd.getInt32(9, Endian.big) / 1e7,
      elev: bd.getInt16(13, Endian.big),
      batteryPct: bd.getUint8(15),
      role: MemberRole.fromCode(flags & 0x03),
      isIdle: ((flags >> 2) & 0x01) == 1,
      gpsValid: ((flags >> 3) & 0x01) == 1,
      ageSec: bd.getUint16(17, Endian.big),
    );
  }

  static int setAckBit(int mask, int memberId) {
    if (memberId < 1 || memberId > 24) return mask;
    return (mask | (1 << (memberId - 1))) & 0xffffff;
  }

  static bool hasAckBit(int mask, int memberId) {
    if (memberId < 1 || memberId > 24) return false;
    return ((mask >> (memberId - 1)) & 1) == 1;
  }

  static Uint8List encodeAlertPacket(AlertPacket a) {
    final bytes = Uint8List(alertPacketBytes);
    final bd = ByteData.sublistView(bytes);
    final mask = a.ackMask & 0xffffff;

    bd.setUint8(0, ((packetVersion & 0x0f) << 4) | (msgTypeAlert & 0x0f));
    bd.setUint16(1, a.senderId & 0xffff, Endian.big);
    bd.setUint16(3, a.seq & 0xffff, Endian.big);
    bd.setUint8(5, a.alertCode & 0xff);
    bd.setUint16(6, a.targetResponderId & 0xffff, Endian.big);
    bd.setUint16(8, a.leaderId & 0xffff, Endian.big);
    bd.setInt32(10, (a.lat * 1e7).round(), Endian.big);
    bd.setInt32(14, (a.lon * 1e7).round(), Endian.big);
    bd.setInt16(18, a.elev.clamp(-32768, 32767), Endian.big);
    bd.setUint8(20, (mask >> 16) & 0xff);
    bd.setUint8(21, (mask >> 8) & 0xff);
    bd.setUint8(22, mask & 0xff);
    bd.setUint8(23, computeCrc8(bytes, alertPacketBytes - 1));

    return bytes;
  }

  static AlertPacket decodeAlertPacket(Uint8List bytes) {
    if (bytes.length != alertPacketBytes) {
      throw FormatException('Expected $alertPacketBytes-byte alert packet');
    }
    final expectedCrc = computeCrc8(bytes, alertPacketBytes - 1);
    if (bytes[23] != expectedCrc) {
      throw const FormatException('Alert packet CRC mismatch');
    }

    final bd = ByteData.sublistView(bytes);
    final header = bd.getUint8(0);
    final version = (header >> 4) & 0x0f;
    final msgType = header & 0x0f;
    if (msgType != msgTypeAlert) {
      throw FormatException('Unexpected msgType $msgType for alert packet');
    }

    final ackMask =
        (bd.getUint8(20) << 16) | (bd.getUint8(21) << 8) | bd.getUint8(22);

    return AlertPacket(
      version: version,
      msgType: msgType,
      senderId: bd.getUint16(1, Endian.big),
      seq: bd.getUint16(3, Endian.big),
      alertCode: bd.getUint8(5),
      targetResponderId: bd.getUint16(6, Endian.big),
      leaderId: bd.getUint16(8, Endian.big),
      lat: bd.getInt32(10, Endian.big) / 1e7,
      lon: bd.getInt32(14, Endian.big) / 1e7,
      elev: bd.getInt16(18, Endian.big),
      ackMask: ackMask,
    );
  }

  static String toHex(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
  }
}

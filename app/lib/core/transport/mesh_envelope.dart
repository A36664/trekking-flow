import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'packet_codec.dart';

class OpenedMeshFrame {
  const OpenedMeshFrame({
    required this.hopsRemaining,
    required this.rawPayload,
    this.positionPacket,
    this.alertPacket,
  });

  final int hopsRemaining;
  final Uint8List rawPayload;
  final PositionPacket? positionPacket;
  final AlertPacket? alertPacket;
}

class RelayProcessResult {
  const RelayProcessResult({
    required this.accepted,
    this.opened,
    this.relayFrame,
  });

  final bool accepted;
  final OpenedMeshFrame? opened;
  final Uint8List? relayFrame;
}

/// Seals 20B Position & 24B Alert packets into compact 23B / 27B frames that fit
/// inside a single legacy 31-byte BLE Manufacturer Data packet and over Meshtastic PRIVATE_APP.
class MeshEnvelope {
  static const int manufacturerId = 0xCAFE;
  static const int headerBytes = 3; // tripTag (2B) + hopMeta (1B)
  static const int maxPositionFrameBytes = headerBytes + PacketCodec.positionPacketBytes; // 23B
  static const int maxAlertFrameBytes = headerBytes + PacketCodec.alertPacketBytes; // 27B

  static Uint8List hexToBytes(String hex) {
    final cleaned = hex.trim();
    if (cleaned.length.isOdd) return Uint8List(0);
    final out = Uint8List(cleaned.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.tryParse(cleaned.substring(i * 2, i * 2 + 2), radix: 16) ?? 0;
    }
    return out;
  }

  static Uint8List computeTripTag(String tripCode, String meshPskHex) {
    final psk = hexToBytes(meshPskHex);
    final input = <int>[...utf8.encode(tripCode), ...psk];
    final digest = sha256.convert(input).bytes;
    return Uint8List.fromList([digest[0], digest[1]]);
  }

  static Uint8List _deriveStreamMask(Uint8List psk, Uint8List tripTag, Uint8List nonce5) {
    final digest = sha256.convert(<int>[...psk, ...tripTag, ...nonce5]).bytes;
    return Uint8List.fromList(digest);
  }

  /// Obfuscates bytes [5..len-1] using a per-packet stream derived from PSK + header[0..4],
  /// leaving [0..4] (versionType + memberId + seq) visible for nonce derivation.
  static Uint8List sealFrame({
    required String tripCode,
    required String meshPskHex,
    required Uint8List payload,
    int hopsRemaining = 3,
  }) {
    if (payload.length != PacketCodec.positionPacketBytes &&
        payload.length != PacketCodec.alertPacketBytes) {
      throw ArgumentError('Unsupported payload length ${payload.length}');
    }

    final tripTag = computeTripTag(tripCode, meshPskHex);
    final psk = hexToBytes(meshPskHex);
    final mask = _deriveStreamMask(psk, tripTag, Uint8List.sublistView(payload, 0, 5));

    final out = Uint8List(headerBytes + payload.length);
    out[0] = tripTag[0];
    out[1] = tripTag[1];
    out[2] = hopsRemaining.clamp(0, 15);

    // Copy unmasked 5-byte prefix (version/type, senderId, seq)
    for (var i = 0; i < 5; i++) {
      out[headerBytes + i] = payload[i];
    }
    // XOR-seal coordinates, battery, alert payload, and CRC-8
    for (var i = 5; i < payload.length; i++) {
      out[headerBytes + i] = payload[i] ^ mask[i % mask.length];
    }
    return out;
  }

  static OpenedMeshFrame openFrame({
    required String tripCode,
    required String meshPskHex,
    required Uint8List frame,
  }) {
    if (frame.length != maxPositionFrameBytes && frame.length != maxAlertFrameBytes) {
      throw FormatException('Invalid mesh frame length ${frame.length}');
    }

    final expectedTag = computeTripTag(tripCode, meshPskHex);
    if (frame[0] != expectedTag[0] || frame[1] != expectedTag[1]) {
      throw const FormatException('Trip tag mismatch');
    }

    final hopsRemaining = frame[2] & 0x0f;
    final payloadLen = frame.length - headerBytes;
    final payload = Uint8List(payloadLen);
    for (var i = 0; i < 5; i++) {
      payload[i] = frame[headerBytes + i];
    }

    final psk = hexToBytes(meshPskHex);
    final mask = _deriveStreamMask(psk, expectedTag, Uint8List.sublistView(payload, 0, 5));
    for (var i = 5; i < payloadLen; i++) {
      payload[i] = frame[headerBytes + i] ^ mask[i % mask.length];
    }

    final msgType = payload[0] & 0x0f;
    if (msgType == PacketCodec.msgTypePosition && payloadLen == PacketCodec.positionPacketBytes) {
      final pos = PacketCodec.decodePositionPacket(payload);
      return OpenedMeshFrame(
        hopsRemaining: hopsRemaining,
        rawPayload: payload,
        positionPacket: pos,
      );
    }
    if (msgType == PacketCodec.msgTypeAlert && payloadLen == PacketCodec.alertPacketBytes) {
      final alert = PacketCodec.decodeAlertPacket(payload);
      return OpenedMeshFrame(
        hopsRemaining: hopsRemaining,
        rawPayload: payload,
        alertPacket: alert,
      );
    }
    throw FormatException('Unknown packet type $msgType / length $payloadLen');
  }
}

/// Deduplicates flooded mesh packets by (msgType, senderId, seq) and prepares
/// decremented multi-hop relay frames.
class MeshRelayEngine {
  MeshRelayEngine({
    this.maxSeenEntries = 256,
    this.dedupTtlMs = 180000,
  });

  final int maxSeenEntries;
  final int dedupTtlMs;
  final Map<String, int> _seenAtMs = {};

  void clear() => _seenAtMs.clear();

  void markSeen(int msgType, int senderId, int seq, [int? nowMs]) {
    _markSeenIfNew('$msgType:$senderId:$seq', nowMs ?? DateTime.now().millisecondsSinceEpoch);
  }

  bool _markSeenIfNew(String key, int nowMs) {
    _seenAtMs.removeWhere((_, ts) => nowMs - ts > dedupTtlMs);
    if (_seenAtMs.containsKey(key)) return false;

    if (_seenAtMs.length >= maxSeenEntries) {
      final oldestKey = _seenAtMs.keys.first;
      _seenAtMs.remove(oldestKey);
    }
    _seenAtMs[key] = nowMs;
    return true;
  }

  RelayProcessResult processIncoming({
    required String tripCode,
    required String meshPskHex,
    required int selfMemberId,
    required Uint8List frame,
    int? nowMs,
  }) {
    final currentMs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final OpenedMeshFrame opened;
    try {
      opened = MeshEnvelope.openFrame(
        tripCode: tripCode,
        meshPskHex: meshPskHex,
        frame: frame,
      );
    } catch (_) {
      return const RelayProcessResult(accepted: false);
    }

    final int senderId;
    final int seq;
    final int msgType;
    if (opened.positionPacket != null) {
      senderId = opened.positionPacket!.memberId;
      seq = opened.positionPacket!.seq;
      msgType = PacketCodec.msgTypePosition;
    } else if (opened.alertPacket != null) {
      senderId = opened.alertPacket!.senderId;
      seq = opened.alertPacket!.seq;
      msgType = PacketCodec.msgTypeAlert;
    } else {
      return const RelayProcessResult(accepted: false);
    }

    final dedupKey = '$msgType:$senderId:$seq';
    if (!_markSeenIfNew(dedupKey, currentMs)) {
      return const RelayProcessResult(accepted: false);
    }

    Uint8List? relayFrame;
    if (opened.hopsRemaining > 0 && senderId != selfMemberId) {
      relayFrame = Uint8List.fromList(frame);
      relayFrame[2] = (opened.hopsRemaining - 1) & 0x0f;
    }

    return RelayProcessResult(
      accepted: true,
      opened: opened,
      relayFrame: relayFrame,
    );
  }
}

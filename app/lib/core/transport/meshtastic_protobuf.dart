import 'dart:typed_data';

class MeshtasticPortNum {
  static const int textMessageApp = 1;
  static const int positionApp = 3;
  static const int privateApp = 256;
}

class MeshtasticDecodedData {
  const MeshtasticDecodedData({
    required this.portNum,
    required this.payload,
  });

  final int portNum;
  final Uint8List payload;
}

class MeshtasticMeshPacket {
  const MeshtasticMeshPacket({
    required this.fromNode,
    required this.toNode,
    required this.channel,
    required this.id,
    required this.hopLimit,
    this.decoded,
    this.rxTime,
  });

  final int fromNode;
  final int toNode;
  final int channel;
  final int id;
  final int hopLimit;
  final MeshtasticDecodedData? decoded;
  final int? rxTime;
}

class MeshtasticFromRadio {
  const MeshtasticFromRadio({
    this.id = 0,
    this.packet,
    this.myNodeNum,
    this.configCompleteId,
  });

  final int id;
  final MeshtasticMeshPacket? packet;
  final int? myNodeNum;
  final int? configCompleteId;
}

class MeshtasticPositionReading {
  const MeshtasticPositionReading({
    required this.lat,
    required this.lon,
    required this.elev,
  });

  final double lat;
  final double lon;
  final int elev;
}

/// Minimal, zero-codegen Protobuf codec matching official `meshtastic/mesh.proto`.
class MeshtasticProtobuf {
  static void _writeVarint(BytesBuilder out, int value) {
    var v = value & 0xffffffffffffffff;
    while ((v & ~0x7f) != 0) {
      out.addByte((v & 0x7f) | 0x80);
      v = (v >> 7) & 0x01ffffffffffffff;
    }
    out.addByte(v & 0x7f);
  }

  static void _writeKey(BytesBuilder out, int fieldNumber, int wireType) {
    _writeVarint(out, (fieldNumber << 3) | (wireType & 0x07));
  }

  static void _writeFixed32(BytesBuilder out, int value) {
    final bd = ByteData(4)..setUint32(0, value & 0xffffffff, Endian.little);
    out.add(bd.buffer.asUint8List());
  }

  static void _writeBytesField(BytesBuilder out, int fieldNumber, Uint8List data) {
    _writeKey(out, fieldNumber, 2);
    _writeVarint(out, data.length);
    out.add(data);
  }

  static (int value, int nextOffset) _readVarint(Uint8List bytes, int offset) {
    var result = 0;
    var shift = 0;
    var pos = offset;
    while (pos < bytes.length) {
      final b = bytes[pos++];
      result |= (b & 0x7f) << shift;
      if ((b & 0x80) == 0) {
        return (result, pos);
      }
      shift += 7;
      if (shift >= 64) throw const FormatException('Protobuf varint overflow');
    }
    throw const FormatException('Truncated protobuf varint');
  }

  static int _readFixed32(Uint8List bytes, int offset) {
    if (offset + 4 > bytes.length) throw const FormatException('Truncated fixed32');
    return ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);
  }

  static int _readSFixed32(Uint8List bytes, int offset) {
    if (offset + 4 > bytes.length) throw const FormatException('Truncated sfixed32');
    return ByteData.sublistView(bytes, offset, offset + 4).getInt32(0, Endian.little);
  }

  static int _skipField(Uint8List bytes, int offset, int wireType) {
    switch (wireType) {
      case 0:
        final (_, next) = _readVarint(bytes, offset);
        return next;
      case 1:
        return offset + 8;
      case 2:
        final (len, next) = _readVarint(bytes, offset);
        return next + len;
      case 5:
        return offset + 4;
      default:
        throw FormatException('Unsupported protobuf wireType $wireType');
    }
  }

  /// ToRadio { want_config_id = 3 }
  static Uint8List encodeToRadioWantConfig(int configId) {
    final out = BytesBuilder(copy: false);
    _writeKey(out, 3, 0);
    _writeVarint(out, configId);
    return out.toBytes();
  }

  /// ToRadio { packet (1) -> MeshPacket { to(2), channel(3), decoded(4), id(6), hop_limit(9), want_ack(10) } }
  static Uint8List encodeToRadioPacket({
    required Uint8List payload,
    int portNum = MeshtasticPortNum.privateApp,
    int toNode = 0xffffffff,
    int channel = 0,
    int packetId = 1,
    int hopLimit = 3,
    bool wantAck = false,
  }) {
    final dataMsg = BytesBuilder(copy: false);
    _writeKey(dataMsg, 1, 0);
    _writeVarint(dataMsg, portNum);
    _writeBytesField(dataMsg, 2, payload);

    final packetMsg = BytesBuilder(copy: false);
    _writeKey(packetMsg, 2, 5);
    _writeFixed32(packetMsg, toNode);
    if (channel > 0) {
      _writeKey(packetMsg, 3, 0);
      _writeVarint(packetMsg, channel);
    }
    _writeBytesField(packetMsg, 4, dataMsg.toBytes());
    if (packetId != 0) {
      _writeKey(packetMsg, 6, 5);
      _writeFixed32(packetMsg, packetId);
    }
    _writeKey(packetMsg, 9, 0);
    _writeVarint(packetMsg, hopLimit);
    if (wantAck) {
      _writeKey(packetMsg, 10, 0);
      _writeVarint(packetMsg, 1);
    }

    final toRadio = BytesBuilder(copy: false);
    _writeBytesField(toRadio, 1, packetMsg.toBytes());
    return toRadio.toBytes();
  }

  static MeshtasticDecodedData _decodeData(Uint8List bytes) {
    var portNum = 0;
    var payload = Uint8List(0);
    var pos = 0;
    while (pos < bytes.length) {
      final (tag, next) = _readVarint(bytes, pos);
      pos = next;
      final field = tag >> 3;
      final wire = tag & 0x07;
      if (field == 1 && wire == 0) {
        final (v, n) = _readVarint(bytes, pos);
        portNum = v;
        pos = n;
      } else if (field == 2 && wire == 2) {
        final (len, n) = _readVarint(bytes, pos);
        payload = Uint8List.sublistView(bytes, n, n + len);
        pos = n + len;
      } else {
        pos = _skipField(bytes, pos, wire);
      }
    }
    return MeshtasticDecodedData(portNum: portNum, payload: payload);
  }

  static MeshtasticMeshPacket _decodeMeshPacket(Uint8List bytes) {
    var fromNode = 0;
    var toNode = 0xffffffff;
    var channel = 0;
    var id = 0;
    var hopLimit = 0;
    int? rxTime;
    MeshtasticDecodedData? decoded;

    var pos = 0;
    while (pos < bytes.length) {
      final (tag, next) = _readVarint(bytes, pos);
      pos = next;
      final field = tag >> 3;
      final wire = tag & 0x07;

      if (field == 1 && wire == 5) {
        fromNode = _readFixed32(bytes, pos);
        pos += 4;
      } else if (field == 2 && wire == 5) {
        toNode = _readFixed32(bytes, pos);
        pos += 4;
      } else if (field == 3 && wire == 0) {
        final (v, n) = _readVarint(bytes, pos);
        channel = v;
        pos = n;
      } else if (field == 4 && wire == 2) {
        final (len, n) = _readVarint(bytes, pos);
        decoded = _decodeData(Uint8List.sublistView(bytes, n, n + len));
        pos = n + len;
      } else if (field == 6 && wire == 5) {
        id = _readFixed32(bytes, pos);
        pos += 4;
      } else if (field == 7 && wire == 5) {
        rxTime = _readFixed32(bytes, pos);
        pos += 4;
      } else if (field == 9 && wire == 0) {
        final (v, n) = _readVarint(bytes, pos);
        hopLimit = v;
        pos = n;
      } else {
        pos = _skipField(bytes, pos, wire);
      }
    }

    return MeshtasticMeshPacket(
      fromNode: fromNode,
      toNode: toNode,
      channel: channel,
      id: id,
      hopLimit: hopLimit,
      decoded: decoded,
      rxTime: rxTime,
    );
  }

  static MeshtasticFromRadio decodeFromRadio(Uint8List bytes) {
    var id = 0;
    MeshtasticMeshPacket? packet;
    int? myNodeNum;
    int? configCompleteId;

    var pos = 0;
    while (pos < bytes.length) {
      final (tag, next) = _readVarint(bytes, pos);
      pos = next;
      final field = tag >> 3;
      final wire = tag & 0x07;

      if (field == 1 && wire == 0) {
        final (v, n) = _readVarint(bytes, pos);
        id = v;
        pos = n;
      } else if (field == 2 && wire == 2) {
        final (len, n) = _readVarint(bytes, pos);
        packet = _decodeMeshPacket(Uint8List.sublistView(bytes, n, n + len));
        pos = n + len;
      } else if (field == 3 && wire == 2) {
        final (len, n) = _readVarint(bytes, pos);
        final sub = Uint8List.sublistView(bytes, n, n + len);
        var sp = 0;
        while (sp < sub.length) {
          final (st, sn) = _readVarint(sub, sp);
          sp = sn;
          if ((st >> 3) == 1 && (st & 0x07) == 0) {
            final (mn, end) = _readVarint(sub, sp);
            myNodeNum = mn;
            sp = end;
          } else {
            sp = _skipField(sub, sp, st & 0x07);
          }
        }
        pos = n + len;
      } else if (field == 7 && wire == 0) {
        final (v, n) = _readVarint(bytes, pos);
        configCompleteId = v;
        pos = n;
      } else {
        pos = _skipField(bytes, pos, wire);
      }
    }

    return MeshtasticFromRadio(
      id: id,
      packet: packet,
      myNodeNum: myNodeNum,
      configCompleteId: configCompleteId,
    );
  }

  /// Helper to wrap a MeshPacket into a FromRadio envelope (used for testing & loopback).
  static Uint8List encodeFromRadioPacket({
    required int id,
    required int fromNode,
    required Uint8List payload,
    int portNum = MeshtasticPortNum.privateApp,
    int toNode = 0xffffffff,
    int hopLimit = 3,
  }) {
    final dataMsg = BytesBuilder(copy: false);
    _writeKey(dataMsg, 1, 0);
    _writeVarint(dataMsg, portNum);
    _writeBytesField(dataMsg, 2, payload);

    final packetMsg = BytesBuilder(copy: false);
    _writeKey(packetMsg, 1, 5);
    _writeFixed32(packetMsg, fromNode);
    _writeKey(packetMsg, 2, 5);
    _writeFixed32(packetMsg, toNode);
    _writeBytesField(packetMsg, 4, dataMsg.toBytes());
    _writeKey(packetMsg, 9, 0);
    _writeVarint(packetMsg, hopLimit);

    final fromRadio = BytesBuilder(copy: false);
    _writeKey(fromRadio, 1, 0);
    _writeVarint(fromRadio, id);
    _writeBytesField(fromRadio, 2, packetMsg.toBytes());
    return fromRadio.toBytes();
  }

  /// Encodes/decodes Meshtastic native `Position` (lat_i=1, lon_i=2, alt=3) so
  /// standalone hardware GPS nodes without a phone also appear on the trail map.
  static Uint8List encodeMeshtasticPosition(MeshtasticPositionReading pos) {
    final out = BytesBuilder(copy: false);
    final bdLat = ByteData(4)..setInt32(0, (pos.lat * 1e7).round(), Endian.little);
    final bdLon = ByteData(4)..setInt32(0, (pos.lon * 1e7).round(), Endian.little);
    _writeKey(out, 1, 5);
    out.add(bdLat.buffer.asUint8List());
    _writeKey(out, 2, 5);
    out.add(bdLon.buffer.asUint8List());
    _writeKey(out, 3, 0);
    _writeVarint(out, pos.elev.toSigned(32) & 0xffffffff);
    return out.toBytes();
  }

  static MeshtasticPositionReading? decodeMeshtasticPosition(Uint8List bytes) {
    int? latI;
    int? lonI;
    var elev = 0;

    var pos = 0;
    while (pos < bytes.length) {
      final (tag, next) = _readVarint(bytes, pos);
      pos = next;
      final field = tag >> 3;
      final wire = tag & 0x07;

      if (field == 1 && wire == 5) {
        latI = _readSFixed32(bytes, pos);
        pos += 4;
      } else if (field == 2 && wire == 5) {
        lonI = _readSFixed32(bytes, pos);
        pos += 4;
      } else if (field == 3 && wire == 0) {
        final (v, n) = _readVarint(bytes, pos);
        elev = v.toSigned(32);
        pos = n;
      } else {
        pos = _skipField(bytes, pos, wire);
      }
    }

    if (latI == null || lonI == null) return null;
    return MeshtasticPositionReading(
      lat: latI / 1e7,
      lon: lonI / 1e7,
      elev: elev,
    );
  }
}

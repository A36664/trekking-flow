import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import '../geo/geo_engine.dart';
import '../geo/geo_models.dart';
import 'mesh_envelope.dart';
import 'mesh_transport.dart';
import 'meshtastic_protobuf.dart';
import 'packet_codec.dart';

class MeshtasticUuid {
  static final Guid service = Guid('6ba1b218-15a8-461f-9fa8-5dcae273eafd');
  static final Guid toRadio = Guid('f75c76d2-129e-4dad-a1dd-7866124401e7');
  static final Guid fromRadio = Guid('2c55e69e-4993-11ed-b878-0242ac120002');
  static final Guid fromNum = Guid('ed9da18c-a800-4f66-a670-aa7547e34453');
}

class MeshtasticDeviceSummary {
  const MeshtasticDeviceSummary({
    required this.id,
    required this.name,
    required this.rssi,
  });

  final String id;
  final String name;
  final int rssi;
}

abstract class MeshtasticBleLink {
  Stream<Uint8List> get fromRadioPackets;
  bool get isConnected;
  String? get connectedDeviceName;

  Future<List<MeshtasticDeviceSummary>> scanNodes({Duration timeout});
  Future<void> connect(String deviceId);
  Future<void> disconnect();
  Future<void> writeToRadio(Uint8List bytes);
}

/// Real BLE GATT client talking to Meshtastic LoRa hardware (T1000-E, Heltec V3, T-Echo).
class FlutterBluePlusMeshtasticLink implements MeshtasticBleLink {
  final _rxCtrl = StreamController<Uint8List>.broadcast();
  BluetoothDevice? _device;
  BluetoothCharacteristic? _toRadioChar;
  BluetoothCharacteristic? _fromRadioChar;
  BluetoothCharacteristic? _fromNumChar;
  StreamSubscription<List<int>>? _fromNumSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  bool _connected = false;
  bool _draining = false;

  @override
  Stream<Uint8List> get fromRadioPackets => _rxCtrl.stream;

  @override
  bool get isConnected => _connected;

  @override
  String? get connectedDeviceName => _device?.platformName;

  @override
  Future<List<MeshtasticDeviceSummary>> scanNodes({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final found = <String, MeshtasticDeviceSummary>{};
    final sub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        final name = r.device.platformName.isNotEmpty
            ? r.device.platformName
            : (r.advertisementData.advName.isNotEmpty
                ? r.advertisementData.advName
                : 'Meshtastic ${r.device.remoteId.str}');
        found[r.device.remoteId.str] = MeshtasticDeviceSummary(
          id: r.device.remoteId.str,
          name: name,
          rssi: r.rssi,
        );
      }
    });

    try {
      await FlutterBluePlus.startScan(
        withServices: [MeshtasticUuid.service],
        timeout: timeout,
      );
      await Future<void>.delayed(timeout + const Duration(milliseconds: 200));
    } finally {
      await sub.cancel();
    }
    return found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
  }

  @override
  Future<void> connect(String deviceId) async {
    await disconnect();
    final device = BluetoothDevice.fromId(deviceId);
    _device = device;

    await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 15));
    _connected = true;

    _connSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) {
        _connected = false;
      }
    });

    final services = await device.discoverServices();
    final meshSvc = services.firstWhere(
      (s) => s.serviceUuid == MeshtasticUuid.service,
      orElse: () => throw StateError('Meshtastic BLE service not found on device'),
    );

    for (final c in meshSvc.characteristics) {
      if (c.characteristicUuid == MeshtasticUuid.toRadio) _toRadioChar = c;
      if (c.characteristicUuid == MeshtasticUuid.fromRadio) _fromRadioChar = c;
      if (c.characteristicUuid == MeshtasticUuid.fromNum) _fromNumChar = c;
    }

    if (_toRadioChar == null || _fromRadioChar == null) {
      throw StateError('Meshtastic ToRadio/FromRadio characteristics missing');
    }

    if (_fromNumChar != null) {
      await _fromNumChar!.setNotifyValue(true);
      _fromNumSub = _fromNumChar!.onValueReceived.listen((_) => unawaited(_drainFromRadio()));
    }

    // Request NodeDB & config sync per Meshtastic BLE protocol
    await writeToRadio(MeshtasticProtobuf.encodeToRadioWantConfig(69420));
    await _drainFromRadio();
  }

  Future<void> _drainFromRadio() async {
    if (_draining || !_connected || _fromRadioChar == null) return;
    _draining = true;
    try {
      while (_connected) {
        final raw = await _fromRadioChar!.read();
        if (raw.isEmpty) break;
        if (!_rxCtrl.isClosed) _rxCtrl.add(Uint8List.fromList(raw));
      }
    } catch (_) {
    } finally {
      _draining = false;
    }
  }

  @override
  Future<void> writeToRadio(Uint8List bytes) async {
    final c = _toRadioChar;
    if (c == null || !_connected) {
      throw StateError('Not connected to Meshtastic LoRa device');
    }
    await c.write(bytes, withoutResponse: c.properties.writeWithoutResponse);
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _fromNumSub?.cancel();
    await _connSub?.cancel();
    _fromNumSub = null;
    _connSub = null;
    try {
      await _device?.disconnect();
    } catch (_) {}
    _device = null;
    _toRadioChar = null;
    _fromRadioChar = null;
    _fromNumChar = null;
  }

  Future<void> dispose() async {
    await disconnect();
    await _rxCtrl.close();
  }
}

/// Meshtastic LoRa Mesh transport implementing Trekking Flow's [MeshTransport].
/// Sends encrypted 23B/27B frames over Meshtastic PRIVATE_APP (portnum 256),
/// and also maps standalone hardware POSITION_APP (portnum 3) trackers onto the map.
class MeshtasticTransport implements MeshTransport {
  MeshtasticTransport({MeshtasticBleLink? link})
      : _link = link ?? FlutterBluePlusMeshtasticLink();

  final MeshtasticBleLink _link;
  final _relayEngine = MeshRelayEngine();
  final _membersCtrl = StreamController<List<MemberState>>.broadcast();
  final _alertCtrl = StreamController<ActiveAlertState?>.broadcast();
  final _logCtrl = StreamController<PacketLogItem>.broadcast();

  final Map<int, MemberState> _members = {};
  StreamSubscription<Uint8List>? _rxSub;
  TrekSession? _session;
  ActiveAlertState? _activeAlert;
  int _seq = 1;
  int _startEpochMs = 0;

  MeshtasticBleLink get link => _link;

  @override
  Stream<List<MemberState>> get membersStream => _membersCtrl.stream;

  @override
  Stream<ActiveAlertState?> get activeAlertStream => _alertCtrl.stream;

  @override
  Stream<PacketLogItem> get packetLogStream => _logCtrl.stream;

  @override
  List<MemberState> get currentMembers =>
      _members.values.toList()..sort((a, b) => a.id.compareTo(b.id));

  @override
  ActiveAlertState? get currentAlert => _activeAlert;

  Future<List<MeshtasticDeviceSummary>> scanNodes() => _link.scanNodes();

  Future<void> connectNode(String deviceId) => _link.connect(deviceId);

  @override
  Future<void> start(TrekSession session) async {
    await stop();
    _session = session;
    _startEpochMs = DateTime.now().millisecondsSinceEpoch;
    _relayEngine.clear();
    _rxSub = _link.fromRadioPackets.listen(_onFromRadioBytes, onError: (_) {});
  }

  @override
  Future<void> stop() async {
    await _rxSub?.cancel();
    _rxSub = null;
  }

  Future<void> dispose() async {
    await stop();
    await _link.disconnect();
    await _membersCtrl.close();
    await _alertCtrl.close();
    await _logCtrl.close();
  }

  @override
  Future<void> broadcastPosition(PositionPacket packet) async {
    final session = _session;
    if (session == null) throw StateError('MeshtasticTransport not started');

    final raw = PacketCodec.encodePositionPacket(packet);
    final frame = MeshEnvelope.sealFrame(
      tripCode: session.tripCode,
      meshPskHex: session.meshPskHex,
      payload: raw,
      hopsRemaining: 3,
    );

    final toRadio = MeshtasticProtobuf.encodeToRadioPacket(
      payload: frame,
      portNum: MeshtasticPortNum.privateApp,
      packetId: _seq++,
      hopLimit: 3,
    );

    await _link.writeToRadio(toRadio);
    _logCtrl.add(PacketLogItem(
      elapsedSec: ((DateTime.now().millisecondsSinceEpoch - _startEpochMs) / 1000).round(),
      type: 'LORA_POS_${toRadio.length}B',
      fromLabel: '#${packet.memberId}',
      byteCount: toRadio.length,
      hex: PacketCodec.toHex(toRadio),
    ));
  }

  @override
  Future<void> broadcastAlert(AlertPacket packet) async {
    final session = _session;
    if (session == null) throw StateError('MeshtasticTransport not started');

    final raw = PacketCodec.encodeAlertPacket(packet);
    final frame = MeshEnvelope.sealFrame(
      tripCode: session.tripCode,
      meshPskHex: session.meshPskHex,
      payload: raw,
      hopsRemaining: 5,
    );

    final toRadio = MeshtasticProtobuf.encodeToRadioPacket(
      payload: frame,
      portNum: MeshtasticPortNum.privateApp,
      packetId: _seq++,
      hopLimit: 5,
      wantAck: true,
    );

    await _link.writeToRadio(toRadio);
    _logCtrl.add(PacketLogItem(
      elapsedSec: ((DateTime.now().millisecondsSinceEpoch - _startEpochMs) / 1000).round(),
      type: 'LORA_ALT_${toRadio.length}B',
      fromLabel: '#${packet.senderId}',
      byteCount: toRadio.length,
      hex: PacketCodec.toHex(toRadio),
    ));
  }

  /// Sends a short audible buzzer/text ping (with BEL char 0x07) to wake a hardware node.
  Future<void> pingBuzzer({required String text, int targetNode = 0xffffffff}) async {
    final bytes = Uint8List.fromList(<int>[0x07, ...utf8.encode(text)]);
    final toRadio = MeshtasticProtobuf.encodeToRadioPacket(
      payload: bytes,
      portNum: MeshtasticPortNum.textMessageApp,
      toNode: targetNode,
      packetId: _seq++,
      hopLimit: 5,
    );
    await _link.writeToRadio(toRadio);
  }

  void _onFromRadioBytes(Uint8List bytes) {
    final session = _session;
    if (session == null) return;

    final MeshtasticFromRadio msg;
    try {
      msg = MeshtasticProtobuf.decodeFromRadio(bytes);
    } catch (_) {
      return;
    }

    final pkt = msg.packet;
    final decoded = pkt?.decoded;
    if (pkt == null || decoded == null) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (decoded.portNum == MeshtasticPortNum.privateApp) {
      final res = _relayEngine.processIncoming(
        tripCode: session.tripCode,
        meshPskHex: session.meshPskHex,
        selfMemberId: session.selfMemberId,
        frame: decoded.payload,
        nowMs: nowMs,
      );
      if (!res.accepted || res.opened == null) return;

      final opened = res.opened!;
      if (opened.positionPacket != null) {
        final p = opened.positionPacket!;
        final existing = _members[p.memberId];
        _members[p.memberId] = MemberState(
          id: p.memberId,
          name: existing?.name ?? '#${p.memberId}',
          role: p.role,
          lat: p.lat,
          lon: p.lon,
          elev: p.elev,
          batteryPct: p.batteryPct,
          ageSec: p.ageSec,
          idleSec: p.isIdle ? (existing?.idleSec ?? 0) + 15 : 0,
          alertCode: existing?.alertCode ?? AlertCode.none,
          lastSeenMs: nowMs,
        );
        _emitMembers();
      } else if (opened.alertPacket != null) {
        final a = opened.alertPacket!;
        final existingSender = _members[a.senderId];
        _members[a.senderId] = MemberState(
          id: a.senderId,
          name: existingSender?.name ?? '#${a.senderId}',
          role: existingSender?.role ?? MemberRole.mem,
          lat: a.lat,
          lon: a.lon,
          elev: a.elev,
          batteryPct: existingSender?.batteryPct ?? 100,
          ageSec: 0,
          alertCode: a.alertCode,
          lastSeenMs: nowMs,
        );
        _emitMembers();

        final routing = GeoEngine.findNearestResponder(
          a.senderId,
          currentMembers,
          session.track.points,
        );
        final targetId = a.targetResponderId > 0
            ? a.targetResponderId
            : (routing.nearest?.responderId ?? 0);

        _activeAlert = ActiveAlertState(
          packet: a,
          senderName: _members[a.senderId]?.name ?? '#${a.senderId}',
          nearestAck: targetId > 0 && PacketCodec.hasAckBit(a.ackMask, targetId),
          leaderAck: a.leaderId > 0 && PacketCodec.hasAckBit(a.ackMask, a.leaderId),
          routing: routing,
          hex: PacketCodec.toHex(opened.rawPayload),
        );
        _alertCtrl.add(_activeAlert);
      }
    } else if (decoded.portNum == MeshtasticPortNum.positionApp) {
      final pos = MeshtasticProtobuf.decodeMeshtasticPosition(decoded.payload);
      if (pos == null) return;
      final shortId = (pkt.fromNode & 0x7fff) == 0 ? 99 : (pkt.fromNode & 0x7fff);
      final existing = _members[shortId];
      _members[shortId] = MemberState(
        id: shortId,
        name: existing?.name ?? 'LoRa-${(pkt.fromNode & 0xffff).toRadixString(16).toUpperCase()}',
        role: existing?.role ?? MemberRole.mem,
        lat: pos.lat,
        lon: pos.lon,
        elev: pos.elev,
        batteryPct: existing?.batteryPct ?? 100,
        ageSec: 0,
        lastSeenMs: nowMs,
      );
      _emitMembers();
    }
  }

  void _emitMembers() {
    if (!_membersCtrl.isClosed) _membersCtrl.add(currentMembers);
  }
}

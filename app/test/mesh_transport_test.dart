import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trekking_flow/core/app_controller.dart';
import 'package:trekking_flow/core/background/device_telemetry_service.dart';
import 'package:trekking_flow/core/background/trek_foreground_service.dart';
import 'package:trekking_flow/core/geo/geo_models.dart';
import 'package:trekking_flow/core/geo/gpx_parser.dart';
import 'package:trekking_flow/core/identity/device_identity.dart';
import 'package:trekking_flow/core/transport/ble_transport.dart';
import 'package:trekking_flow/core/transport/mesh_envelope.dart';
import 'package:trekking_flow/core/transport/mesh_transport.dart';
import 'package:trekking_flow/core/transport/meshtastic_protobuf.dart';
import 'package:trekking_flow/core/transport/meshtastic_transport.dart';
import 'package:trekking_flow/core/transport/packet_codec.dart';

/// Virtual radio topology connecting phones selectively so multi-hop relay can be tested.
class VirtualBleMeshNetwork {
  final Map<String, VirtualBleRadioAdapter> adapters = {};
  final Map<String, Set<String>> neighbors = {};

  VirtualBleRadioAdapter addNode(String name) {
    final adapter = VirtualBleRadioAdapter(name, this);
    adapters[name] = adapter;
    neighbors.putIfAbsent(name, () => <String>{});
    return adapter;
  }

  void connectBidirectional(String a, String b) {
    neighbors.putIfAbsent(a, () => <String>{}).add(b);
    neighbors.putIfAbsent(b, () => <String>{}).add(a);
  }

  void transmit(String fromNode, Uint8List frame) {
    for (final peer in neighbors[fromNode] ?? const <String>{}) {
      adapters[peer]?.deliver(frame);
    }
  }
}

class VirtualBleRadioAdapter implements BleRadioAdapter {
  VirtualBleRadioAdapter(this.name, this.network);

  final String name;
  final VirtualBleMeshNetwork network;
  final _rxCtrl = StreamController<BleRxFrame>.broadcast();
  final _stateCtrl = StreamController<bool>.broadcast();
  bool scanning = false;
  bool enabled = true;

  /// Simulates out-of-range / lost frames: while true this phone hears nothing.
  bool deaf = false;
  int advertisedFrames = 0;

  @override
  Stream<BleRxFrame> get rxStream => _rxCtrl.stream;

  @override
  Stream<bool> get adapterEnabledStream => _stateCtrl.stream;

  /// Simulates the user toggling Bluetooth in quick settings.
  void setEnabled(bool value) {
    enabled = value;
    if (!value) scanning = false;
    _stateCtrl.add(value);
  }

  void deliver(Uint8List frame) {
    if (scanning && enabled && !deaf && !_rxCtrl.isClosed) {
      _rxCtrl.add(BleRxFrame(frame: Uint8List.fromList(frame), rssi: -68));
    }
  }

  @override
  Future<void> startScan() async {
    if (!enabled) throw PlatformException(code: 'BT_OFF');
    scanning = true;
  }

  @override
  Future<void> stopScan() async {
    scanning = false;
  }

  @override
  Future<void> advertiseFrame(Uint8List frame) async {
    if (!enabled) throw PlatformException(code: 'BT_OFF');
    advertisedFrames++;
    network.transmit(name, frame);
  }

  @override
  Future<void> stopAdvertise() async {}
}

class MockMeshtasticLink implements MeshtasticBleLink {
  final _rxCtrl = StreamController<Uint8List>.broadcast();
  final List<Uint8List> writtenPackets = [];
  bool _connected = false;

  @override
  Stream<Uint8List> get fromRadioPackets => _rxCtrl.stream;

  @override
  bool get isConnected => _connected;

  @override
  String? get connectedDeviceName => _connected ? 'T1000-E-Test' : null;

  @override
  Future<List<MeshtasticDeviceSummary>> scanNodes({
    Duration timeout = const Duration(seconds: 4),
  }) async =>
      const [MeshtasticDeviceSummary(id: 'AA:BB:CC:11:22:33', name: 'T1000-E-Test', rssi: -62)];

  @override
  Future<void> connect(String deviceId) async {
    _connected = true;
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  @override
  Future<void> writeToRadio(Uint8List bytes) async {
    writtenPackets.add(bytes);
  }

  void pushFromRadio(Uint8List bytes) {
    _rxCtrl.add(bytes);
  }

  Future<void> dispose() async {
    await _rxCtrl.close();
  }
}

void main() {
  final gpxXml = File('assets/tracks/ta-nang-sample.gpx').readAsStringSync();
  final sampleTrack = GpxParser.parse(gpxXml);
  const pskHex = '00112233445566778899aabbccddeeff';

  test('MeshEnvelope seals 23B/27B BLE frames, rejects wrong PSK, and MeshRelayEngine deduplicates', () {
    final posRaw = PacketCodec.encodePositionPacket(const PositionPacket(
      memberId: 12,
      seq: 7,
      lat: 11.568,
      lon: 108.526,
      elev: 1340,
      batteryPct: 45,
      role: MemberRole.mem,
    ));
    final posFrame = MeshEnvelope.sealFrame(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      payload: posRaw,
      hopsRemaining: 3,
    );
    expect(posFrame.length, 23);

    final alertRaw = PacketCodec.encodeAlertPacket(const AlertPacket(
      senderId: 12,
      seq: 8,
      alertCode: AlertCode.sos,
      targetResponderId: 11,
      leaderId: 1,
      lat: 11.568,
      lon: 108.526,
      elev: 1340,
    ));
    final alertFrame = MeshEnvelope.sealFrame(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      payload: alertRaw,
      hopsRemaining: 3,
    );
    expect(alertFrame.length, 27);

    // Wrong trip code or wrong PSK rejected
    expect(
      () => MeshEnvelope.openFrame(tripCode: 'OTHER', meshPskHex: pskHex, frame: posFrame),
      throwsFormatException,
    );
    expect(
      () => MeshEnvelope.openFrame(
        tripCode: 'TN-1412',
        meshPskHex: 'ffffffffffffffffffffffffffffffff',
        frame: posFrame,
      ),
      throwsFormatException,
    );

    final relay = MeshRelayEngine();
    final first = relay.processIncoming(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      selfMemberId: 8,
      frame: alertFrame,
      nowMs: 1000,
    );
    expect(first.accepted, true);
    expect(first.opened?.alertPacket?.alertCode, AlertCode.sos);
    expect(first.relayFrame?[2], 2);

    // Duplicate packet within TTL is dropped
    final dup = relay.processIncoming(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      selfMemberId: 8,
      frame: alertFrame,
      nowMs: 1500,
    );
    expect(dup.accepted, false);

    // Zero-hop packet is accepted locally but not relayed
    final zeroHopFrame = MeshEnvelope.sealFrame(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      payload: posRaw,
      hopsRemaining: 0,
    );
    final zeroHopRes = relay.processIncoming(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      selfMemberId: 8,
      frame: zeroHopFrame,
      nowMs: 2000,
    );
    expect(zeroHopRes.accepted, true);
    expect(zeroHopRes.relayFrame, isNull);
  });

  test('BleTransport relays position, SOS & Leader ACK across 3 phones (12 <-> 8 <-> 1)', () async {
    final net = VirtualBleMeshNetwork();
    final radio1 = net.addNode('phone1');
    final radio8 = net.addNode('phone8');
    final radio12 = net.addNode('phone12');
    // Phone 12 cannot hear Phone 1 directly; Phone 8 bridges them!
    net.connectBidirectional('phone12', 'phone8');
    net.connectBidirectional('phone8', 'phone1');

    final t1 = BleTransport(
      radioAdapter: radio1,
      advertiseWindow: const Duration(milliseconds: 5),
      relayJitter: false,
    );
    final t8 = BleTransport(
      radioAdapter: radio8,
      advertiseWindow: const Duration(milliseconds: 5),
      relayJitter: false,
    );
    final t12 = BleTransport(
      radioAdapter: radio12,
      advertiseWindow: const Duration(milliseconds: 5),
      relayJitter: false,
    );

    await t1.start(TrekSession(tripCode: 'TN-1412', meshPskHex: pskHex, selfMemberId: 1, track: sampleTrack));
    await t8.start(TrekSession(tripCode: 'TN-1412', meshPskHex: pskHex, selfMemberId: 8, track: sampleTrack));
    await t12.start(TrekSession(tripCode: 'TN-1412', meshPskHex: pskHex, selfMemberId: 12, track: sampleTrack));

    // Phone 12 broadcasts position -> reaches Phone 1 through Phone 8 relay
    await t12.broadcastPosition(PositionPacket(
      memberId: 12,
      seq: 1,
      lat: sampleTrack.points[5].lat,
      lon: sampleTrack.points[5].lon,
      elev: sampleTrack.points[5].elev,
      batteryPct: 48,
      role: MemberRole.mem,
    ));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(t1.currentMembers.any((m) => m.id == 12), true);

    // Phone 12 sends SOS targeting Leader (#1) -> Phone 8 relays -> Phone 1 auto-ACKs -> Phone 8 relays ACK back to Phone 12!
    await t12.broadcastAlert(AlertPacket(
      senderId: 12,
      seq: 2,
      alertCode: AlertCode.sos,
      targetResponderId: 8,
      leaderId: 1,
      lat: sampleTrack.points[5].lat,
      lon: sampleTrack.points[5].lon,
      elev: sampleTrack.points[5].elev,
    ));
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(t1.currentAlert?.packet.senderId, 12);
    expect(t12.currentAlert?.leaderAck, true);

    await t1.dispose();
    await t8.dispose();
    await t12.dispose();
  });

  test('MeshtasticProtobuf & MeshtasticTransport handle PRIVATE_APP frames and native POSITION_APP nodes', () async {
    final wantCfg = MeshtasticProtobuf.encodeToRadioWantConfig(69420);
    expect(wantCfg.isNotEmpty, true);

    final link = MockMeshtasticLink();
    await link.connect('AA:BB:CC:11:22:33');
    final lora = MeshtasticTransport(link: link);
    await lora.start(TrekSession(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      selfMemberId: 8,
      track: sampleTrack,
    ));

    // Outgoing 20B position packet wraps into PRIVATE_APP ToRadio
    await lora.broadcastPosition(PositionPacket(
      memberId: 8,
      seq: 5,
      lat: sampleTrack.points[8].lat,
      lon: sampleTrack.points[8].lon,
      elev: sampleTrack.points[8].elev,
      batteryPct: 75,
      role: MemberRole.mem,
    ));
    expect(link.writtenPackets.length, 1);

    // Incoming PRIVATE_APP FromRadio packet from #12 Lan
    final sealedAlert = MeshEnvelope.sealFrame(
      tripCode: 'TN-1412',
      meshPskHex: pskHex,
      payload: PacketCodec.encodeAlertPacket(AlertPacket(
        senderId: 12,
        seq: 11,
        alertCode: AlertCode.needHelp,
        targetResponderId: 8,
        leaderId: 1,
        lat: sampleTrack.points[6].lat,
        lon: sampleTrack.points[6].lon,
        elev: sampleTrack.points[6].elev,
        ackMask: PacketCodec.setAckBit(0, 1),
      )),
    );
    link.pushFromRadio(MeshtasticProtobuf.encodeFromRadioPacket(
      id: 101,
      fromNode: 0x12345678,
      payload: sealedAlert,
      portNum: MeshtasticPortNum.privateApp,
    ));

    // Incoming native standalone hardware POSITION_APP node (e.g. T1000-E without phone)
    final nativePosPayload = MeshtasticProtobuf.encodeMeshtasticPosition(
      const MeshtasticPositionReading(lat: 11.5720, lon: 108.5290, elev: 1350),
    );
    link.pushFromRadio(MeshtasticProtobuf.encodeFromRadioPacket(
      id: 102,
      fromNode: 0x000010A4,
      payload: nativePosPayload,
      portNum: MeshtasticPortNum.positionApp,
    ));

    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(lora.currentAlert?.packet.senderId, 12);
    expect(lora.currentAlert?.leaderAck, true);
    expect(lora.currentMembers.any((m) => m.name.contains('10A4') && m.elev == 1350), true);

    await lora.pingBuzzer(text: 'PING');
    expect(link.writtenPackets.length, 2);

    await lora.dispose();
    await link.dispose();
  });

  test('TrekAppController switches cleanly between Sim, BLE Mesh, and LoRa Meshtastic', () async {
    final net = VirtualBleMeshNetwork();
    final mockBle = BleTransport(radioAdapter: net.addNode('self'), relayJitter: false);
    final mockLoraLink = MockMeshtasticLink();
    final mockLora = MeshtasticTransport(link: mockLoraLink);

    final ctrl = TrekAppController(
      identityStore: InMemoryIdentityStore(),
      bleTransport: mockBle,
      meshtasticTransport: mockLora,
      telemetryProvider: MockTelemetryProvider(),
      foregroundController: NoopForegroundServiceBridge(),
      bluetoothPermissionRequester: () async => true,
    );
    await ctrl.initialize(initialTrack: sampleTrack);

    expect(ctrl.transportMode, TransportMode.sim);
    await ctrl.setTransportMode(TransportMode.bleMesh);
    expect(ctrl.transportMode, TransportMode.bleMesh);
    expect(ctrl.formation.ordered.length, 1);

    await ctrl.connectMeshtasticNode('AA:BB:CC:11:22:33', 'T1000-E-Test');
    expect(ctrl.transportMode, TransportMode.loraMeshtastic);
    expect(ctrl.isLoraConnected, true);

    await ctrl.setTransportMode(TransportMode.sim);
    expect(ctrl.transportMode, TransportMode.sim);
    expect(ctrl.formation.ordered.length, 16);

    ctrl.dispose();
    await mockLoraLink.dispose();
  });
}

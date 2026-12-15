import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'package:flutter/services.dart';
import '../geo/geo_engine.dart';
import '../geo/geo_models.dart';
import 'mesh_envelope.dart';
import 'mesh_transport.dart';
import 'packet_codec.dart';

class BleRxFrame {
  const BleRxFrame({required this.frame, this.rssi = -65});

  final Uint8List frame;
  final int rssi;
}

abstract class BleRadioAdapter {
  Stream<BleRxFrame> get rxStream;

  /// Emits the Bluetooth adapter on/off state (first event = current state).
  Stream<bool> get adapterEnabledStream;

  Future<void> startScan();
  Future<void> stopScan();
  Future<void> advertiseFrame(Uint8List frame);
  Future<void> stopAdvertise();
}

/// Native Android BLE Manufacturer-Data mesh adapter talking to MeshNativeBridge.kt.
class MethodChannelBleRadioAdapter implements BleRadioAdapter {
  static const _method = MethodChannel('vn.trekkingflow/ble_mesh');
  static const _events = EventChannel('vn.trekkingflow/ble_mesh_rx');
  static const _stateEvents = EventChannel('vn.trekkingflow/ble_mesh_state');

  Stream<BleRxFrame>? _cachedRx;
  Stream<bool>? _cachedState;

  @override
  Stream<BleRxFrame> get rxStream {
    _cachedRx ??= _events.receiveBroadcastStream().map((dynamic event) {
      final map = Map<Object?, Object?>.from(event as Map);
      final raw = map['frame'] as Uint8List;
      final rssi = (map['rssi'] as int?) ?? -65;
      return BleRxFrame(frame: raw, rssi: rssi);
    });
    return _cachedRx!;
  }

  @override
  Stream<bool> get adapterEnabledStream {
    _cachedState ??= _stateEvents.receiveBroadcastStream().map((dynamic event) {
      final map = Map<Object?, Object?>.from(event as Map);
      return map['enabled'] == true;
    });
    return _cachedState!;
  }

  @override
  Future<void> startScan() async {
    await _method.invokeMethod<void>('startScan');
  }

  @override
  Future<void> stopScan() async {
    await _method.invokeMethod<void>('stopScan');
  }

  @override
  Future<void> advertiseFrame(Uint8List frame) async {
    await _method.invokeMethod<void>('advertiseFrame', {'frame': frame});
  }

  @override
  Future<void> stopAdvertise() async {
    await _method.invokeMethod<void>('stopAdvertise');
  }
}

/// Phone-to-phone offline BLE Mesh transport using encrypted 23B/27B frames,
/// sequence deduplication, max-3-hop flooding relay, and automatic Leader/Nearest ACK.
class BleTransport implements MeshTransport {
  BleTransport({
    BleRadioAdapter? radioAdapter,
    this.hopsLimit = 3,
    this.advertiseWindow = const Duration(milliseconds: 1200),
    this.relayJitter = true,
    this.scanRetryDelay = const Duration(seconds: 3),
    this.seqProvider,
  }) : _radio = radioAdapter ?? MethodChannelBleRadioAdapter();

  final BleRadioAdapter _radio;
  final int hopsLimit;
  final Duration advertiseWindow;
  final bool relayJitter;
  final Duration scanRetryDelay;

  /// Shared sequence source so ACKs from this transport never collide with alerts/positions
  /// the controller sends under the same member id. Falls back to a random-start local counter.
  int Function()? seqProvider;

  final _relayEngine = MeshRelayEngine();
  final _membersCtrl = StreamController<List<MemberState>>.broadcast();
  final _alertCtrl = StreamController<ActiveAlertState?>.broadcast();
  final _logCtrl = StreamController<PacketLogItem>.broadcast();
  final _radioCtrl = StreamController<bool>.broadcast();
  final _conflictCtrl = StreamController<int>.broadcast();

  final Map<int, MemberState> _members = {};
  final Queue<Uint8List> _txQueue = Queue<Uint8List>();
  final Random _rng = Random();

  StreamSubscription<BleRxFrame>? _rxSub;
  StreamSubscription<bool>? _stateSub;
  Timer? _ageTimer;
  Timer? _scanRetryTimer;
  bool _txBusy = false;
  bool _running = false;
  bool _radioEnabled = true;
  bool _scanning = false;
  TrekSession? _session;
  ActiveAlertState? _activeAlert;
  late int _localSeq = 1 + Random().nextInt(0xfff0);
  int _startEpochMs = 0;

  @override
  Stream<List<MemberState>> get membersStream => _membersCtrl.stream;

  @override
  Stream<ActiveAlertState?> get activeAlertStream => _alertCtrl.stream;

  @override
  Stream<PacketLogItem> get packetLogStream => _logCtrl.stream;

  /// true = Bluetooth on & scanning possible; false = radio off (no mesh contact).
  Stream<bool> get radioEnabledStream => _radioCtrl.stream;
  bool get isRadioEnabled => _radioEnabled;
  bool get isScanning => _scanning;

  /// Emits a member id when another phone broadcasts with OUR member id (duplicate numbering).
  Stream<int> get memberIdConflictStream => _conflictCtrl.stream;

  @override
  List<MemberState> get currentMembers =>
      _members.values.toList()..sort((a, b) => a.id.compareTo(b.id));

  @override
  ActiveAlertState? get currentAlert => _activeAlert;

  int _nextSeq() {
    final p = seqProvider;
    if (p != null) return p() & 0xffff;
    final s = _localSeq & 0xffff;
    _localSeq = (_localSeq + 1) & 0xffff;
    return s;
  }

  void seedMemberMetadata(List<MemberState> initialMembers) {
    for (final m in initialMembers) {
      _members[m.id] = m;
    }
    _emitMembers();
  }

  /// Drops a member entry (e.g. our previous number after the user re-numbered this phone).
  void forgetMember(int memberId) {
    if (_members.remove(memberId) != null) _emitMembers();
  }

  @override
  Future<void> start(TrekSession session) async {
    await stop();
    _session = session;
    _running = true;
    _startEpochMs = DateTime.now().millisecondsSinceEpoch;
    _relayEngine.clear();

    _rxSub = _radio.rxStream.listen(_handleRxFrame, onError: (_) => _scheduleScanRetry());
    _stateSub = _radio.adapterEnabledStream.listen(_onAdapterState, onError: (_) {});

    await _startScanGuarded(rethrowUnexpected: true);

    _ageTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      var changed = false;
      for (final id in _members.keys.toList()) {
        final m = _members[id]!;
        if (m.lastSeenMs > 0) {
          final ageSec = ((nowMs - m.lastSeenMs) / 1000).round();
          if (ageSec != m.ageSec) {
            _members[id] = m.copyWith(ageSec: ageSec);
            changed = true;
          }
        }
      }
      if (changed) _emitMembers();
    });
  }

  /// Starts scanning. Bluetooth-off is not fatal: the transport stays in BLE mode and resumes
  /// automatically when the adapter comes back on.
  Future<void> _startScanGuarded({bool rethrowUnexpected = false}) async {
    try {
      await _radio.startScan();
      _scanning = true;
      _setRadioEnabled(true);
    } on PlatformException catch (e) {
      _scanning = false;
      if (e.code == 'BT_OFF') {
        _setRadioEnabled(false);
        return;
      }
      if (rethrowUnexpected) rethrow;
      _scheduleScanRetry();
    }
  }

  void _scheduleScanRetry() {
    if (!_running || !_radioEnabled) return;
    _scanning = false;
    _scanRetryTimer?.cancel();
    _scanRetryTimer = Timer(scanRetryDelay, () {
      if (_running && _radioEnabled) unawaited(_startScanGuarded());
    });
  }

  void _onAdapterState(bool enabled) {
    if (!_running) return;
    if (!enabled) {
      _scanning = false;
      _setRadioEnabled(false);
      return;
    }
    if (!_radioEnabled || !_scanning) {
      unawaited(() async {
        await _startScanGuarded();
        unawaited(_drainTxQueue());
      }());
    }
  }

  void _setRadioEnabled(bool enabled) {
    if (_radioEnabled == enabled) return;
    _radioEnabled = enabled;
    if (!_radioCtrl.isClosed) _radioCtrl.add(enabled);
  }

  @override
  Future<void> stop() async {
    _running = false;
    _scanning = false;
    _ageTimer?.cancel();
    _ageTimer = null;
    _scanRetryTimer?.cancel();
    _scanRetryTimer = null;
    await _rxSub?.cancel();
    _rxSub = null;
    await _stateSub?.cancel();
    _stateSub = null;
    _txQueue.clear();
    try {
      await _radio.stopScan();
      await _radio.stopAdvertise();
    } catch (_) {}
  }

  Future<void> dispose() async {
    await stop();
    await _membersCtrl.close();
    await _alertCtrl.close();
    await _logCtrl.close();
    await _radioCtrl.close();
    await _conflictCtrl.close();
  }

  int _elapsedSec(int nowMs) => ((nowMs - _startEpochMs) / 1000).round();

  void _log(PacketLogItem item) {
    if (!_logCtrl.isClosed) _logCtrl.add(item);
  }

  @override
  Future<void> broadcastPosition(PositionPacket packet) async {
    final session = _session;
    if (session == null) throw StateError('BleTransport not started');

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final existing = _members[packet.memberId];
    _members[packet.memberId] = MemberState(
      id: packet.memberId,
      name: existing?.name ?? '#${packet.memberId}',
      role: packet.role,
      lat: packet.lat,
      lon: packet.lon,
      elev: packet.elev,
      batteryPct: packet.batteryPct,
      ageSec: 0,
      idleSec: packet.isIdle ? (existing?.idleSec ?? 0) + 15 : 0,
      alertCode: existing?.alertCode ?? AlertCode.none,
      lastSeenMs: nowMs,
    );
    _emitMembers();

    final raw = PacketCodec.encodePositionPacket(packet);
    _relayEngine.markSeen(PacketCodec.msgTypePosition, packet.memberId, packet.seq, nowMs);
    final frame = MeshEnvelope.sealFrame(
      tripCode: session.tripCode,
      meshPskHex: session.meshPskHex,
      payload: raw,
      hopsRemaining: hopsLimit,
    );

    _log(PacketLogItem(
      elapsedSec: _elapsedSec(nowMs),
      type: 'BLE_POS_${raw.length}B',
      fromLabel: '#${packet.memberId}',
      byteCount: frame.length,
      hex: PacketCodec.toHex(frame),
      direction: PacketDirection.tx,
      timestampMs: nowMs,
      hopsRemaining: hopsLimit,
    ));

    _enqueueTx(frame);
  }

  @override
  Future<void> broadcastAlert(AlertPacket packet) async {
    final session = _session;
    if (session == null) throw StateError('BleTransport not started');

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final raw = PacketCodec.encodeAlertPacket(packet);
    _relayEngine.markSeen(PacketCodec.msgTypeAlert, packet.senderId, packet.seq, nowMs);
    final frame = MeshEnvelope.sealFrame(
      tripCode: session.tripCode,
      meshPskHex: session.meshPskHex,
      payload: raw,
      hopsRemaining: hopsLimit,
    );

    _updateActiveAlertFromPacket(packet, raw);

    _log(PacketLogItem(
      elapsedSec: _elapsedSec(nowMs),
      type: 'BLE_ALT_${raw.length}B',
      fromLabel: '#${packet.senderId}',
      byteCount: frame.length,
      hex: PacketCodec.toHex(frame),
      direction: PacketDirection.tx,
      timestampMs: nowMs,
      hopsRemaining: hopsLimit,
    ));

    // Prioritize alerts at front of TX queue
    if (!_running) return;
    _txQueue.addFirst(frame);
    unawaited(_drainTxQueue());
  }

  void _enqueueTx(Uint8List frame) {
    if (!_running) return;
    if (_txQueue.length >= 16) _txQueue.removeFirst();
    _txQueue.addLast(frame);
    unawaited(_drainTxQueue());
  }

  Future<void> _drainTxQueue() async {
    if (_txBusy || !_running || !_radioEnabled) return;
    _txBusy = true;
    try {
      // While Bluetooth is off, frames stay queued (max 16, alerts first) until it returns.
      while (_txQueue.isNotEmpty && _running && _radioEnabled) {
        final frame = _txQueue.removeFirst();
        try {
          await _radio.advertiseFrame(frame);
          await Future<void>.delayed(advertiseWindow);
          await _radio.stopAdvertise();
        } on PlatformException catch (e) {
          if (e.code == 'BT_OFF') {
            _txQueue.addFirst(frame);
            _scanning = false;
            _setRadioEnabled(false);
            break;
          }
        } catch (_) {}
      }
    } finally {
      _txBusy = false;
    }
  }

  void _handleRxFrame(BleRxFrame rx) {
    final session = _session;
    if (session == null || !_running) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final res = _relayEngine.processIncoming(
      tripCode: session.tripCode,
      meshPskHex: session.meshPskHex,
      selfMemberId: session.selfMemberId,
      frame: rx.frame,
      nowMs: nowMs,
    );
    if (!res.accepted || res.opened == null) return;

    final opened = res.opened!;
    final senderId = opened.positionPacket?.memberId ?? opened.alertPacket?.senderId;

    _log(PacketLogItem(
      elapsedSec: _elapsedSec(nowMs),
      type: opened.positionPacket != null
          ? 'BLE_POS_${opened.rawPayload.length}B'
          : 'BLE_ALT_${opened.rawPayload.length}B',
      fromLabel: '#$senderId',
      byteCount: rx.frame.length,
      hex: PacketCodec.toHex(rx.frame),
      direction: PacketDirection.rx,
      rssi: rx.rssi,
      timestampMs: nowMs,
      hopsRemaining: opened.hopsRemaining,
    ));

    // Our own packets are marked seen when sent, so an accepted frame carrying our id
    // comes from ANOTHER phone configured with the same member number.
    if (senderId == session.selfMemberId) {
      if (!_conflictCtrl.isClosed) _conflictCtrl.add(senderId!);
      return;
    }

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
      _updateActiveAlertFromPacket(a, opened.rawPayload);

      // Automatically reply with ACK bit if we are Leader or designated Nearest Responder.
      // Retries of the same SOS carry the accumulated ackMask, so once our ACK got through
      // the sender stops prompting us; if our ACK was lost we answer the next retry.
      final shouldAck = (a.alertCode == AlertCode.sos || a.alertCode == AlertCode.needHelp) &&
          a.senderId != session.selfMemberId &&
          (session.selfMemberId == a.leaderId || session.selfMemberId == a.targetResponderId) &&
          !PacketCodec.hasAckBit(a.ackMask, session.selfMemberId);

      if (shouldAck) {
        final currentMask = (_activeAlert?.packet.ackMask ?? 0) | a.ackMask;
        final ackMask = PacketCodec.setAckBit(currentMask, session.selfMemberId);
        unawaited(broadcastAlert(AlertPacket(
          senderId: session.selfMemberId,
          seq: _nextSeq(),
          alertCode: AlertCode.ackReceived,
          targetResponderId: a.senderId,
          leaderId: a.leaderId,
          lat: a.lat,
          lon: a.lon,
          elev: a.elev,
          ackMask: ackMask,
        )));
      }
    }

    if (res.relayFrame != null) {
      final relayFrame = res.relayFrame!;
      void doRelay() {
        if (!_running) return;
        _log(PacketLogItem(
          elapsedSec: _elapsedSec(DateTime.now().millisecondsSinceEpoch),
          type: opened.positionPacket != null ? 'RELAY_POS' : 'RELAY_ALT',
          fromLabel: '#$senderId',
          byteCount: relayFrame.length,
          hex: PacketCodec.toHex(relayFrame),
          direction: PacketDirection.relay,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          hopsRemaining: relayFrame[2] & 0x0f,
        ));
        _enqueueTx(relayFrame);
      }

      final delayMs = relayJitter ? 120 + _rng.nextInt(250) : 0;
      if (delayMs > 0) {
        Future<void>.delayed(Duration(milliseconds: delayMs), doRelay);
      } else {
        doRelay();
      }
    }
  }

  void _updateActiveAlertFromPacket(AlertPacket a, Uint8List rawPayload) {
    final session = _session;
    if (session == null) return;

    if (a.alertCode == AlertCode.none) {
      _activeAlert = null;
      _alertCtrl.add(null);
      return;
    }

    if (a.alertCode == AlertCode.ackReceived && _activeAlert != null) {
      final updatedMask = _activeAlert!.packet.ackMask | a.ackMask;
      final p = _activeAlert!.packet;
      _activeAlert = _activeAlert!.copyWith(
        packet: AlertPacket(
          senderId: p.senderId,
          seq: p.seq,
          alertCode: p.alertCode,
          targetResponderId: p.targetResponderId,
          leaderId: p.leaderId,
          lat: p.lat,
          lon: p.lon,
          elev: p.elev,
          ackMask: updatedMask,
        ),
        nearestAck: p.targetResponderId > 0 && PacketCodec.hasAckBit(updatedMask, p.targetResponderId),
        leaderAck: p.leaderId > 0 && PacketCodec.hasAckBit(updatedMask, p.leaderId),
      );
      _alertCtrl.add(_activeAlert);
      return;
    }

    if (a.alertCode == AlertCode.responderGoing && _activeAlert != null) {
      _activeAlert = _activeAlert!.copyWith(responderGoingId: a.senderId);
      _alertCtrl.add(_activeAlert);
      return;
    }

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
      lastSeenMs: DateTime.now().millisecondsSinceEpoch,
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

    // A retry of the same incident (same sender + code) must not wipe ACKs / "đang tới".
    final prev = _activeAlert;
    final sameIncident = prev != null &&
        prev.packet.senderId == a.senderId &&
        prev.packet.alertCode == a.alertCode;
    final mergedMask = sameIncident ? (prev.packet.ackMask | a.ackMask) : a.ackMask;
    final packet = mergedMask == a.ackMask
        ? a
        : AlertPacket(
            senderId: a.senderId,
            seq: a.seq,
            alertCode: a.alertCode,
            targetResponderId: a.targetResponderId,
            leaderId: a.leaderId,
            lat: a.lat,
            lon: a.lon,
            elev: a.elev,
            ackMask: mergedMask,
          );

    _activeAlert = ActiveAlertState(
      packet: packet,
      senderName: _members[a.senderId]?.name ?? '#${a.senderId}',
      nearestAck: targetId > 0 && PacketCodec.hasAckBit(mergedMask, targetId),
      leaderAck: a.leaderId > 0 && PacketCodec.hasAckBit(mergedMask, a.leaderId),
      routing: routing,
      hex: PacketCodec.toHex(rawPayload),
      responderGoingId: sameIncident ? prev.responderGoingId : null,
    );
    _alertCtrl.add(_activeAlert);
  }

  void _emitMembers() {
    if (!_membersCtrl.isClosed) {
      _membersCtrl.add(currentMembers);
    }
  }
}

import 'dart:async';
import 'dart:math' as math;
import '../geo/geo_engine.dart';
import '../geo/geo_models.dart';
import 'mesh_transport.dart';
import 'packet_codec.dart';

class _SimMemberInternal {
  _SimMemberInternal({
    required this.id,
    required this.name,
    required this.role,
    required this.distM,
    required this.speedMps,
    required this.batteryPct,
  });

  final int id;
  final String name;
  final MemberRole role;
  double distM;
  final double speedMps;
  double batteryPct;
  double lat = 0;
  double lon = 0;
  int elev = 0;
  double offTrackLonDelta = 0;
  int idleSec = 0;
  int ageSec = 0;
  bool stopped = false;
  int alertCode = AlertCode.none;

  MemberState toMemberState() {
    return MemberState(
      id: id,
      name: name,
      role: role,
      lat: lat,
      lon: lon,
      elev: elev,
      batteryPct: batteryPct.round(),
      ageSec: ageSec,
      idleSec: idleSec,
      alertCode: alertCode,
    );
  }
}

class SimTransport implements MeshTransport {
  SimTransport({this.autoTickInterval});

  static const List<({int id, String name, MemberRole role})> _roster = [
    (id: 1, name: 'Hùng', role: MemberRole.lead),
    (id: 2, name: 'Vy', role: MemberRole.mem),
    (id: 3, name: 'Khánh', role: MemberRole.mem),
    (id: 4, name: 'Thảo', role: MemberRole.mem),
    (id: 5, name: 'Đức', role: MemberRole.mem),
    (id: 6, name: 'An', role: MemberRole.mem),
    (id: 7, name: 'Linh', role: MemberRole.mem),
    (id: 8, name: 'Tuấn', role: MemberRole.mem),
    (id: 9, name: 'Bình', role: MemberRole.mem),
    (id: 10, name: 'Hà', role: MemberRole.mem),
    (id: 11, name: 'Nam', role: MemberRole.mem),
    (id: 12, name: 'Lan', role: MemberRole.mem),
    (id: 13, name: 'Phúc', role: MemberRole.mem),
    (id: 14, name: 'My', role: MemberRole.mem),
    (id: 15, name: 'Sơn', role: MemberRole.mem),
    (id: 16, name: 'Đạt', role: MemberRole.sweep),
  ];

  final Duration? autoTickInterval;

  final _membersCtrl = StreamController<List<MemberState>>.broadcast();
  final _alertCtrl = StreamController<ActiveAlertState?>.broadcast();
  final _logCtrl = StreamController<PacketLogItem>.broadcast();

  TrekSession? _session;
  Timer? _timer;
  int _elapsedSec = 0;
  int _seq = 1;
  List<_SimMemberInternal> _internal = [];
  ActiveAlertState? _activeAlert;

  int get elapsedSec => _elapsedSec;

  @override
  Stream<List<MemberState>> get membersStream => _membersCtrl.stream;

  @override
  Stream<ActiveAlertState?> get activeAlertStream => _alertCtrl.stream;

  @override
  Stream<PacketLogItem> get packetLogStream => _logCtrl.stream;

  @override
  List<MemberState> get currentMembers =>
      _internal.map((m) => m.toMemberState()).toList(growable: false);

  @override
  ActiveAlertState? get currentAlert => _activeAlert;

  @override
  Future<void> start(TrekSession session) async {
    _session = session;
    reset();
    _timer?.cancel();
    if (autoTickInterval != null) {
      _timer = Timer.periodic(autoTickInterval!, (_) => step(5));
    }
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> dispose() async {
    await stop();
    await _membersCtrl.close();
    await _alertCtrl.close();
    await _logCtrl.close();
  }

  void reset() {
    final session = _session;
    if (session == null) throw StateError('Call start(session) before reset()');

    _elapsedSec = 0;
    _seq = 1;
    _activeAlert = null;

    _internal = List.generate(_roster.length, (idx) {
      final info = _roster[idx];
      final startDist = math.max(20.0, 520.0 - idx * 25.0);
      final pos = GeoEngine.interpolateAtTrackDist(session.track.points, startDist);
      final m = _SimMemberInternal(
        id: info.id,
        name: info.name,
        role: info.role,
        distM: startDist,
        speedMps: 1.05 - (idx % 3) * 0.03,
        batteryPct: 92.0 - (idx % 5) * 6.0,
      )
        ..lat = pos.lat
        ..lon = pos.lon
        ..elev = pos.elev;
      return m;
    });

    _emitAll();
  }

  void step([int dtSec = 10]) {
    final session = _session;
    if (session == null) throw StateError('Call start(session) before step()');

    _elapsedSec += dtSec;
    final maxDist = math.max(0.0, session.track.totalDistM - 20.0);

    for (final m in _internal) {
      if (m.stopped) {
        m.idleSec += dtSec;
      } else {
        m.idleSec = 0;
        m.distM = math.min(maxDist, m.distM + m.speedMps * dtSec);
      }

      final pos = GeoEngine.interpolateAtTrackDist(session.track.points, m.distM);
      m.lat = pos.lat;
      m.lon = pos.lon + m.offTrackLonDelta;
      m.elev = pos.elev;
      m.batteryPct = math.max(5.0, m.batteryPct - dtSec * 0.002);

      // Encode and decode through 20-byte binary codec to verify exact wire serialization
      final raw = PacketCodec.encodePositionPacket(PositionPacket(
        memberId: m.id,
        seq: _seq++,
        lat: m.lat,
        lon: m.lon,
        elev: m.elev,
        batteryPct: m.batteryPct.round(),
        role: m.role,
        isIdle: m.idleSec >= 60,
        gpsValid: true,
        ageSec: m.ageSec,
      ));
      final decoded = PacketCodec.decodePositionPacket(raw);
      m.lat = decoded.lat;
      m.lon = decoded.lon;
      m.elev = decoded.elev;
    }

    if (_activeAlert != null) {
      final routing = GeoEngine.findNearestResponder(
        _activeAlert!.packet.senderId,
        currentMembers,
        session.track.points,
      );
      _activeAlert = _activeAlert!.copyWith(routing: routing);
    }

    _emitAll();
  }

  void stopMember(int memberId) {
    final m = _internal.firstWhere((x) => x.id == memberId);
    m.stopped = true;
  }

  void driftOffTrack(int memberId, {double metersEast = 90}) {
    final m = _internal.firstWhere((x) => x.id == memberId);
    final mPerDegLon = 111412.84 * math.cos(m.lat * GeoEngine.degToRad);
    m.offTrackLonDelta = metersEast / mPerDegLon;
    m.lon += m.offTrackLonDelta;
    _emitAll();
  }

  ActiveAlertState triggerAlert(int memberId, [int alertCode = AlertCode.needHelp]) {
    final session = _session;
    if (session == null) throw StateError('Call start(session) first');

    final victim = _internal.firstWhere((x) => x.id == memberId);
    victim.stopped = true;
    victim.alertCode = alertCode;

    final routing = GeoEngine.findNearestResponder(
      victim.id,
      currentMembers,
      session.track.points,
    );
    final nearestId = routing.nearest?.responderId ?? 0;
    final leaderId = routing.leader?.responderId ?? 1;

    var ackMask = 0;
    if (nearestId > 0) ackMask = PacketCodec.setAckBit(ackMask, nearestId);
    if (leaderId > 0) ackMask = PacketCodec.setAckBit(ackMask, leaderId);

    final raw = PacketCodec.encodeAlertPacket(AlertPacket(
      senderId: victim.id,
      seq: _seq++,
      alertCode: alertCode,
      targetResponderId: nearestId,
      leaderId: leaderId,
      lat: victim.lat,
      lon: victim.lon,
      elev: victim.elev,
      ackMask: ackMask,
    ));
    final decoded = PacketCodec.decodeAlertPacket(raw);
    final hex = PacketCodec.toHex(raw);

    _activeAlert = ActiveAlertState(
      packet: decoded,
      senderName: victim.name,
      nearestAck: nearestId > 0 && PacketCodec.hasAckBit(decoded.ackMask, nearestId),
      leaderAck: leaderId > 0 && PacketCodec.hasAckBit(decoded.ackMask, leaderId),
      routing: routing,
      hex: hex,
    );

    _logCtrl.add(PacketLogItem(
      elapsedSec: _elapsedSec,
      type: 'ALERT_24B',
      fromLabel: '#${victim.id} ${victim.name}',
      byteCount: raw.length,
      hex: hex,
    ));
    _emitAll();
    return _activeAlert!;
  }

  ActiveAlertState? markResponderGoing(int responderId) {
    final alert = _activeAlert;
    if (alert == null) return null;
    final responder = _internal.firstWhere((x) => x.id == responderId);

    final updatedMask = PacketCodec.setAckBit(alert.packet.ackMask, responderId);
    final raw = PacketCodec.encodeAlertPacket(AlertPacket(
      senderId: responderId,
      seq: _seq++,
      alertCode: AlertCode.responderGoing,
      targetResponderId: alert.packet.senderId,
      leaderId: alert.packet.leaderId,
      lat: responder.lat,
      lon: responder.lon,
      elev: responder.elev,
      ackMask: updatedMask,
    ));
    final hex = PacketCodec.toHex(raw);

    _activeAlert = alert.copyWith(responderGoingId: responderId);
    _logCtrl.add(PacketLogItem(
      elapsedSec: _elapsedSec,
      type: 'GOING_24B',
      fromLabel: '#${responder.id} ${responder.name}',
      byteCount: raw.length,
      hex: hex,
    ));
    _emitAll();
    return _activeAlert;
  }

  void clearAlert() {
    for (final m in _internal) {
      m.alertCode = AlertCode.none;
      m.stopped = false;
      m.idleSec = 0;
      m.offTrackLonDelta = 0;
    }
    _activeAlert = null;
    _emitAll();
  }

  @override
  Future<void> broadcastPosition(PositionPacket packet) async {
    final decoded = PacketCodec.decodePositionPacket(PacketCodec.encodePositionPacket(packet));
    final idx = _internal.indexWhere((m) => m.id == decoded.memberId);
    if (idx >= 0) {
      _internal[idx]
        ..lat = decoded.lat
        ..lon = decoded.lon
        ..elev = decoded.elev
        ..batteryPct = decoded.batteryPct.toDouble()
        ..ageSec = decoded.ageSec;
      _emitAll();
    }
  }

  @override
  Future<void> broadcastAlert(AlertPacket packet) async {
    triggerAlert(packet.senderId, packet.alertCode);
  }

  void _emitAll() {
    if (!_membersCtrl.isClosed) _membersCtrl.add(currentMembers);
    if (!_alertCtrl.isClosed) _alertCtrl.add(_activeAlert);
  }
}

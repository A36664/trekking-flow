import '../geo/geo_models.dart';
import 'packet_codec.dart';

class TrekSession {
  const TrekSession({
    required this.tripCode,
    required this.meshPskHex,
    required this.selfMemberId,
    required this.track,
  });

  final String tripCode;
  final String meshPskHex;
  final int selfMemberId;
  final TrekTrack track;
}

class ActiveAlertState {
  const ActiveAlertState({
    required this.packet,
    required this.senderName,
    required this.nearestAck,
    required this.leaderAck,
    required this.routing,
    required this.hex,
    this.responderGoingId,
  });

  final AlertPacket packet;
  final String senderName;
  final bool nearestAck;
  final bool leaderAck;
  final ResponderRouting routing;
  final String hex;
  final int? responderGoingId;

  ActiveAlertState copyWith({
    AlertPacket? packet,
    bool? nearestAck,
    bool? leaderAck,
    ResponderRouting? routing,
    String? hex,
    int? responderGoingId,
  }) {
    return ActiveAlertState(
      packet: packet ?? this.packet,
      senderName: senderName,
      nearestAck: nearestAck ?? this.nearestAck,
      leaderAck: leaderAck ?? this.leaderAck,
      routing: routing ?? this.routing,
      hex: hex ?? this.hex,
      responderGoingId: responderGoingId ?? this.responderGoingId,
    );
  }
}

enum PacketDirection { tx, rx, relay }

class PacketLogItem {
  const PacketLogItem({
    required this.elapsedSec,
    required this.type,
    required this.fromLabel,
    required this.byteCount,
    required this.hex,
    this.direction = PacketDirection.tx,
    this.rssi,
    this.timestampMs,
    this.hopsRemaining,
  });

  final int elapsedSec;
  final String type;
  final String fromLabel;
  final int byteCount;
  final String hex;

  /// tx = this phone originated it, rx = received & accepted, relay = re-broadcast for others.
  final PacketDirection direction;
  final int? rssi;
  final int? timestampMs;
  final int? hopsRemaining;
}

/// Abstract mesh communication interface allowing seamless swap across
/// SimTransport (testing), BleTransport (phone-to-phone), and MeshtasticTransport (LoRa).
abstract class MeshTransport {
  Stream<List<MemberState>> get membersStream;
  Stream<ActiveAlertState?> get activeAlertStream;
  Stream<PacketLogItem> get packetLogStream;

  List<MemberState> get currentMembers;
  ActiveAlertState? get currentAlert;

  Future<void> start(TrekSession session);
  Future<void> stop();
  Future<void> broadcastPosition(PositionPacket packet);
  Future<void> broadcastAlert(AlertPacket packet);
}

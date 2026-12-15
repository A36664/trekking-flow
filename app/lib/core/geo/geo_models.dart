class AlertCode {
  static const int none = 0;
  static const int sos = 1;
  static const int needHelp = 2;
  static const int lostTrail = 3;
  static const int hazard = 4;
  static const int responderGoing = 5;
  static const int ackReceived = 6;
}

enum MemberRole {
  mem(0, 'Thành viên'),
  lead(1, 'Trưởng đoàn'),
  sweep(2, 'Chốt đoàn');

  const MemberRole(this.code, this.labelVi);
  final int code;
  final String labelVi;

  static MemberRole fromCode(int code) {
    return switch (code) {
      1 => MemberRole.lead,
      2 => MemberRole.sweep,
      _ => MemberRole.mem,
    };
  }

  static MemberRole fromString(String? value) {
    return switch (value) {
      'lead' => MemberRole.lead,
      'sweep' => MemberRole.sweep,
      _ => MemberRole.mem,
    };
  }
}

class FormationConfig {
  const FormationConfig({
    this.gapThresholdM = 120,
    this.offTrackThresholdM = 60,
    this.idleThresholdSec = 300,
    this.lostSignalSec = 180,
  });

  final int gapThresholdM;
  final int offTrackThresholdM;
  final int idleThresholdSec;
  final int lostSignalSec;
}

class TrackPoint {
  const TrackPoint({
    required this.lat,
    required this.lon,
    required this.elev,
    this.cumDistM = 0,
  });

  final double lat;
  final double lon;
  final int elev;
  final double cumDistM;
}

class TrekTrack {
  const TrekTrack({
    required this.name,
    required this.points,
    required this.totalDistM,
    required this.elevGainM,
    required this.elevLossM,
  });

  final String name;
  final List<TrackPoint> points;
  final int totalDistM;
  final int elevGainM;
  final int elevLossM;
}

class MemberState {
  const MemberState({
    required this.id,
    required this.name,
    required this.role,
    required this.lat,
    required this.lon,
    required this.elev,
    this.batteryPct = 100,
    this.ageSec = 0,
    this.idleSec = 0,
    this.alertCode = AlertCode.none,
    this.lastSeenMs = 0,
  });

  final int id;
  final String name;
  final MemberRole role;
  final double lat;
  final double lon;
  final int elev;
  final int batteryPct;
  final int ageSec;
  final int idleSec;
  final int alertCode;
  final int lastSeenMs;

  MemberState copyWith({
    int? id,
    String? name,
    MemberRole? role,
    double? lat,
    double? lon,
    int? elev,
    int? batteryPct,
    int? ageSec,
    int? idleSec,
    int? alertCode,
    int? lastSeenMs,
  }) {
    return MemberState(
      id: id ?? this.id,
      name: name ?? this.name,
      role: role ?? this.role,
      lat: lat ?? this.lat,
      lon: lon ?? this.lon,
      elev: elev ?? this.elev,
      batteryPct: batteryPct ?? this.batteryPct,
      ageSec: ageSec ?? this.ageSec,
      idleSec: idleSec ?? this.idleSec,
      alertCode: alertCode ?? this.alertCode,
      lastSeenMs: lastSeenMs ?? this.lastSeenMs,
    );
  }
}

class EnrichedMember {
  const EnrichedMember({
    required this.state,
    required this.trackDistM,
    required this.offTrackM,
    required this.isOffTrack,
    required this.isIdle,
    required this.isLost,
    required this.hasActiveAlert,
  });

  final MemberState state;
  final double trackDistM;
  final int offTrackM;
  final bool isOffTrack;
  final bool isIdle;
  final bool isLost;
  final bool hasActiveAlert;

  int get id => state.id;
  String get name => state.name;
  MemberRole get role => state.role;
  double get lat => state.lat;
  double get lon => state.lon;
  int get elev => state.elev;
  int get batteryPct => state.batteryPct;
  int get ageSec => state.ageSec;
  int get idleSec => state.idleSec;
  int get alertCode => state.alertCode;
}

class SnapResult {
  const SnapResult({
    required this.segmentIndex,
    required this.trackDistM,
    required this.offTrackM,
    required this.projected,
  });

  final int segmentIndex;
  final double trackDistM;
  final double offTrackM;
  final TrackPoint projected;
}

class FormationLink {
  const FormationLink({
    required this.fromId,
    required this.toId,
    required this.trailGapM,
    required this.straightGapM,
    required this.elevDiffM,
    required this.isGapAlert,
  });

  final int fromId;
  final int toId;
  final int trailGapM;
  final int straightGapM;
  final int elevDiffM;
  final bool isGapAlert;
}

enum AnomalyType {
  alert,
  offTrack,
  idle,
  lostSignal,
  formationGap,
}

class FormationAnomaly {
  const FormationAnomaly({
    required this.type,
    this.memberId,
    this.memberName,
    this.fromId,
    this.toId,
    this.value,
  });

  final AnomalyType type;
  final int? memberId;
  final String? memberName;
  final int? fromId;
  final int? toId;
  final int? value;
}

class FormationAnalysis {
  const FormationAnalysis({
    required this.ordered,
    required this.links,
    required this.anomalies,
    required this.totalSpreadM,
    required this.connectedCount,
    this.leader,
    this.sweeper,
  });

  final List<EnrichedMember> ordered;
  final List<FormationLink> links;
  final List<FormationAnomaly> anomalies;
  final int totalSpreadM;
  final int connectedCount;
  final EnrichedMember? leader;
  final EnrichedMember? sweeper;
}

class ResponderGuidance {
  const ResponderGuidance({
    required this.responderId,
    required this.responderName,
    required this.responderRole,
    required this.straightDistM,
    required this.trailDistM,
    required this.elevDiffM,
    required this.bearingDeg,
    required this.directionVi,
  });

  final int responderId;
  final String responderName;
  final MemberRole responderRole;
  final int straightDistM;
  final int trailDistM;
  final int elevDiffM;
  final int bearingDeg;
  final String directionVi;
}

class ResponderRouting {
  const ResponderRouting({
    required this.victim,
    this.nearest,
    this.candidates = const [],
    this.leader,
  });

  final MemberState victim;
  final ResponderGuidance? nearest;
  final List<ResponderGuidance> candidates;
  final ResponderGuidance? leader;
}

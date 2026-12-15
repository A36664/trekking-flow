import 'dart:math' as math;
import 'geo_models.dart';

class GeoEngine {
  static const double earthRadiusM = 6371000.0;
  static const double degToRad = math.pi / 180.0;
  static const double radToDeg = 180.0 / math.pi;

  static const List<String> _cardinalsVi = [
    'Bắc',
    'Đông Bắc',
    'Đông',
    'Đông Nam',
    'Nam',
    'Tây Nam',
    'Tây',
    'Tây Bắc',
  ];

  static double haversineMeters(double lat1Deg, double lon1Deg, double lat2Deg, double lon2Deg) {
    final dLat = (lat2Deg - lat1Deg) * degToRad;
    final dLon = (lon2Deg - lon1Deg) * degToRad;
    final lat1 = lat1Deg * degToRad;
    final lat2 = lat2Deg * degToRad;
    final sinLat = math.sin(dLat / 2);
    final sinLon = math.sin(dLon / 2);
    final h = sinLat * sinLat + math.cos(lat1) * math.cos(lat2) * sinLon * sinLon;
    return 2 * earthRadiusM * math.asin(math.min(1.0, math.sqrt(h)));
  }

  static double bearingDegrees(double lat1Deg, double lon1Deg, double lat2Deg, double lon2Deg) {
    final lat1 = lat1Deg * degToRad;
    final lat2 = lat2Deg * degToRad;
    final dLon = (lon2Deg - lon1Deg) * degToRad;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    return ((math.atan2(y, x) * radToDeg) + 360.0) % 360.0;
  }

  static String cardinalDirectionVi(double deg) {
    final normalized = ((deg % 360.0) + 360.0) % 360.0;
    final idx = (normalized / 45.0).round() % 8;
    return _cardinalsVi[idx];
  }

  static TrackPoint interpolateAtTrackDist(List<TrackPoint> trackPoints, double targetDistM) {
    if (trackPoints.isEmpty) {
      throw ArgumentError('Track points cannot be empty');
    }
    if (trackPoints.length == 1 || targetDistM <= 0) {
      final first = trackPoints.first;
      return TrackPoint(lat: first.lat, lon: first.lon, elev: first.elev, cumDistM: 0);
    }
    final last = trackPoints.last;
    if (targetDistM >= last.cumDistM) {
      return last;
    }

    for (var i = 0; i < trackPoints.length - 1; i++) {
      final a = trackPoints[i];
      final b = trackPoints[i + 1];
      if (targetDistM >= a.cumDistM && targetDistM <= b.cumDistM) {
        final segLen = b.cumDistM - a.cumDistM;
        final t = segLen > 0 ? (targetDistM - a.cumDistM) / segLen : 0.0;
        return TrackPoint(
          lat: a.lat + (b.lat - a.lat) * t,
          lon: a.lon + (b.lon - a.lon) * t,
          elev: (a.elev + (b.elev - a.elev) * t).round(),
          cumDistM: targetDistM,
        );
      }
    }
    return last;
  }

  static SnapResult snapToTrack(double lat, double lon, List<TrackPoint> trackPoints) {
    if (trackPoints.isEmpty) {
      throw ArgumentError('Track points cannot be empty');
    }
    if (trackPoints.length == 1) {
      final p0 = trackPoints.first;
      return SnapResult(
        segmentIndex: 0,
        trackDistM: 0,
        offTrackM: haversineMeters(lat, lon, p0.lat, p0.lon),
        projected: p0,
      );
    }

    var bestIdx = 0;
    var bestTrackDist = 0.0;
    var bestOffTrack = double.infinity;
    var bestProj = trackPoints.first;

    const mPerDegLat = 111132.92;
    final mPerDegLon = 111412.84 * math.cos(lat * degToRad);

    for (var i = 0; i < trackPoints.length - 1; i++) {
      final a = trackPoints[i];
      final b = trackPoints[i + 1];

      final bx = (b.lon - a.lon) * mPerDegLon;
      final by = (b.lat - a.lat) * mPerDegLat;
      final px = (lon - a.lon) * mPerDegLon;
      final py = (lat - a.lat) * mPerDegLat;

      final lenSq = bx * bx + by * by;
      final t = lenSq > 0 ? ((px * bx + py * by) / lenSq).clamp(0.0, 1.0) : 0.0;

      final projLat = a.lat + (b.lat - a.lat) * t;
      final projLon = a.lon + (b.lon - a.lon) * t;
      final projElev = (a.elev + (b.elev - a.elev) * t).round();

      final offTrackM = haversineMeters(lat, lon, projLat, projLon);
      if (offTrackM < bestOffTrack) {
        final segLen = b.cumDistM - a.cumDistM;
        bestIdx = i;
        bestTrackDist = a.cumDistM + segLen * t;
        bestOffTrack = offTrackM;
        bestProj = TrackPoint(lat: projLat, lon: projLon, elev: projElev, cumDistM: bestTrackDist);
      }
    }

    return SnapResult(
      segmentIndex: bestIdx,
      trackDistM: bestTrackDist,
      offTrackM: bestOffTrack,
      projected: bestProj,
    );
  }

  static FormationAnalysis analyzeFormation(
    List<MemberState> members,
    List<TrackPoint> trackPoints, {
    FormationConfig config = const FormationConfig(),
  }) {
    if (members.isEmpty) {
      return const FormationAnalysis(
        ordered: [],
        links: [],
        anomalies: [],
        totalSpreadM: 0,
        connectedCount: 0,
      );
    }

    final enriched = members.map((m) {
      final snap = snapToTrack(m.lat, m.lon, trackPoints);
      final isOffTrack = snap.offTrackM >= config.offTrackThresholdM;
      final isIdle = m.idleSec >= config.idleThresholdSec;
      final isLost = m.ageSec >= config.lostSignalSec;
      final hasActiveAlert = m.alertCode == AlertCode.sos ||
          m.alertCode == AlertCode.needHelp ||
          m.alertCode == AlertCode.lostTrail;

      return EnrichedMember(
        state: m,
        trackDistM: snap.trackDistM,
        offTrackM: snap.offTrackM.round(),
        isOffTrack: isOffTrack,
        isIdle: isIdle,
        isLost: isLost,
        hasActiveAlert: hasActiveAlert,
      );
    }).toList();

    enriched.sort((a, b) => b.trackDistM.compareTo(a.trackDistM));

    final links = <FormationLink>[];
    final anomalies = <FormationAnomaly>[];

    for (var i = 0; i < enriched.length; i++) {
      final cur = enriched[i];
      if (cur.hasActiveAlert) {
        anomalies.add(FormationAnomaly(
          type: AnomalyType.alert,
          memberId: cur.id,
          memberName: cur.name,
          value: cur.alertCode,
        ));
      }
      if (cur.isOffTrack) {
        anomalies.add(FormationAnomaly(
          type: AnomalyType.offTrack,
          memberId: cur.id,
          memberName: cur.name,
          value: cur.offTrackM,
        ));
      }
      if (cur.isIdle) {
        anomalies.add(FormationAnomaly(
          type: AnomalyType.idle,
          memberId: cur.id,
          memberName: cur.name,
          value: cur.idleSec,
        ));
      }
      if (cur.isLost) {
        anomalies.add(FormationAnomaly(
          type: AnomalyType.lostSignal,
          memberId: cur.id,
          memberName: cur.name,
          value: cur.ageSec,
        ));
      }

      if (i < enriched.length - 1) {
        final next = enriched[i + 1];
        final trailGapM = math.max(0, (cur.trackDistM - next.trackDistM).round());
        final straightGapM = haversineMeters(cur.lat, cur.lon, next.lat, next.lon).round();
        final elevDiffM = cur.elev - next.elev;
        final isGapAlert = trailGapM >= config.gapThresholdM;

        links.add(FormationLink(
          fromId: cur.id,
          toId: next.id,
          trailGapM: trailGapM,
          straightGapM: straightGapM,
          elevDiffM: elevDiffM,
          isGapAlert: isGapAlert,
        ));

        if (isGapAlert) {
          anomalies.add(FormationAnomaly(
            type: AnomalyType.formationGap,
            fromId: cur.id,
            toId: next.id,
            value: trailGapM,
          ));
        }
      }
    }

    final totalSpreadM = enriched.length >= 2
        ? math.max(0, (enriched.first.trackDistM - enriched.last.trackDistM).round())
        : 0;

    final leader = enriched.cast<EnrichedMember?>().firstWhere(
          (m) => m?.role == MemberRole.lead,
          orElse: () => enriched.first,
        );
    final sweeper = enriched.cast<EnrichedMember?>().firstWhere(
          (m) => m?.role == MemberRole.sweep,
          orElse: () => enriched.last,
        );
    final connectedCount = enriched.where((m) => !m.isLost).length;

    return FormationAnalysis(
      ordered: enriched,
      links: links,
      anomalies: anomalies,
      totalSpreadM: totalSpreadM,
      connectedCount: connectedCount,
      leader: leader,
      sweeper: sweeper,
    );
  }

  static ResponderGuidance _buildGuidance(
    MemberState responder,
    MemberState victim,
    List<TrackPoint> trackPoints,
  ) {
    final straightDistM = haversineMeters(responder.lat, responder.lon, victim.lat, victim.lon).round();
    final respSnap = snapToTrack(responder.lat, responder.lon, trackPoints);
    final vicSnap = snapToTrack(victim.lat, victim.lon, trackPoints);
    final trailDistM = (respSnap.trackDistM - vicSnap.trackDistM).abs().round();
    final elevDiffM = victim.elev - responder.elev;
    final bearingDeg = bearingDegrees(responder.lat, responder.lon, victim.lat, victim.lon).round();

    return ResponderGuidance(
      responderId: responder.id,
      responderName: responder.name,
      responderRole: responder.role,
      straightDistM: straightDistM,
      trailDistM: trailDistM,
      elevDiffM: elevDiffM,
      bearingDeg: bearingDeg,
      directionVi: cardinalDirectionVi(bearingDeg.toDouble()),
    );
  }

  static ResponderRouting findNearestResponder(
    int victimId,
    List<MemberState> members,
    List<TrackPoint> trackPoints, {
    int lostSignalSec = 180,
    int minBatteryPct = 10,
  }) {
    final victim = members.firstWhere(
      (m) => m.id == victimId,
      orElse: () => throw ArgumentError('Victim member $victimId not found'),
    );

    final leader = members.cast<MemberState?>().firstWhere(
          (m) => m != null && m.role == MemberRole.lead && m.id != victimId,
          orElse: () => null,
        );
    final leaderGuidance = leader != null ? _buildGuidance(leader, victim, trackPoints) : null;

    final reachableOthers = members.where(
      (m) => m.id != victimId && m.ageSec < lostSignalSec && m.alertCode != AlertCode.sos,
    ).toList();

    final healthy = reachableOthers.where((m) => m.batteryPct >= minBatteryPct).toList();
    final pool = healthy.isNotEmpty ? healthy : reachableOthers;

    if (pool.isEmpty) {
      return ResponderRouting(victim: victim, leader: leaderGuidance);
    }

    final ranked = pool.map((cand) => _buildGuidance(cand, victim, trackPoints)).toList()
      ..sort((a, b) => a.straightDistM.compareTo(b.straightDistM));

    return ResponderRouting(
      victim: victim,
      nearest: ranked.first,
      candidates: ranked.take(3).toList(),
      leader: leaderGuidance,
    );
  }
}

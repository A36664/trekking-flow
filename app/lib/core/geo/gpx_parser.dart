import 'dart:math' as math;
import 'geo_engine.dart';
import 'geo_models.dart';

/// Parses GPX files and compresses tracks for single-QR offline pairing.
class GpxParser {
  static final _trkNameRe = RegExp(
    r'<trk>\s*<name>([\s\S]*?)<\/name>',
    caseSensitive: false,
  );
  static final _metaNameRe = RegExp(
    r'<metadata>[\s\S]*?<name>([\s\S]*?)<\/name>',
    caseSensitive: false,
  );
  static final _trkptRe = RegExp(
    r'<trkpt\b([^>]*)>([\s\S]*?)<\/trkpt>|<trkpt\b([^>]*)\/>',
    caseSensitive: false,
  );
  static final _latRe = RegExp(r'''\blat\s*=\s*["']([^"']+)["']''', caseSensitive: false);
  static final _lonRe = RegExp(r'''\blon\s*=\s*["']([^"']+)["']''', caseSensitive: false);
  static final _eleRe = RegExp(r'<ele>\s*([^<\s]+)\s*<\/ele>', caseSensitive: false);

  static TrekTrack parse(String xmlString) {
    if (xmlString.trim().isEmpty) {
      throw const FormatException('GPX input must be a non-empty XML string');
    }

    final nameMatch = _trkNameRe.firstMatch(xmlString) ?? _metaNameRe.firstMatch(xmlString);
    final name = nameMatch?.group(1)?.trim() ?? 'Unnamed Track';

    final rawPoints = <TrackPoint>[];
    for (final match in _trkptRe.allMatches(xmlString)) {
      final attrs = match.group(1) ?? match.group(3) ?? '';
      final body = match.group(2) ?? '';
      final latM = _latRe.firstMatch(attrs);
      final lonM = _lonRe.firstMatch(attrs);
      if (latM == null || lonM == null) continue;

      final lat = double.tryParse(latM.group(1)!);
      final lon = double.tryParse(lonM.group(1)!);
      if (lat == null || lon == null || !lat.isFinite || !lon.isFinite) continue;

      final eleM = _eleRe.firstMatch(body);
      final elev = (eleM != null ? double.tryParse(eleM.group(1)!) : null) ?? 0.0;
      rawPoints.add(TrackPoint(lat: lat, lon: lon, elev: elev.round()));
    }

    if (rawPoints.isEmpty) {
      throw const FormatException('No valid <trkpt> coordinates found in GPX');
    }

    return buildTrackMetrics(name, rawPoints);
  }

  static TrekTrack buildTrackMetrics(String name, List<TrackPoint> rawPoints) {
    var cumDistM = 0.0;
    var elevGainM = 0;
    var elevLossM = 0;
    final points = <TrackPoint>[];

    for (var i = 0; i < rawPoints.length; i++) {
      final pt = rawPoints[i];
      if (i > 0) {
        final prev = rawPoints[i - 1];
        cumDistM += GeoEngine.haversineMeters(prev.lat, prev.lon, pt.lat, pt.lon);
        final dElev = pt.elev - prev.elev;
        if (dElev > 0) {
          elevGainM += dElev;
        } else {
          elevLossM += dElev.abs();
        }
      }
      points.add(TrackPoint(
        lat: pt.lat,
        lon: pt.lon,
        elev: pt.elev,
        cumDistM: cumDistM,
      ));
    }

    return TrekTrack(
      name: name,
      points: points,
      totalDistM: cumDistM.round(),
      elevGainM: elevGainM,
      elevLossM: elevLossM,
    );
  }

  static double _perpendicularDistanceMeters(TrackPoint p, TrackPoint a, TrackPoint b) {
    final meanLatRad = ((a.lat + b.lat) / 2) * GeoEngine.degToRad;
    const mPerDegLat = 111132.92;
    final mPerDegLon = 111412.84 * math.cos(meanLatRad);

    final bx = (b.lon - a.lon) * mPerDegLon;
    final by = (b.lat - a.lat) * mPerDegLat;
    final px = (p.lon - a.lon) * mPerDegLon;
    final py = (p.lat - a.lat) * mPerDegLat;

    final lenSq = bx * bx + by * by;
    if (lenSq == 0) return math.sqrt(px * px + py * py);

    final t = ((px * bx + py * by) / lenSq).clamp(0.0, 1.0);
    final dx = px - t * bx;
    final dy = py - t * by;
    return math.sqrt(dx * dx + dy * dy);
  }

  /// Douglas-Peucker simplification so a trail track fits comfortably inside one QR code.
  static List<TrackPoint> simplifyTrack(List<TrackPoint> points, {double toleranceMeters = 18}) {
    if (points.length <= 2) return List<TrackPoint>.from(points);

    var maxDist = 0.0;
    var splitIdx = 0;
    final first = points.first;
    final last = points.last;

    for (var i = 1; i < points.length - 1; i++) {
      final dist = _perpendicularDistanceMeters(points[i], first, last);
      if (dist > maxDist) {
        maxDist = dist;
        splitIdx = i;
      }
    }

    if (maxDist > toleranceMeters) {
      final left = simplifyTrack(points.sublist(0, splitIdx + 1), toleranceMeters: toleranceMeters);
      final right = simplifyTrack(points.sublist(splitIdx), toleranceMeters: toleranceMeters);
      return [...left.sublist(0, left.length - 1), ...right];
    }
    return [first, last];
  }

  /// Delta-encodes points at 1e-5 degree precision (~1.1 m) compatible with JS `encodeCompactTrack`.
  static String encodeCompactTrack(List<TrackPoint> points) {
    if (points.isEmpty) return '';
    var prevLat = 0;
    var prevLon = 0;
    var prevEle = 0;
    final parts = <String>[];

    for (final pt in points) {
      final iLat = (pt.lat * 1e5).round();
      final iLon = (pt.lon * 1e5).round();
      final iEle = pt.elev;
      parts.add('${iLat - prevLat},${iLon - prevLon},${iEle - prevEle}');
      prevLat = iLat;
      prevLon = iLon;
      prevEle = iEle;
    }
    return parts.join(';');
  }

  static TrekTrack decodeCompactTrack(String encoded, {String name = 'Shared QR Track'}) {
    if (encoded.isEmpty) {
      throw const FormatException('Empty compact track string');
    }
    var latAcc = 0;
    var lonAcc = 0;
    var eleAcc = 0;
    final raw = <TrackPoint>[];

    for (final seg in encoded.split(';')) {
      final nums = seg.split(',').map(int.tryParse).toList();
      if (nums.length != 3 || nums.any((n) => n == null)) {
        throw FormatException('Invalid compact track segment: $seg');
      }
      latAcc += nums[0]!;
      lonAcc += nums[1]!;
      eleAcc += nums[2]!;
      raw.add(TrackPoint(
        lat: latAcc / 1e5,
        lon: lonAcc / 1e5,
        elev: eleAcc,
      ));
    }
    return buildTrackMetrics(name, raw);
  }
}

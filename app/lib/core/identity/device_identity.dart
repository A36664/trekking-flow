import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../geo/geo_models.dart';
import '../geo/gpx_parser.dart';

class DeviceIdentity {
  const DeviceIdentity({
    required this.deviceId,
    required this.deviceFingerprint,
    required this.shortNum,
    required this.displayName,
    required this.role,
  });

  final String deviceId;
  final String deviceFingerprint;
  final int shortNum;
  final String displayName;
  final MemberRole role;

  DeviceIdentity copyWith({String? displayName, MemberRole? role}) {
    return DeviceIdentity(
      deviceId: deviceId,
      deviceFingerprint: deviceFingerprint,
      shortNum: shortNum,
      displayName: displayName ?? this.displayName,
      role: role ?? this.role,
    );
  }

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'deviceFingerprint': deviceFingerprint,
        'shortNum': shortNum,
        'displayName': displayName,
        'role': role.name,
      };

  factory DeviceIdentity.fromJson(Map<String, dynamic> json) {
    return DeviceIdentity(
      deviceId: json['deviceId'] as String,
      deviceFingerprint: json['deviceFingerprint'] as String,
      shortNum: json['shortNum'] as int,
      displayName: json['displayName'] as String,
      role: MemberRole.fromString(json['role'] as String?),
    );
  }
}

abstract class IdentityStore {
  Future<DeviceIdentity?> load();
  Future<void> save(DeviceIdentity identity);
}

class SharedPrefsIdentityStore implements IdentityStore {
  static const _storageKey = 'trekking_flow_device_identity_v1';

  @override
  Future<DeviceIdentity?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) return null;
    return DeviceIdentity.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  @override
  Future<void> save(DeviceIdentity identity) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, jsonEncode(identity.toJson()));
  }
}

class InMemoryIdentityStore implements IdentityStore {
  DeviceIdentity? _cached;

  @override
  Future<DeviceIdentity?> load() async => _cached;

  @override
  Future<void> save(DeviceIdentity identity) async {
    _cached = identity;
  }
}

class IdentityManager {
  IdentityManager(this._store, {Random? random}) : _random = random ?? Random.secure();

  final IdentityStore _store;
  final Random _random;

  List<int> _randomBytes(int length) {
    return List<int>.generate(length, (_) => _random.nextInt(256));
  }

  static String _toHex(List<int> bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  DeviceIdentity generate({
    String displayName = 'Thành viên',
    MemberRole role = MemberRole.mem,
  }) {
    final seed = _randomBytes(16);
    final digest = sha256.convert(seed).bytes;
    final fullHex = _toHex(digest.sublist(0, 16));
    final shortHex = fullHex.substring(0, 4).toUpperCase();
    final rawShort = ((digest[0] << 8) | digest[1]) & 0x7fff;
    final shortNum = rawShort == 0 ? 1001 : rawShort;

    return DeviceIdentity(
      deviceId: '#M-$shortHex',
      deviceFingerprint: fullHex,
      shortNum: shortNum,
      displayName: displayName,
      role: role,
    );
  }

  Future<DeviceIdentity> getOrCreate({
    String defaultName = 'Thành viên',
    MemberRole defaultRole = MemberRole.mem,
  }) async {
    final existing = await _store.load();
    if (existing != null) return existing;
    final created = generate(displayName: defaultName, role: defaultRole);
    await _store.save(created);
    return created;
  }

  Future<DeviceIdentity> updateProfile({
    required String displayName,
    required MemberRole role,
  }) async {
    final current = await getOrCreate(defaultName: displayName, defaultRole: role);
    final updated = current.copyWith(displayName: displayName, role: role);
    await _store.save(updated);
    return updated;
  }
}

class QrJoinPack {
  const QrJoinPack({
    required this.qrString,
    required this.byteLength,
    required this.simplifiedPointCount,
    required this.tripCode,
    required this.tripName,
    required this.leaderDeviceId,
    required this.mapPackId,
    required this.meshPskHex,
    required this.track,
  });

  final String qrString;
  final int byteLength;
  final int simplifiedPointCount;
  final String tripCode;
  final String tripName;
  final String leaderDeviceId;
  final String mapPackId;
  final String meshPskHex;
  final TrekTrack track;
}

class QrJoinCodec {
  static String _generatePskHex([Random? rng]) {
    final r = rng ?? Random.secure();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static QrJoinPack createQrJoinPack({
    required String tripCode,
    required String tripName,
    required String leaderDeviceId,
    required String mapPackId,
    required List<TrackPoint> trackPoints,
    double toleranceMeters = 25,
    String? pskHex,
  }) {
    final simplified = GpxParser.simplifyTrack(trackPoints, toleranceMeters: toleranceMeters);
    final compactTrack = GpxParser.encodeCompactTrack(simplified);
    final keyHex = pskHex ?? _generatePskHex();

    final payload = {
      'v': 1,
      'c': tripCode,
      'n': tripName,
      'l': leaderDeviceId,
      'm': mapPackId,
      'k': keyHex,
      't': compactTrack,
    };

    final jsonStr = jsonEncode(payload);
    final qrString = 'TF1:$jsonStr';

    return QrJoinPack(
      qrString: qrString,
      byteLength: utf8.encode(qrString).length,
      simplifiedPointCount: simplified.length,
      tripCode: tripCode,
      tripName: tripName,
      leaderDeviceId: leaderDeviceId,
      mapPackId: mapPackId,
      meshPskHex: keyHex,
      track: GpxParser.buildTrackMetrics(tripName, simplified),
    );
  }

  static QrJoinPack parseQrJoinPack(String qrString) {
    if (!qrString.startsWith('TF1:')) {
      throw const FormatException('Invalid TrekkingFlow QR prefix');
    }
    final decoded = jsonDecode(qrString.substring(4));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Malformed QR join JSON');
    }
    final version = decoded['v'];
    final tripCode = decoded['c'] as String?;
    final tripName = (decoded['n'] as String?) ?? tripCode;
    final leaderDeviceId = decoded['l'] as String?;
    final mapPackId = (decoded['m'] as String?) ?? 'default';
    final pskHex = decoded['k'] as String?;
    final compactTrack = decoded['t'] as String?;

    if (version != 1 || tripCode == null || pskHex == null || compactTrack == null || leaderDeviceId == null) {
      throw const FormatException('Incomplete QR join pack');
    }

    final track = GpxParser.decodeCompactTrack(compactTrack, name: tripName!);
    return QrJoinPack(
      qrString: qrString,
      byteLength: utf8.encode(qrString).length,
      simplifiedPointCount: track.points.length,
      tripCode: tripCode,
      tripName: tripName,
      leaderDeviceId: leaderDeviceId,
      mapPackId: mapPackId,
      meshPskHex: pskHex,
      track: track,
    );
  }
}

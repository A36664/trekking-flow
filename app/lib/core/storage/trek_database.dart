import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import '../geo/geo_models.dart';

class TripRecord {
  const TripRecord({
    required this.tripCode,
    required this.tripName,
    required this.leaderDeviceId,
    required this.mapPackId,
    required this.meshPskHex,
    required this.compactTrack,
    required this.createdAtMs,
  });

  final String tripCode;
  final String tripName;
  final String leaderDeviceId;
  final String mapPackId;
  final String meshPskHex;
  final String compactTrack;
  final int createdAtMs;

  Map<String, Object?> toMap() => {
        'trip_code': tripCode,
        'trip_name': tripName,
        'leader_device_id': leaderDeviceId,
        'map_pack_id': mapPackId,
        'mesh_psk_hex': meshPskHex,
        'compact_track': compactTrack,
        'created_at_ms': createdAtMs,
      };

  factory TripRecord.fromMap(Map<String, Object?> map) {
    return TripRecord(
      tripCode: map['trip_code'] as String,
      tripName: map['trip_name'] as String,
      leaderDeviceId: map['leader_device_id'] as String,
      mapPackId: map['map_pack_id'] as String,
      meshPskHex: map['mesh_psk_hex'] as String,
      compactTrack: map['compact_track'] as String,
      createdAtMs: map['created_at_ms'] as int,
    );
  }
}

class AlertLogEntry {
  const AlertLogEntry({
    this.id,
    required this.tripCode,
    required this.senderId,
    required this.senderName,
    required this.alertCode,
    required this.targetResponderId,
    required this.leaderId,
    required this.lat,
    required this.lon,
    required this.elev,
    required this.ackMask,
    this.responderGoingId,
    required this.createdAtMs,
  });

  final int? id;
  final String tripCode;
  final int senderId;
  final String senderName;
  final int alertCode;
  final int targetResponderId;
  final int leaderId;
  final double lat;
  final double lon;
  final int elev;
  final int ackMask;
  final int? responderGoingId;
  final int createdAtMs;

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'trip_code': tripCode,
        'sender_id': senderId,
        'sender_name': senderName,
        'alert_code': alertCode,
        'target_responder_id': targetResponderId,
        'leader_id': leaderId,
        'lat': lat,
        'lon': lon,
        'elev': elev,
        'ack_mask': ackMask,
        'responder_going_id': responderGoingId,
        'created_at_ms': createdAtMs,
      };

  factory AlertLogEntry.fromMap(Map<String, Object?> map) {
    return AlertLogEntry(
      id: map['id'] as int?,
      tripCode: map['trip_code'] as String,
      senderId: map['sender_id'] as int,
      senderName: map['sender_name'] as String,
      alertCode: map['alert_code'] as int,
      targetResponderId: map['target_responder_id'] as int,
      leaderId: map['leader_id'] as int,
      lat: (map['lat'] as num).toDouble(),
      lon: (map['lon'] as num).toDouble(),
      elev: map['elev'] as int,
      ackMask: map['ack_mask'] as int,
      responderGoingId: map['responder_going_id'] as int?,
      createdAtMs: map['created_at_ms'] as int,
    );
  }
}

/// One row of the field-test packet journal (TX / RX / relay), exported after a trip.
class PacketLogRecord {
  const PacketLogRecord({
    this.id,
    required this.tripCode,
    required this.timestampMs,
    required this.direction,
    required this.type,
    required this.fromLabel,
    required this.byteCount,
    required this.hex,
    this.rssi,
    this.hopsRemaining,
    required this.transport,
  });

  final int? id;
  final String tripCode;
  final int timestampMs;
  final String direction;
  final String type;
  final String fromLabel;
  final int byteCount;
  final String hex;
  final int? rssi;
  final int? hopsRemaining;
  final String transport;

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'trip_code': tripCode,
        'ts_ms': timestampMs,
        'direction': direction,
        'type': type,
        'from_label': fromLabel,
        'byte_count': byteCount,
        'hex': hex,
        'rssi': rssi,
        'hops_remaining': hopsRemaining,
        'transport': transport,
      };

  factory PacketLogRecord.fromMap(Map<String, Object?> map) {
    return PacketLogRecord(
      id: map['id'] as int?,
      tripCode: map['trip_code'] as String,
      timestampMs: map['ts_ms'] as int,
      direction: map['direction'] as String,
      type: map['type'] as String,
      fromLabel: map['from_label'] as String,
      byteCount: map['byte_count'] as int,
      hex: map['hex'] as String,
      rssi: map['rssi'] as int?,
      hopsRemaining: map['hops_remaining'] as int?,
      transport: map['transport'] as String,
    );
  }

  Map<String, Object?> toJson() => {
        'ts': timestampMs,
        'iso': DateTime.fromMillisecondsSinceEpoch(timestampMs).toIso8601String(),
        'dir': direction,
        'type': type,
        'from': fromLabel,
        'bytes': byteCount,
        'rssi': rssi,
        'hopsLeft': hopsRemaining,
        'transport': transport,
        'hex': hex,
      };
}

/// Offline SQLite persistence for trip config, last-known member coordinates, alerts,
/// resume state (survives crash / reboot) and the field-test packet journal.
class TrekDatabase {
  TrekDatabase({this.defaultPath, this.defaultFactory});

  /// Used by [open] when no explicit path / factory is passed (tests inject FFI + temp file).
  final String? defaultPath;
  final DatabaseFactory? defaultFactory;

  Database? _db;

  static const int schemaVersion = 2;

  static Future<void> _createV2Tables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_state (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS packet_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        trip_code TEXT NOT NULL,
        ts_ms INTEGER NOT NULL,
        direction TEXT NOT NULL,
        type TEXT NOT NULL,
        from_label TEXT NOT NULL,
        byte_count INTEGER NOT NULL,
        hex TEXT NOT NULL,
        rssi INTEGER,
        hops_remaining INTEGER,
        transport TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_packet_log_trip_ts ON packet_log (trip_code, ts_ms)',
    );
  }

  bool get isOpen => _db != null;

  Future<void> open({String? dbPath, DatabaseFactory? factory}) async {
    if (_db != null) return;
    final activeFactory = factory ?? defaultFactory ?? databaseFactory;
    final resolvedPath =
        dbPath ?? defaultPath ?? p.join(await getDatabasesPath(), 'trekking_flow.db');

    _db = await activeFactory.openDatabase(
      resolvedPath,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) await _createV2Tables(db);
        },
        onCreate: (db, version) async {
          await _createV2Tables(db);
          await db.execute('''
            CREATE TABLE trips (
              trip_code TEXT PRIMARY KEY,
              trip_name TEXT NOT NULL,
              leader_device_id TEXT NOT NULL,
              map_pack_id TEXT NOT NULL,
              mesh_psk_hex TEXT NOT NULL,
              compact_track TEXT NOT NULL,
              created_at_ms INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE members (
              trip_code TEXT NOT NULL,
              member_id INTEGER NOT NULL,
              name TEXT NOT NULL,
              role_code INTEGER NOT NULL,
              lat REAL NOT NULL,
              lon REAL NOT NULL,
              elev INTEGER NOT NULL,
              battery_pct INTEGER NOT NULL,
              idle_sec INTEGER NOT NULL,
              last_seen_ms INTEGER NOT NULL,
              alert_code INTEGER NOT NULL,
              PRIMARY KEY (trip_code, member_id)
            )
          ''');
          await db.execute('''
            CREATE TABLE alerts (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              trip_code TEXT NOT NULL,
              sender_id INTEGER NOT NULL,
              sender_name TEXT NOT NULL,
              alert_code INTEGER NOT NULL,
              target_responder_id INTEGER NOT NULL,
              leader_id INTEGER NOT NULL,
              lat REAL NOT NULL,
              lon REAL NOT NULL,
              elev INTEGER NOT NULL,
              ack_mask INTEGER NOT NULL,
              responder_going_id INTEGER,
              created_at_ms INTEGER NOT NULL
            )
          ''');
        },
      ),
    );
  }

  Database get _database {
    final db = _db;
    if (db == null) {
      throw StateError('TrekDatabase.open() must be called before querying.');
    }
    return db;
  }

  Future<void> saveTrip(TripRecord trip) async {
    await _database.insert(
      'trips',
      trip.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<TripRecord?> getLatestTrip() async {
    final rows = await _database.query(
      'trips',
      orderBy: 'created_at_ms DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return TripRecord.fromMap(rows.first);
  }

  Future<void> upsertMembers(String tripCode, List<MemberState> members) async {
    final batch = _database.batch();
    for (final m in members) {
      batch.insert(
        'members',
        {
          'trip_code': tripCode,
          'member_id': m.id,
          'name': m.name,
          'role_code': m.role.code,
          'lat': m.lat,
          'lon': m.lon,
          'elev': m.elev,
          'battery_pct': m.batteryPct,
          'idle_sec': m.idleSec,
          'last_seen_ms': m.lastSeenMs,
          'alert_code': m.alertCode,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<MemberState>> getMembers(String tripCode, {int? nowMs}) async {
    final rows = await _database.query(
      'members',
      where: 'trip_code = ?',
      whereArgs: [tripCode],
      orderBy: 'member_id ASC',
    );
    final currentMs = nowMs ?? DateTime.now().millisecondsSinceEpoch;

    return rows.map((r) {
      final lastSeen = r['last_seen_ms'] as int;
      final ageSec = lastSeen > 0 && currentMs >= lastSeen
          ? ((currentMs - lastSeen) / 1000).round()
          : 0;
      return MemberState(
        id: r['member_id'] as int,
        name: r['name'] as String,
        role: MemberRole.fromCode(r['role_code'] as int),
        lat: (r['lat'] as num).toDouble(),
        lon: (r['lon'] as num).toDouble(),
        elev: r['elev'] as int,
        batteryPct: r['battery_pct'] as int,
        idleSec: r['idle_sec'] as int,
        lastSeenMs: lastSeen,
        ageSec: ageSec,
        alertCode: r['alert_code'] as int,
      );
    }).toList();
  }

  Future<int> insertAlert(AlertLogEntry entry) async {
    return _database.insert('alerts', entry.toMap());
  }

  Future<void> updateAlertAck(int alertId, int ackMask) async {
    await _database.update(
      'alerts',
      {'ack_mask': ackMask},
      where: 'id = ?',
      whereArgs: [alertId],
    );
  }

  Future<void> markResponderGoing(int alertId, int responderId) async {
    await _database.update(
      'alerts',
      {'responder_going_id': responderId},
      where: 'id = ?',
      whereArgs: [alertId],
    );
  }

  Future<List<AlertLogEntry>> getAlerts(String tripCode) async {
    final rows = await _database.query(
      'alerts',
      where: 'trip_code = ?',
      whereArgs: [tripCode],
      orderBy: 'created_at_ms DESC, id DESC',
    );
    return rows.map(AlertLogEntry.fromMap).toList();
  }

  Future<TripRecord?> getTrip(String tripCode) async {
    final rows = await _database.query(
      'trips',
      where: 'trip_code = ?',
      whereArgs: [tripCode],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return TripRecord.fromMap(rows.first);
  }

  // ---- Resume state (key/value) ----

  Future<void> setState(String key, String? value) async {
    if (value == null) {
      await _database.delete('app_state', where: 'key = ?', whereArgs: [key]);
      return;
    }
    await _database.insert(
      'app_state',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> setStates(Map<String, String?> values) async {
    final batch = _database.batch();
    values.forEach((key, value) {
      if (value == null) {
        batch.delete('app_state', where: 'key = ?', whereArgs: [key]);
      } else {
        batch.insert(
          'app_state',
          {'key': key, 'value': value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
    await batch.commit(noResult: true);
  }

  Future<Map<String, String>> getAllStates() async {
    final rows = await _database.query('app_state');
    return {for (final r in rows) r['key'] as String: r['value'] as String};
  }

  // ---- Packet journal ----

  Future<void> insertPacketLogs(List<PacketLogRecord> records) async {
    if (records.isEmpty) return;
    final batch = _database.batch();
    for (final r in records) {
      batch.insert('packet_log', r.toMap());
    }
    await batch.commit(noResult: true);
  }

  Future<List<PacketLogRecord>> getPacketLogs(String tripCode, {int? limit}) async {
    final rows = await _database.query(
      'packet_log',
      where: 'trip_code = ?',
      whereArgs: [tripCode],
      orderBy: 'ts_ms ASC, id ASC',
      limit: limit,
    );
    return rows.map(PacketLogRecord.fromMap).toList();
  }

  Future<int> countPacketLogs(String tripCode) async {
    final res = await _database.rawQuery(
      'SELECT COUNT(*) AS c FROM packet_log WHERE trip_code = ?',
      [tripCode],
    );
    return (res.first['c'] as int?) ?? 0;
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}

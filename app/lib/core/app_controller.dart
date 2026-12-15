import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:sqflite/sqflite.dart';
import 'alarm/alarm_bridge.dart';
import 'background/adaptive_polling.dart';
import 'background/device_telemetry_service.dart';
import 'background/trek_foreground_service.dart';
import 'geo/geo_engine.dart';
import 'geo/geo_models.dart';
import 'geo/gpx_parser.dart';
import 'identity/device_identity.dart';
import 'storage/local_map_share_server.dart';
import 'storage/mbtiles_tile_provider.dart';
import 'storage/offline_pack_manager.dart';
import 'storage/trek_database.dart';
import 'transport/ble_transport.dart';
import 'transport/mesh_transport.dart';
import 'transport/meshtastic_transport.dart';
import 'transport/packet_codec.dart';
import 'transport/sim_transport.dart';

enum TransportMode {
  sim('Giả lập 16'),
  bleMesh('BLE máy↔máy'),
  loraMeshtastic('LoRa Meshtastic');

  const TransportMode(this.labelVi);
  final String labelVi;
}

class PreTripDiagnosticItem {
  const PreTripDiagnosticItem({
    required this.title,
    required this.detail,
    required this.ok,
  });

  final String title;
  final String detail;
  final bool ok;
}

/// Re-sends one of OUR alert packets (new seq each time so every relay floods it again)
/// until it is acknowledged, or for a fixed number of repeats.
class _AlertRetryJob {
  _AlertRetryJob({
    required this.alertCode,
    required this.targetResponderId,
    required this.leaderId,
    required this.ackMask,
    required this.startedMs,
    this.maxSends,
    this.fixedLat,
    this.fixedLon,
    this.fixedElev,
  });

  final int alertCode;
  final int targetResponderId;
  final int leaderId;
  int ackMask;
  final int startedMs;

  /// null = keep retrying until ACKed (SOS / cần hỗ trợ).
  final int? maxSends;
  final double? fixedLat;
  final double? fixedLon;
  final int? fixedElev;
  int sends = 1;
  bool responderGoing = false;

  bool get needsAck => maxSends == null;

  bool get fullyAcked {
    final leaderOk = leaderId <= 0 || PacketCodec.hasAckBit(ackMask, leaderId);
    final nearestOk = targetResponderId <= 0 || PacketCodec.hasAckBit(ackMask, targetResponderId);
    return (leaderOk && nearestOk) || responderGoing;
  }
}

class TrekAppController extends ChangeNotifier {
  TrekAppController({
    IdentityStore? identityStore,
    this.database,
    SimTransport? simTransport,
    BleTransport? bleTransport,
    MeshtasticTransport? meshtasticTransport,
    TelemetryProvider? telemetryProvider,
    ForegroundServiceBridge? foregroundController,
    AdaptivePollingEngine? adaptivePolling,
    OfflinePackManager? packManager,
    LocalMapShareServer? shareServer,
    AlarmBridge? alarmBridge,
    Future<bool> Function()? bluetoothPermissionRequester,
    this.alertRetryInterval = const Duration(seconds: 8),
    this.alertRetrySlowInterval = const Duration(seconds: 30),
    this.alertRetryFastPhase = const Duration(minutes: 3),
    this.formationAlarmCooldown = const Duration(seconds: 60),
  })  : _identityManager = IdentityManager(identityStore ?? SharedPrefsIdentityStore()),
        _sim = simTransport ?? SimTransport(),
        _ble = bleTransport ?? BleTransport(),
        _lora = meshtasticTransport ?? MeshtasticTransport(),
        _telemetry = telemetryProvider ?? HardwareTelemetryProvider(),
        _foreground = foregroundController ?? TrekForegroundController(),
        _adaptivePolling = adaptivePolling ?? AdaptivePollingEngine(),
        _packManager = packManager ?? OfflinePackManager(),
        _shareServer = shareServer ?? LocalMapShareServer(),
        _alarm = alarmBridge ?? MethodChannelAlarmBridge(),
        _requestBtPermissions = bluetoothPermissionRequester ?? _defaultRequestBtPermissions {
    // One sequence space per member id: ACKs generated inside BleTransport must never
    // collide with alerts/positions sent by this controller (receivers dedup on seq).
    _ble.seqProvider = _nextSeq;
  }

  static const int sosAlarmId = 7101;
  static const int formationAlarmId = 7102;
  static const int radioAlarmId = 7103;
  static const int conflictAlarmId = 7104;

  final IdentityManager _identityManager;
  final TrekDatabase? database;
  final SimTransport _sim;
  final BleTransport _ble;
  final MeshtasticTransport _lora;
  final TelemetryProvider _telemetry;
  final ForegroundServiceBridge _foreground;
  final AdaptivePollingEngine _adaptivePolling;
  final OfflinePackManager _packManager;
  final LocalMapShareServer _shareServer;
  final AlarmBridge _alarm;
  final Future<bool> Function() _requestBtPermissions;

  final Duration alertRetryInterval;
  final Duration alertRetrySlowInterval;
  final Duration alertRetryFastPhase;
  final Duration formationAlarmCooldown;

  StreamSubscription<List<MemberState>>? _membersSub;
  StreamSubscription<ActiveAlertState?>? _alertSub;
  StreamSubscription<PacketLogItem>? _logSub;
  StreamSubscription<PositionSample>? _posSub;
  StreamSubscription<double?>? _headSub;
  StreamSubscription<bool>? _radioSub;
  StreamSubscription<int>? _conflictSub;
  Timer? _simPlayTimer;
  Timer? _retryTimer;
  Timer? _logFlushTimer;
  Timer? _membersPersistTimer;
  _AlertRetryJob? _retryJob;

  // Alarm bookkeeping
  String? _alarmedAlertKey;
  bool _alarmRinging = false;
  final Map<String, int> _notifiedAnomalyAtMs = {};
  int _lastFormationAlarmMs = 0;
  int _lastConflictAlarmMs = 0;

  // Mesh health
  bool _bluetoothOff = false;
  int? _memberIdConflict;

  // Persistence bookkeeping
  final List<PacketLogRecord> _pendingPacketLogs = [];
  int _sessionPacketCount = 0;
  int _lastMembersPersistMs = 0;
  String? _persistedAlertKey;
  int? _persistedAlertId;
  int _persistedAlertAckMask = 0;
  int? _persistedResponderGoing;
  bool _restoredFromSavedTrip = false;
  Future<void>? _resumeFuture;
  Map<String, String> _savedState = const {};

  bool _initialized = false;
  bool _sunlightMode = false;
  int _activeTab = 0;
  int _selfMemberId = 8;
  double? _deviceHeadingDeg;
  bool _pingActive = false;
  TransportMode _transportMode = TransportMode.sim;

  bool _useRealTelemetry = false;
  TelemetryPermissionStatus? _permissionStatus;
  PositionSample? _lastRealGps;
  int? _realBatteryPct;
  String? _lastBroadcastReason;

  /// Random start so packets sent after an app restart are not dropped by other phones'
  /// 180 s dedup cache (which still remembers the previous run's low seq numbers).
  int _seqCounter = 1 + Random().nextInt(0xfff0);

  int _nextSeq() {
    final s = _seqCounter & 0xffff;
    _seqCounter = (_seqCounter + 1) & 0xffff;
    return s == 0 ? _nextSeq() : s;
  }

  late DeviceIdentity _identity;
  late TrekSession _session;
  FormationAnalysis _formation = const FormationAnalysis(
    ordered: [],
    links: [],
    anomalies: [],
    totalSpreadM: 0,
    connectedCount: 0,
  );
  ActiveAlertState? _activeAlert;
  QrJoinPack? _leaderQrPack;
  final List<PacketLogItem> _recentPackets = [];
  String? _localTilesDir;
  String? _currentGpxXml;
  MbtilesMapArchive? _mbtilesArchive;
  double _wifiDownloadProgress = 0;
  String? _statusMessage;

  bool get initialized => _initialized;
  bool get sunlightMode => _sunlightMode;
  int get activeTab => _activeTab;
  int get selfMemberId => _selfMemberId;
  double? get deviceHeadingDeg => _deviceHeadingDeg;
  bool get pingActive => _pingActive;
  bool get isSimPlaying => _simPlayTimer != null;
  int get elapsedSec => _sim.elapsedSec;
  TransportMode get transportMode => _transportMode;
  bool get isLoraConnected => _lora.link.isConnected;
  String? get loraDeviceName => _lora.link.connectedDeviceName;

  bool get useRealTelemetry => _useRealTelemetry;
  TelemetryPermissionStatus? get permissionStatus => _permissionStatus;
  PositionSample? get lastRealGps => _lastRealGps;
  int? get realBatteryPct => _realBatteryPct;
  String? get lastBroadcastReason => _lastBroadcastReason;

  DeviceIdentity get identity => _identity;
  TrekSession get session => _session;
  TrekTrack get track => _session.track;
  FormationAnalysis get formation => _formation;
  ActiveAlertState? get activeAlert => _activeAlert;
  QrJoinPack? get leaderQrPack => _leaderQrPack;
  List<PacketLogItem> get recentPackets => List.unmodifiable(_recentPackets);
  String? get localTilesDir => _localTilesDir;
  MbtilesMapArchive? get mbtilesArchive => _mbtilesArchive;
  bool get isShareServerRunning => _shareServer.isRunning;
  String? get shareServerUrl => _shareServer.shareUrl;
  String? get shareServerQr => _shareServer.shareQrString;
  double get wifiDownloadProgress => _wifiDownloadProgress;
  String? get statusMessage => _statusMessage;

  /// SOS alarm currently ringing on this phone (user can silence it).
  bool get isAlarmRinging => _alarmRinging;

  /// BLE mode is selected but the phone's Bluetooth is switched off → no mesh contact.
  bool get bluetoothOff => _bluetoothOff;

  /// Another phone in range broadcasts with OUR member number.
  int? get memberIdConflict => _memberIdConflict;

  /// Our own alert is still being re-broadcast waiting for ACK.
  bool get isRetryingAlert => _retryJob != null;
  int get alertRetrySends => _retryJob?.sends ?? 0;

  /// Packets journaled this session (TX + RX + relay), for the export card.
  int get sessionPacketCount => _sessionPacketCount;

  /// True when the current trip was restored from the on-device database at launch.
  bool get restoredFromSavedTrip => _restoredFromSavedTrip;

  /// Completes when post-launch resume (BLE mode, GPS) has finished.
  Future<void> get resumeDone => _resumeFuture ?? Future<void>.value();

  MeshTransport get _activeTransport => switch (_transportMode) {
        TransportMode.sim => _sim,
        TransportMode.bleMesh => _ble,
        TransportMode.loraMeshtastic => _lora,
      };

  static Future<bool> _defaultRequestBtPermissions() async {
    if (defaultTargetPlatform != TargetPlatform.android) return true;
    final scan = await Permission.bluetoothScan.request();
    final connect = await Permission.bluetoothConnect.request();
    final adv = await Permission.bluetoothAdvertise.request();
    // Needed for the SOS alarm notification (Android 13+). Not fatal if denied:
    // the native side still vibrates as a backup.
    await Permission.notification.request();
    return scan.isGranted && connect.isGranted && adv.isGranted;
  }

  EnrichedMember? get selfMember {
    for (final m in _formation.ordered) {
      if (m.id == _selfMemberId) return m;
    }
    return _formation.ordered.isNotEmpty ? _formation.ordered.first : null;
  }

  Future<void> initialize({TrekTrack? initialTrack}) async {
    if (_initialized) return;

    _identity = await _identityManager.getOrCreate(
      defaultName: 'Tuấn (áo xanh)',
      defaultRole: MemberRole.mem,
    );

    // ---- Load resume state saved before a crash / reboot / swipe-kill ----
    if (database != null) {
      try {
        await database!.open();
        _savedState = await database!.getAllStates();
      } catch (e) {
        debugPrint('TrekDatabase open failed: $e');
        _savedState = const {};
      }
    }

    final savedMemberId = int.tryParse(_savedState['self_member_id'] ?? '');
    if (savedMemberId != null && savedMemberId > 0 && savedMemberId < 256) {
      _selfMemberId = savedMemberId;
    }

    QrJoinPack? restoredPack;
    final savedQr = _savedState['session_qr'];
    if (savedQr != null) {
      try {
        restoredPack = QrJoinCodec.parseQrJoinPack(savedQr);
      } catch (e) {
        debugPrint('Saved session QR unreadable, starting fresh: $e');
      }
    }

    TrekTrack? restoredTrack;
    final savedGpx = _savedState['gpx_xml'];
    if (restoredPack != null && savedGpx != null) {
      try {
        restoredTrack = GpxParser.parse(savedGpx);
        _currentGpxXml = savedGpx;
      } catch (_) {}
    }

    late final QrJoinPack qr;
    late final TrekTrack loadedTrack;
    if (restoredPack != null) {
      qr = restoredPack;
      loadedTrack = restoredTrack ?? restoredPack.track;
      _restoredFromSavedTrip = true;
    } else {
      if (initialTrack != null) {
        loadedTrack = initialTrack;
      } else {
        _currentGpxXml = await rootBundle.loadString('assets/tracks/ta-nang-sample.gpx');
        loadedTrack = GpxParser.parse(_currentGpxXml!);
      }
      qr = QrJoinCodec.createQrJoinPack(
        tripCode: 'TN-1412',
        tripName: loadedTrack.name,
        leaderDeviceId: _identity.deviceId,
        mapPackId: 'ta-nang-v1',
        trackPoints: loadedTrack.points,
      );
    }
    _leaderQrPack = qr;

    _session = TrekSession(
      tripCode: qr.tripCode,
      meshPskHex: qr.meshPskHex,
      selfMemberId: _selfMemberId,
      track: loadedTrack,
    );

    await _persistSession();

    _radioSub = _ble.radioEnabledStream.listen(_onBleRadioState);
    _conflictSub = _ble.memberIdConflictStream.listen(_onMemberIdConflict);

    await _bindAndStartTransport();
    _initialized = true;
    if (_restoredFromSavedTrip) {
      _statusMessage = 'Đã khôi phục đoàn ${_session.tripCode} (#$_selfMemberId) sau khi mở lại app';
    }
    notifyListeners();

    // Re-enable BLE / GPS / offline map in the background so the UI shows immediately.
    if (_restoredFromSavedTrip) {
      _resumeFuture = _resumeRuntimeState();
    }
  }

  Future<void> _resumeRuntimeState() async {
    final saved = _savedState;

    final mbPath = saved['mbtiles_path'];
    if (mbPath != null && File(mbPath).existsSync()) {
      try {
        await loadMbtilesFromPath(mbPath);
      } catch (e) {
        debugPrint('Restore mbtiles failed: $e');
      }
    }

    final savedMode = TransportMode.values.where((m) => m.name == saved['transport_mode']).firstOrNull;
    if (savedMode == TransportMode.bleMesh) {
      await setTransportMode(TransportMode.bleMesh);
      if (_transportMode == TransportMode.bleMesh && database != null) {
        try {
          final lastKnown = await database!.getMembers(_session.tripCode);
          final others = lastKnown.where((m) => m.id != _selfMemberId).toList();
          if (others.isNotEmpty) {
            _ble.seedMemberMetadata(others);
            _onMembersUpdated(_ble.currentMembers);
          }
        } catch (_) {}
      }
    } else if (savedMode == TransportMode.loraMeshtastic) {
      _statusMessage = 'Đã khôi phục đoàn ${_session.tripCode} · Hãy kết nối lại cục LoRa Meshtastic';
    }

    if (saved['real_telemetry'] == '1') {
      try {
        await toggleRealTelemetry(true);
      } catch (e) {
        debugPrint('Restore GPS failed: $e');
      }
    }

    _statusMessage = 'Đã khôi phục đoàn ${_session.tripCode} (#$_selfMemberId · ${_transportMode.labelVi})';
    notifyListeners();
  }

  Future<void> _bindAndStartTransport() async {
    await _membersSub?.cancel();
    await _alertSub?.cancel();
    await _logSub?.cancel();

    final t = _activeTransport;
    _membersSub = t.membersStream.listen(_onMembersUpdated);
    _alertSub = t.activeAlertStream.listen(_onActiveAlert);
    _logSub = t.packetLogStream.listen(_onPacketLog);

    await t.start(_session);
    _onMembersUpdated(t.currentMembers);
  }

  /// Restarts the active transport with the current [_session] (new PSK / member id / track).
  Future<void> _restartActiveTransport() async {
    await _activeTransport.start(_session);
    _onMembersUpdated(_activeTransport.currentMembers);
  }

  // ---------------------------------------------------------------------------
  // Persistence (resume after crash + field-test journal)
  // ---------------------------------------------------------------------------

  Future<void> _saveStates(Map<String, String?> values) async {
    final db = database;
    if (db == null || !db.isOpen) return;
    try {
      await db.setStates(values);
    } catch (e) {
      debugPrint('Persist state failed: $e');
    }
  }

  /// Saves the current trip (PSK, track, member number) so a restart rejoins the same mesh.
  Future<void> _persistSession() async {
    final db = database;
    if (db == null || !db.isOpen) return;
    final qr = _leaderQrPack;
    if (qr == null) return;
    try {
      final existing = await db.getTrip(qr.tripCode);
      await db.saveTrip(TripRecord(
        tripCode: qr.tripCode,
        tripName: qr.tripName,
        leaderDeviceId: qr.leaderDeviceId,
        mapPackId: qr.mapPackId,
        meshPskHex: qr.meshPskHex,
        compactTrack: GpxParser.encodeCompactTrack(
          GpxParser.simplifyTrack(_session.track.points, toleranceMeters: 25),
        ),
        createdAtMs: existing?.meshPskHex == qr.meshPskHex
            ? existing!.createdAtMs
            : DateTime.now().millisecondsSinceEpoch,
      ));
    } catch (e) {
      debugPrint('Persist trip failed: $e');
    }
    await _saveStates({
      'session_qr': qr.qrString,
      'self_member_id': '$_selfMemberId',
      'gpx_xml': _currentGpxXml,
    });
  }

  void _onPacketLog(PacketLogItem item) {
    _recentPackets.insert(0, item);
    if (_recentPackets.length > 20) _recentPackets.removeLast();

    if (_transportMode != TransportMode.sim) {
      _sessionPacketCount++;
      if (database != null) {
        _pendingPacketLogs.add(PacketLogRecord(
          tripCode: _session.tripCode,
          timestampMs: item.timestampMs ?? DateTime.now().millisecondsSinceEpoch,
          direction: item.direction.name,
          type: item.type,
          fromLabel: item.fromLabel,
          byteCount: item.byteCount,
          hex: item.hex,
          rssi: item.rssi,
          hopsRemaining: item.hopsRemaining,
          transport: _transportMode.name,
        ));
        _logFlushTimer ??= Timer(const Duration(seconds: 5), () {
          _logFlushTimer = null;
          unawaited(_flushPacketLogs());
        });
      }
    }
    notifyListeners();
  }

  Future<void> _flushPacketLogs() async {
    final db = database;
    if (db == null || !db.isOpen || _pendingPacketLogs.isEmpty) return;
    final batch = List<PacketLogRecord>.of(_pendingPacketLogs);
    _pendingPacketLogs.clear();
    try {
      await db.insertPacketLogs(batch);
    } catch (e) {
      debugPrint('Persist packet log failed: $e');
    }
  }

  Future<void> _persistAlertChange(ActiveAlertState? alert) async {
    final db = database;
    if (db == null || !db.isOpen || _transportMode == TransportMode.sim) return;
    if (alert == null) {
      _persistedAlertKey = null;
      _persistedAlertId = null;
      return;
    }
    final pkt = alert.packet;
    final key = '${_session.tripCode}:${pkt.senderId}:${pkt.alertCode}';
    try {
      if (key != _persistedAlertKey || _persistedAlertId == null) {
        _persistedAlertKey = key;
        _persistedAlertAckMask = pkt.ackMask;
        _persistedResponderGoing = alert.responderGoingId;
        _persistedAlertId = await db.insertAlert(AlertLogEntry(
          tripCode: _session.tripCode,
          senderId: pkt.senderId,
          senderName: alert.senderName,
          alertCode: pkt.alertCode,
          targetResponderId: pkt.targetResponderId,
          leaderId: pkt.leaderId,
          lat: pkt.lat,
          lon: pkt.lon,
          elev: pkt.elev,
          ackMask: pkt.ackMask,
          responderGoingId: alert.responderGoingId,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
        ));
        return;
      }
      final id = _persistedAlertId!;
      if (pkt.ackMask != _persistedAlertAckMask) {
        _persistedAlertAckMask = pkt.ackMask;
        await db.updateAlertAck(id, pkt.ackMask);
      }
      if (alert.responderGoingId != null && alert.responderGoingId != _persistedResponderGoing) {
        _persistedResponderGoing = alert.responderGoingId;
        await db.markResponderGoing(id, alert.responderGoingId!);
      }
    } catch (e) {
      debugPrint('Persist alert failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Alerts: alarms, retries
  // ---------------------------------------------------------------------------

  void _onActiveAlert(ActiveAlertState? alert) {
    _activeAlert = alert;
    _syncRetryJobFromAlert(alert);
    _updateAlarmForAlert(alert);
    unawaited(_persistAlertChange(alert));
    notifyListeners();
  }

  String _alertLabelVi(int code) => switch (code) {
        AlertCode.sos => 'SOS KHẨN CẤP',
        AlertCode.needHelp => 'cần hỗ trợ / đuối sức',
        AlertCode.lostTrail => 'lạc dấu / mất đường mòn',
        AlertCode.hazard => 'đánh dấu nguy hiểm',
        _ => 'cảnh báo',
      };

  void _updateAlarmForAlert(ActiveAlertState? alert) {
    if (alert == null) {
      if (_alarmedAlertKey != null || _alarmRinging) {
        _alarmedAlertKey = null;
        _alarmRinging = false;
        unawaited(_alarm.cancel(sosAlarmId));
      }
      return;
    }

    final pkt = alert.packet;
    if (pkt.senderId == _selfMemberId) return; // our own alert: no alarm on our phone

    final key = '${pkt.senderId}:${pkt.alertCode}';
    final goingId = alert.responderGoingId;

    // Someone else is already on the way → keep the info, stop the siren.
    if (key == _alarmedAlertKey) {
      if (_alarmRinging && goingId != null && goingId != _selfMemberId) {
        _alarmRinging = false;
        unawaited(_alarm.raise(
          id: sosAlarmId,
          title: '#$goingId đang tới hỗ trợ #${pkt.senderId}',
          body: '${alert.senderName}: ${_alertLabelVi(pkt.alertCode)} · Mở app để xem bản đồ cứu hộ.',
          level: AlarmLevel.warn,
        ));
      }
      return;
    }
    _alarmedAlertKey = key;

    final me = _selfMemberId;
    final iAmResponder = me == pkt.leaderId ||
        me == pkt.targetResponderId ||
        _identity.role == MemberRole.lead ||
        _identity.role == MemberRole.sweep;
    final loud = pkt.alertCode == AlertCode.sos ||
        (iAmResponder && (pkt.alertCode == AlertCode.needHelp || pkt.alertCode == AlertCode.lostTrail));

    final self = selfMember;
    String distance = '';
    if (self != null && self.id != pkt.senderId) {
      final d = GeoEngine.haversineMeters(self.lat, self.lon, pkt.lat, pkt.lon).round();
      final brg = GeoEngine.bearingDegrees(self.lat, self.lon, pkt.lat, pkt.lon);
      distance = ' · Cách bạn ~${d}m hướng ${GeoEngine.cardinalDirectionVi(brg)}';
    }
    final role = me == pkt.targetResponderId
        ? '\nBạn là người gần nhất — hãy tới hỗ trợ.'
        : (me == pkt.leaderId ? '\nBạn là Leader của đoàn.' : '');

    _alarmRinging = loud;
    unawaited(_alarm.raise(
      id: sosAlarmId,
      title: '#${pkt.senderId} ${alert.senderName}: ${_alertLabelVi(pkt.alertCode)}',
      body: 'Độ cao ${pkt.elev}m$distance$role',
      level: loud ? AlarmLevel.sos : AlarmLevel.warn,
    ));
  }

  /// Stops the siren (notification stays visible until the incident is cleared).
  Future<void> silenceAlarm() async {
    if (!_alarmRinging) return;
    _alarmRinging = false;
    final alert = _activeAlert;
    if (alert != null && alert.packet.senderId != _selfMemberId) {
      await _alarm.raise(
        id: sosAlarmId,
        title: '#${alert.packet.senderId} ${alert.senderName}: ${_alertLabelVi(alert.packet.alertCode)}',
        body: 'Đã tắt chuông · Sự cố vẫn đang mở, xem màn Hỗ trợ (T4).',
        level: AlarmLevel.warn,
      );
    } else {
      await _alarm.cancel(sosAlarmId);
    }
    notifyListeners();
  }

  void _syncRetryJobFromAlert(ActiveAlertState? alert) {
    final job = _retryJob;
    if (job == null || alert == null) return;
    final pkt = alert.packet;
    if (pkt.senderId != _selfMemberId || pkt.alertCode != job.alertCode) return;
    job.ackMask |= pkt.ackMask;
    if (alert.responderGoingId != null) job.responderGoing = true;
    if (job.needsAck && job.fullyAcked) {
      _stopRetry();
    }
  }

  void _stopRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryJob = null;
  }

  void _startRetry(_AlertRetryJob job) {
    _stopRetry();
    if (_transportMode == TransportMode.sim) return; // the simulator never loses packets
    if (job.maxSends != null && job.maxSends! <= 1) return;
    _retryJob = job;
    _scheduleNextRetry();
  }

  void _scheduleNextRetry() {
    final job = _retryJob;
    if (job == null) return;
    final elapsed = DateTime.now().millisecondsSinceEpoch - job.startedMs;
    final delay = elapsed < alertRetryFastPhase.inMilliseconds ? alertRetryInterval : alertRetrySlowInterval;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, _retryTick);
  }

  void _retryTick() {
    final job = _retryJob;
    if (job == null) return;
    if (_transportMode == TransportMode.sim) {
      _stopRetry();
      return;
    }
    if (job.needsAck && job.fullyAcked) {
      _stopRetry();
      notifyListeners();
      return;
    }
    if (job.maxSends != null && job.sends >= job.maxSends!) {
      _stopRetry();
      notifyListeners();
      return;
    }

    final me = selfMember;
    final fallback = _session.track.points.first;
    job.sends++;
    unawaited(_activeTransport
        .broadcastAlert(AlertPacket(
          senderId: _selfMemberId,
          seq: _nextSeq(),
          alertCode: job.alertCode,
          targetResponderId: job.targetResponderId,
          leaderId: job.leaderId,
          lat: job.fixedLat ?? _lastRealGps?.lat ?? me?.lat ?? fallback.lat,
          lon: job.fixedLon ?? _lastRealGps?.lon ?? me?.lon ?? fallback.lon,
          elev: job.fixedElev ?? _lastRealGps?.elev ?? me?.elev ?? fallback.elev,
          ackMask: PacketCodec.setAckBit(job.ackMask, _selfMemberId),
        ))
        .catchError((Object _) {}));
    _scheduleNextRetry();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Mesh health: Bluetooth on/off, duplicate member number, formation alarms
  // ---------------------------------------------------------------------------

  void _onBleRadioState(bool enabled) {
    if (_transportMode != TransportMode.bleMesh) {
      _bluetoothOff = false;
      return;
    }
    if (_bluetoothOff == !enabled) return;
    _bluetoothOff = !enabled;
    if (_bluetoothOff) {
      _statusMessage = 'Bluetooth đã TẮT · Mất liên lạc mesh với đoàn. Hãy bật lại Bluetooth!';
      unawaited(_alarm.raise(
        id: radioAlarmId,
        title: 'Bluetooth đã tắt — mất liên lạc với đoàn',
        body: 'Trekking Flow không gửi/nhận được vị trí & SOS. Bật lại Bluetooth ngay.',
        level: AlarmLevel.warn,
      ));
    } else {
      _statusMessage = 'Bluetooth đã bật lại · Tiếp tục mesh với đoàn';
      unawaited(_alarm.cancel(radioAlarmId));
    }
    notifyListeners();
  }

  void _onMemberIdConflict(int memberId) {
    if (memberId != _selfMemberId) return;
    _memberIdConflict = memberId;
    _statusMessage = 'Có máy khác cũng dùng số #$memberId · Hãy đổi số thứ tự ở màn Vào đoàn';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastConflictAlarmMs > 5 * 60 * 1000) {
      _lastConflictAlarmMs = now;
      unawaited(_alarm.raise(
        id: conflictAlarmId,
        title: 'Trùng số thứ tự #$memberId trong đoàn',
        body: 'Một máy khác đang phát cùng số #$memberId. Vị trí sẽ bị ghi đè — đổi số ở màn Vào đoàn.',
        level: AlarmLevel.warn,
      ));
    }
    notifyListeners();
  }

  String _anomalyKey(FormationAnomaly a) => a.type == AnomalyType.formationGap
      ? 'gap:${a.fromId}-${a.toId}'
      : '${a.type.name}:${a.memberId}';

  String _anomalyTextVi(FormationAnomaly a) => switch (a.type) {
        AnomalyType.formationGap => 'Hở đội hình #${a.fromId}↔#${a.toId}: ${a.value}m',
        AnomalyType.offTrack => '#${a.memberId} ${a.memberName ?? ''} lệch đường ${a.value}m',
        AnomalyType.lostSignal => '#${a.memberId} ${a.memberName ?? ''} mất tín hiệu ${a.value}s',
        AnomalyType.idle => '#${a.memberId} ${a.memberName ?? ''} dừng lâu',
        AnomalyType.alert => '#${a.memberId} ${a.memberName ?? ''} có cảnh báo',
      };

  /// Leader / sweep get a heads-up (vibrate + sound, not insistent) for NEW formation problems.
  void _checkFormationAlarms() {
    if (!_initialized) return;
    if (_identity.role == MemberRole.mem) return;

    final relevant = _formation.anomalies
        .where((a) =>
            a.type == AnomalyType.formationGap ||
            a.type == AnomalyType.offTrack ||
            a.type == AnomalyType.lostSignal)
        .toList();
    final now = DateTime.now().millisecondsSinceEpoch;

    if (relevant.isEmpty) {
      if (_notifiedAnomalyAtMs.isNotEmpty) {
        _notifiedAnomalyAtMs.clear();
        unawaited(_alarm.cancel(formationAlarmId));
      }
      return;
    }

    // Forget problems that resolved, so a recurrence alarms again.
    final currentKeys = relevant.map(_anomalyKey).toSet();
    _notifiedAnomalyAtMs.removeWhere((k, _) => !currentKeys.contains(k));

    final fresh = relevant.where((a) => !_notifiedAnomalyAtMs.containsKey(_anomalyKey(a))).toList();
    if (fresh.isEmpty) return;
    if (now - _lastFormationAlarmMs < formationAlarmCooldown.inMilliseconds) return;

    _lastFormationAlarmMs = now;
    for (final a in fresh) {
      _notifiedAnomalyAtMs[_anomalyKey(a)] = now;
    }
    final lines = relevant.take(4).map(_anomalyTextVi).join('\n');
    unawaited(_alarm.raise(
      id: formationAlarmId,
      title: '${relevant.length} cảnh báo đội hình',
      body: lines,
      level: AlarmLevel.warn,
    ));
  }

  Future<void> importOfflineFileFromPicker() async {
    final imported = await _packManager.pickFileIntoPacks();
    if (imported == null) return;

    final lower = imported.name.toLowerCase();
    if (lower.endsWith('.gpx')) {
      final xml = await File(imported.path).readAsString();
      await loadGpxFromXml(xml);
    } else if (lower.endsWith('.mbtiles')) {
      await loadMbtilesFromPath(imported.path);
    } else {
      _statusMessage = 'Chỉ hỗ trợ file .gpx hoặc .mbtiles (đã chọn: ${imported.name})';
      notifyListeners();
    }
  }

  Future<void> loadGpxFromXml(String xml) async {
    final parsed = GpxParser.parse(xml);
    _currentGpxXml = xml;

    final qr = QrJoinCodec.createQrJoinPack(
      tripCode: _session.tripCode,
      tripName: parsed.name,
      leaderDeviceId: _identity.deviceId,
      mapPackId: _mbtilesArchive?.metadata.name ?? 'custom-gpx',
      trackPoints: parsed.points,
      pskHex: _session.meshPskHex,
    );
    _leaderQrPack = qr;

    _session = TrekSession(
      tripCode: _session.tripCode,
      meshPskHex: _session.meshPskHex,
      selfMemberId: _selfMemberId,
      track: parsed,
    );
    await _restartActiveTransport();
    await _persistSession();
    _statusMessage = 'Đã nạp track GPX: ${parsed.name} (${parsed.totalDistM}m)';
    notifyListeners();
  }

  Future<void> loadMbtilesFromPath(String filePath, {DatabaseFactory? factory}) async {
    final nextArchive = await MbtilesMapArchive.open(filePath, factory: factory);
    if (!nextArchive.metadata.isRaster) {
      await nextArchive.close();
      throw FormatException(
        'File MBTiles định dạng "${nextArchive.metadata.format}" không phải raster PNG/JPG.',
      );
    }
    await _mbtilesArchive?.close();
    _mbtilesArchive = nextArchive;
    await _saveStates({'mbtiles_path': filePath});
    final mb = (nextArchive.fileSizeBytes / (1024 * 1024)).toStringAsFixed(1);
    _statusMessage = 'Đã nạp bản đồ offline: ${nextArchive.metadata.name} ($mb MB)';
    notifyListeners();
  }

  Future<String> startLocalWifiShare({int port = 8787, InternetAddress? bindAddress}) async {
    final qr = _leaderQrPack ??
        QrJoinCodec.createQrJoinPack(
          tripCode: _session.tripCode,
          tripName: _session.track.name,
          leaderDeviceId: _identity.deviceId,
          mapPackId: _mbtilesArchive?.metadata.name ?? 'ta-nang-v1',
          trackPoints: _session.track.points,
          pskHex: _session.meshPskHex,
        );
    final url = await _shareServer.start(
      tripCode: _session.tripCode,
      tripName: _session.track.name,
      qrString: qr.qrString,
      gpxXml: _currentGpxXml,
      mbtilesPath: _mbtilesArchive?.filePath,
      port: port,
      bindAddress: bindAddress,
    );
    _statusMessage = 'Đang phát Wi-Fi cục bộ tại $url';
    notifyListeners();
    return url;
  }

  Future<void> stopLocalWifiShare() async {
    await _shareServer.stop();
    _statusMessage = 'Đã tắt chia sẻ Wi-Fi cục bộ';
    notifyListeners();
  }

  Future<void> downloadPackFromLocalWifi(String serverUrl, {DatabaseFactory? factory}) async {
    _wifiDownloadProgress = 0.05;
    notifyListeners();

    final destDir = await _packManager.getPacksDirectory();
    final pack = await LocalMapShareClient.downloadPack(
      serverUrl: serverUrl,
      destinationDir: destDir,
      onProgress: (rx, total) {
        if (total > 0) {
          _wifiDownloadProgress = (rx / total).clamp(0.05, 1.0);
          notifyListeners();
        }
      },
    );

    await joinTripFromQr(pack.manifest.qrString);
    if (pack.gpxXml != null) {
      await loadGpxFromXml(pack.gpxXml!);
    }
    if (pack.mbtilesPath != null) {
      await loadMbtilesFromPath(pack.mbtilesPath!, factory: factory);
    }
    _wifiDownloadProgress = 1.0;
    _statusMessage = 'Đã tải gói offline đoàn ${pack.manifest.tripCode} qua Wi-Fi cục bộ';
    notifyListeners();
  }

  Future<List<PreTripDiagnosticItem>> runPreTripDiagnostics() async {
    TelemetryPermissionStatus? perm;
    try {
      perm = await _telemetry.checkPermissions();
    } catch (_) {}

    final mb = _mbtilesArchive;
    final hasRaster = mb != null && mb.metadata.isRaster;
    final mbSize = mb != null ? (mb.fileSizeBytes / (1024 * 1024)).toStringAsFixed(1) : '0';
    final notifOk = await _alarm.notificationsEnabled();

    return [
      PreTripDiagnosticItem(
        title: 'Số thứ tự trong đoàn',
        detail: _memberIdConflict != null
            ? '#$_selfMemberId đang TRÙNG với một máy khác · Đổi số khác ngay'
            : '#$_selfMemberId (mỗi máy trong đoàn phải dùng một số riêng)',
        ok: _memberIdConflict == null,
      ),
      PreTripDiagnosticItem(
        title: 'Chuông & rung báo động SOS',
        detail: notifOk
            ? 'Đã cho phép thông báo · SOS sẽ hú còi kể cả khi khóa màn hình'
            : 'Chưa cho phép thông báo · Chỉ còn rung dự phòng, hãy bật thông báo cho app',
        ok: notifOk,
      ),
      PreTripDiagnosticItem(
        title: 'Định danh thiết bị cục bộ (Không Login)',
        detail: '${_identity.deviceId} · ${_identity.displayName} (${_identity.role.labelVi})',
        ok: true,
      ),
      PreTripDiagnosticItem(
        title: 'Track đường mòn GPX',
        detail: '${_session.track.name} · ${_session.track.points.length} điểm · ${_session.track.totalDistM}m',
        ok: _session.track.points.length >= 2,
      ),
      PreTripDiagnosticItem(
        title: 'Bản đồ nền Offline (.mbtiles)',
        detail: hasRaster
            ? '${mb.metadata.name} ($mbSize MB · zoom ${mb.metadata.minZoom}–${mb.metadata.maxZoom})'
            : 'Chưa nạp file .mbtiles (đang dùng lưới tọa độ GPS offline)',
        ok: hasRaster,
      ),
      PreTripDiagnosticItem(
        title: 'GPS & Chạy nền khi tắt màn hình',
        detail: perm == null
            ? 'Chưa kiểm tra được phần cứng trên thiết bị này'
            : perm.readyForTrail
                ? (perm.batteryOptimizationIgnored
                    ? 'GPS sẵn sàng · Đã bỏ tối ưu hóa pin'
                    : 'GPS sẵn sàng · Nên tắt tối ưu hóa pin')
                : 'Chưa bật GPS hoặc chưa cấp quyền vị trí',
        ok: perm?.readyForTrail ?? false,
      ),
      PreTripDiagnosticItem(
        title: 'Kênh truyền Mesh Offline',
        detail: switch (_transportMode) {
          TransportMode.sim => 'Đang ở chế độ Giả lập (hãy chuyển BLE hoặc LoRa trước khi leo)',
          TransportMode.bleMesh => _bluetoothOff
              ? 'Bluetooth đang TẮT · Bật lại để liên lạc với đoàn'
              : 'BLE máy↔máy sẵn sàng (tầm gần ~50–100m, relay 3 hop)',
          TransportMode.loraMeshtastic =>
            isLoraConnected ? 'Đã nối LoRa: ${loraDeviceName ?? 'Meshtastic'}' : 'Chưa kết nối cục LoRa',
        },
        ok: (_transportMode == TransportMode.bleMesh && !_bluetoothOff) ||
            (_transportMode == TransportMode.loraMeshtastic && isLoraConnected),
      ),
    ];
  }

  Future<void> setTransportMode(TransportMode mode) async {
    if (_transportMode == mode) return;
    if (mode != TransportMode.sim) {
      final ok = await _requestBtPermissions();
      if (!ok) {
        _statusMessage = 'Cần cấp quyền Bluetooth (Scan/Connect/Advertise) để bật ${mode.labelVi}';
        notifyListeners();
        return;
      }
    }

    _simPlayTimer?.cancel();
    _simPlayTimer = null;
    _stopRetry();
    await _activeTransport.stop();
    await _flushPacketLogs();

    _transportMode = mode;
    _bluetoothOff = false;
    try {
      await _bindAndStartTransport();
      if (mode == TransportMode.bleMesh) {
        _bluetoothOff = !_ble.isRadioEnabled;
      }
      if (mode == TransportMode.bleMesh && _ble.currentMembers.isEmpty) {
        final anchor = _session.track.points.first;
        _ble.seedMemberMetadata([
          MemberState(
            id: _selfMemberId,
            name: _identity.displayName,
            role: _identity.role,
            lat: anchor.lat,
            lon: anchor.lon,
            elev: anchor.elev,
            batteryPct: _realBatteryPct ?? 100,
          ),
        ]);
        _onMembersUpdated(_ble.currentMembers);
      }
      _statusMessage = _bluetoothOff
          ? 'Đã chọn ${mode.labelVi} nhưng Bluetooth đang TẮT · Bật Bluetooth để bắt đầu'
          : 'Đã chuyển kênh truyền: ${mode.labelVi}';
    } catch (e) {
      _transportMode = TransportMode.sim;
      _bluetoothOff = false;
      await _bindAndStartTransport();
      _statusMessage = 'Không bật được ${mode.labelVi} ($e) · Đã quay lại Giả lập';
    }
    await _saveStates({'transport_mode': _transportMode.name});
    await _syncForegroundService();
    notifyListeners();
  }

  /// Keeps the location foreground service running whenever a real mesh radio is used.
  /// The service holds the process alive, so the cached FlutterEngine (and BLE inside it)
  /// survives the Activity being swiped away or killed.
  Future<void> _syncForegroundService() async {
    final needed = _useRealTelemetry || _transportMode != TransportMode.sim;
    try {
      if (needed) {
        await _foreground.start(_session.tripCode);
      } else {
        await _foreground.stop();
      }
    } catch (e) {
      debugPrint('Foreground service sync failed: $e');
    }
  }

  Future<List<MeshtasticDeviceSummary>> scanMeshtasticNodes() async {
    final ok = await _requestBtPermissions();
    if (!ok) return [];
    return _lora.scanNodes();
  }

  Future<void> connectMeshtasticNode(String deviceId, String name) async {
    await _lora.connectNode(deviceId);
    _statusMessage = 'Đã kết nối LoRa: $name';
    if (_transportMode != TransportMode.loraMeshtastic) {
      await setTransportMode(TransportMode.loraMeshtastic);
    } else {
      notifyListeners();
    }
  }

  void _onMembersUpdated(List<MemberState> members) {
    _formation = GeoEngine.analyzeFormation(members, _session.track.points);
    _checkFormationAlarms();

    // Last-known positions survive a restart (throttled: max one write / 30 s, trailing write
    // guaranteed so the latest positions are never older than ~30 s on disk).
    final db = database;
    if (db != null && db.isOpen && _transportMode != TransportMode.sim && members.isNotEmpty) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final waitMs = 30000 - (now - _lastMembersPersistMs);
      if (waitMs <= 0) {
        unawaited(_persistMembersNow());
      } else {
        _membersPersistTimer ??= Timer(Duration(milliseconds: waitMs), () {
          _membersPersistTimer = null;
          unawaited(_persistMembersNow());
        });
      }
    }
    notifyListeners();
  }

  Future<void> _persistMembersNow() async {
    final db = database;
    if (db == null || !db.isOpen || _transportMode == TransportMode.sim) return;
    final members = _activeTransport.currentMembers;
    if (members.isEmpty) return;
    _lastMembersPersistMs = DateTime.now().millisecondsSinceEpoch;
    try {
      await db.upsertMembers(_session.tripCode, members);
    } catch (e) {
      debugPrint('Persist members failed: $e');
    }
  }

  Future<void> toggleRealTelemetry(bool enable) async {
    if (!enable) {
      _useRealTelemetry = false;
      _statusMessage = 'Đã tắt GPS thật · Trở về chế độ mô phỏng';
      notifyListeners();
      await _posSub?.cancel();
      await _headSub?.cancel();
      _posSub = null;
      _headSub = null;
      await _telemetry.stop();
      await _syncForegroundService();
      await _saveStates({'real_telemetry': '0'});
      return;
    }

    final perm = await _telemetry.requestPermissions();
    _permissionStatus = perm;
    if (!perm.readyForTrail) {
      _useRealTelemetry = false;
      _statusMessage = 'Cần bật GPS thiết bị và cấp quyền vị trí để chạy thực tế';
      notifyListeners();
      return;
    }

    _adaptivePolling.reset();
    _useRealTelemetry = true;

    await _posSub?.cancel();
    await _headSub?.cancel();

    _posSub = _telemetry.positionStream.listen(_onRealPositionSample);
    _headSub = _telemetry.headingStream.listen((heading) {
      _deviceHeadingDeg = heading;
      notifyListeners();
    });

    await _telemetry.start(sosMode: _activeAlert != null);
    await _foreground.start(_session.tripCode);
    await _saveStates({'real_telemetry': '1'});

    final initialFix = await _telemetry.getCurrentPosition();
    if (initialFix != null) {
      await _onRealPositionSample(initialFix);
    }

    _statusMessage = perm.batteryOptimizationIgnored
        ? 'Đã bật GPS & la bàn thật + chạy nền'
        : 'Đã bật GPS thật (khuyên tắt Tối ưu hóa pin cho app)';
    notifyListeners();
  }

  Future<void> _onRealPositionSample(PositionSample sample) async {
    _lastRealGps = sample;
    final bat = await _telemetry.getBatteryLevel();
    _realBatteryPct = bat;

    final nowSec = sample.timestampMs ~/ 1000;
    final decision = _adaptivePolling.evaluate(
      lat: sample.lat,
      lon: sample.lon,
      batteryPct: bat,
      isSosActive: _activeAlert != null,
      nowEpochSec: nowSec,
    );

    if (decision.shouldSend) {
      _lastBroadcastReason = decision.reason;
      await _activeTransport.broadcastPosition(PositionPacket(
        memberId: _selfMemberId,
        seq: _nextSeq(),
        lat: sample.lat,
        lon: sample.lon,
        elev: sample.elev,
        batteryPct: bat,
        role: _identity.role,
        isIdle: sample.speedMps < 0.25,
        gpsValid: sample.accuracyM <= 30,
        ageSec: 0,
      ));
    } else {
      notifyListeners();
    }
  }

  void setTab(int index) {
    _activeTab = index;
    notifyListeners();
  }

  void toggleSunlightMode() {
    _sunlightMode = !_sunlightMode;
    notifyListeners();
  }

  /// Changes OUR member number and re-keys the live mesh session with it (ACK routing,
  /// relay self-filter and dedup all depend on session.selfMemberId).
  Future<void> setSelfMemberId(int memberId) async {
    await _applySelfMemberId(memberId);
    notifyListeners();
  }

  Future<void> _applySelfMemberId(int memberId) async {
    if (memberId == _selfMemberId && (!_initialized || _session.selfMemberId == memberId)) return;
    final oldId = _selfMemberId;
    _selfMemberId = memberId;
    if (_memberIdConflict != null && _memberIdConflict != memberId) {
      _memberIdConflict = null;
      unawaited(_alarm.cancel(conflictAlarmId));
    }
    if (!_initialized) return;

    _session = TrekSession(
      tripCode: _session.tripCode,
      meshPskHex: _session.meshPskHex,
      selfMemberId: memberId,
      track: _session.track,
    );
    if (_transportMode == TransportMode.bleMesh) {
      final ghost = _ble.currentMembers.where((m) => m.id == oldId).firstOrNull;
      _ble.forgetMember(oldId);
      if (ghost != null) {
        _ble.seedMemberMetadata([
          MemberState(
            id: memberId,
            name: _identity.displayName,
            role: _identity.role,
            lat: ghost.lat,
            lon: ghost.lon,
            elev: ghost.elev,
            batteryPct: ghost.batteryPct,
            lastSeenMs: ghost.lastSeenMs,
          ),
        ]);
      }
    }
    if (_transportMode != TransportMode.sim) {
      await _restartActiveTransport();
    }
    await _saveStates({'self_member_id': '$memberId'});
  }

  void updateDeviceHeading(double? headingDeg) {
    _deviceHeadingDeg = headingDeg;
    notifyListeners();
  }

  void setLocalTilesDir(String? path) {
    _localTilesDir = path;
    notifyListeners();
  }

  Future<void> updateProfile(String displayName, MemberRole role) async {
    final cleaned = displayName.trim().isEmpty ? 'Thành viên' : displayName.trim();
    _identity = await _identityManager.updateProfile(
      displayName: cleaned,
      role: role,
    );
    var nextId = _selfMemberId;
    if (role == MemberRole.lead) {
      nextId = 1;
    } else if (role == MemberRole.sweep) {
      nextId = 16;
    } else if (_selfMemberId == 1 || _selfMemberId == 16) {
      nextId = 8;
    }
    await _applySelfMemberId(nextId);
    notifyListeners();
  }

  Future<QrJoinPack> createTripAsLeader({
    required String tripCode,
    required String tripName,
  }) async {
    await updateProfile(_identity.displayName, MemberRole.lead);
    final pack = QrJoinCodec.createQrJoinPack(
      tripCode: tripCode.trim().isEmpty ? 'TN-1412' : tripCode.trim(),
      tripName: tripName.trim().isEmpty ? _session.track.name : tripName.trim(),
      leaderDeviceId: _identity.deviceId,
      mapPackId: _mbtilesArchive?.metadata.name ?? 'ta-nang-v1',
      trackPoints: _session.track.points,
    );
    _leaderQrPack = pack;

    // The Leader's own mesh must use the SAME trip code + PSK printed in the QR,
    // otherwise members who scan it cannot decrypt the Leader's frames (and vice versa).
    _stopRetry();
    _session = TrekSession(
      tripCode: pack.tripCode,
      meshPskHex: pack.meshPskHex,
      selfMemberId: _selfMemberId,
      track: _session.track,
    );
    await _restartActiveTransport();
    await _persistSession();
    await _syncForegroundService();

    _statusMessage = 'Đã tạo đoàn ${pack.tripCode} (${pack.byteLength} bytes QR)';
    notifyListeners();
    return pack;
  }

  Future<void> joinTripFromQr(String qrString) async {
    final parsed = QrJoinCodec.parseQrJoinPack(qrString.trim());
    _stopRetry();
    _session = TrekSession(
      tripCode: parsed.tripCode,
      meshPskHex: parsed.meshPskHex,
      selfMemberId: _selfMemberId,
      track: parsed.track,
    );
    _leaderQrPack = parsed;
    _currentGpxXml = null; // the QR carries a simplified track; a full GPX may follow via Wi-Fi
    _statusMessage = 'Đã vào đoàn ${parsed.tripCode} (${parsed.simplifiedPointCount} điểm GPX)';
    await _restartActiveTransport();
    await _persistSession();
    await _syncForegroundService();
    notifyListeners();
  }

  void toggleSimPlay() {
    if (_simPlayTimer != null) {
      _simPlayTimer!.cancel();
      _simPlayTimer = null;
    } else {
      _simPlayTimer = Timer.periodic(const Duration(milliseconds: 900), (_) {
        _sim.step(5);
      });
    }
    notifyListeners();
  }

  void stepSimulation([int seconds = 15]) {
    _sim.step(seconds);
  }

  void simulateGapIncident() {
    for (final id in [12, 13, 14, 15, 16]) {
      _sim.stopMember(id);
    }
    _sim.step(160);
    _statusMessage = 'Giả lập #12 Lan tụt lại tạo khoảng hở đội hình';
    notifyListeners();
  }

  void triggerAlert(int alertCode, {int? fromMemberId}) {
    final senderId = fromMemberId ?? _selfMemberId;
    if (_transportMode == TransportMode.sim) {
      _sim.triggerAlert(senderId, alertCode);
    } else {
      final me = selfMember;
      final routing = _formation.ordered.length > 1
          ? GeoEngine.findNearestResponder(
              senderId,
              _activeTransport.currentMembers,
              _session.track.points,
            )
          : null;
      final targetId = routing?.nearest?.responderId ?? 0;
      final leaderId = routing?.leader?.responderId ?? 1;
      final initialMask = PacketCodec.setAckBit(0, senderId);
      final lat = me?.lat ?? _lastRealGps?.lat ?? _session.track.points.first.lat;
      final lon = me?.lon ?? _lastRealGps?.lon ?? _session.track.points.first.lon;
      final elev = me?.elev ?? _lastRealGps?.elev ?? _session.track.points.first.elev;
      unawaited(_activeTransport
          .broadcastAlert(AlertPacket(
            senderId: senderId,
            seq: _nextSeq(),
            alertCode: alertCode,
            targetResponderId: targetId,
            leaderId: leaderId,
            lat: lat,
            lon: lon,
            elev: elev,
            ackMask: initialMask,
          ))
          .catchError((Object _) {}));

      if (senderId == _selfMemberId) {
        final needsAck = alertCode == AlertCode.sos || alertCode == AlertCode.needHelp;
        _startRetry(_AlertRetryJob(
          alertCode: alertCode,
          targetResponderId: targetId,
          leaderId: leaderId,
          ackMask: initialMask,
          startedMs: DateTime.now().millisecondsSinceEpoch,
          // SOS / cần hỗ trợ: until Leader + nearest ACK. Others: 3 sends total.
          maxSends: needsAck ? null : 3,
          // Hazard pins a fixed spot; the others follow the person.
          fixedLat: alertCode == AlertCode.hazard ? lat : null,
          fixedLon: alertCode == AlertCode.hazard ? lon : null,
          fixedElev: alertCode == AlertCode.hazard ? elev : null,
        ));
      }
    }
    _pingActive = false;
    _statusMessage = 'Đã phát cảnh báo từ #$senderId tới Người gần nhất & Leader';
    if (_useRealTelemetry) {
      _foreground.setSosMode(true);
      _telemetry.start(sosMode: true);
    }
    notifyListeners();
  }

  void markGoing() {
    if (_transportMode == TransportMode.sim) {
      _sim.markResponderGoing(_selfMemberId);
    } else if (_activeAlert != null) {
      final me = selfMember;
      final victim = _activeAlert!.packet;
      final mask = PacketCodec.setAckBit(victim.ackMask, _selfMemberId);
      unawaited(_activeTransport
          .broadcastAlert(AlertPacket(
            senderId: _selfMemberId,
            seq: _nextSeq(),
            alertCode: AlertCode.responderGoing,
            targetResponderId: victim.senderId,
            leaderId: victim.leaderId,
            lat: me?.lat ?? _session.track.points.first.lat,
            lon: me?.lon ?? _session.track.points.first.lon,
            elev: me?.elev ?? _session.track.points.first.elev,
            ackMask: mask,
          ))
          .catchError((Object _) {}));
      _startRetry(_AlertRetryJob(
        alertCode: AlertCode.responderGoing,
        targetResponderId: victim.senderId,
        leaderId: victim.leaderId,
        ackMask: mask,
        startedMs: DateTime.now().millisecondsSinceEpoch,
        maxSends: 3,
      ));
    }
    unawaited(silenceAlarm());
    _statusMessage = 'Đã báo xác nhận: #$_selfMemberId đang tới hỗ trợ';
    notifyListeners();
  }

  void togglePingVictim() {
    _pingActive = !_pingActive;
    if (_pingActive && _transportMode == TransportMode.loraMeshtastic && _lora.link.isConnected) {
      _lora.pingBuzzer(text: 'SOS PING từ #$_selfMemberId');
    }
    notifyListeners();
  }

  void clearAlertAndResetIncident() {
    if (_transportMode == TransportMode.sim) {
      _sim.clearAlert();
    } else if (_activeAlert != null || _retryJob != null) {
      final fallback = _session.track.points.first;
      unawaited(_activeTransport
          .broadcastAlert(AlertPacket(
            senderId: _selfMemberId,
            seq: _nextSeq(),
            alertCode: AlertCode.none,
            lat: fallback.lat,
            lon: fallback.lon,
            elev: fallback.elev,
          ))
          .catchError((Object _) {}));
      // Repeat the "all clear" so every phone stops its siren even if one frame is lost.
      _startRetry(_AlertRetryJob(
        alertCode: AlertCode.none,
        targetResponderId: 0,
        leaderId: 0,
        ackMask: 0,
        startedMs: DateTime.now().millisecondsSinceEpoch,
        maxSends: 3,
        fixedLat: fallback.lat,
        fixedLon: fallback.lon,
        fixedElev: fallback.elev,
      ));
    } else {
      _stopRetry();
    }
    _alarmRinging = false;
    _alarmedAlertKey = null;
    unawaited(_alarm.cancel(sosAlarmId));
    _pingActive = false;
    _statusMessage = 'Đã khôi phục đội hình bình thường';
    if (_useRealTelemetry) {
      _foreground.setSosMode(false);
      _telemetry.start(sosMode: false);
    }
    notifyListeners();
  }

  void resetSimulation() {
    _simPlayTimer?.cancel();
    _simPlayTimer = null;
    _pingActive = false;
    _sim.reset();
    _statusMessage = 'Đã đặt lại mô phỏng 16 thành viên';
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Field-test log export
  // ---------------------------------------------------------------------------

  /// Builds the JSON field log (device, trip, members, formation, alerts, every TX/RX/relay
  /// packet with RSSI + per-sender reception stats) and writes it to the app's exports folder.
  Future<File> buildFieldLogFile() async {
    await _flushPacketLogs();
    await _persistMembersNow();
    final now = DateTime.now();
    final db = database;
    final dbReady = db != null && db.isOpen;

    final packets = dbReady
        ? await db.getPacketLogs(_session.tripCode)
        : _recentPackets.reversed
            .map((it) => PacketLogRecord(
                  tripCode: _session.tripCode,
                  timestampMs: it.timestampMs ?? now.millisecondsSinceEpoch,
                  direction: it.direction.name,
                  type: it.type,
                  fromLabel: it.fromLabel,
                  byteCount: it.byteCount,
                  hex: it.hex,
                  rssi: it.rssi,
                  hopsRemaining: it.hopsRemaining,
                  transport: _transportMode.name,
                ))
            .toList();
    final alerts = dbReady ? await db.getAlerts(_session.tripCode) : <AlertLogEntry>[];

    // Per-sender reception stats: the quickest way to read real BLE range after a walk test.
    final rxStats = <String, Map<String, Object?>>{};
    for (final pkt in packets.where((r) => r.direction == PacketDirection.rx.name)) {
      final s = rxStats.putIfAbsent(pkt.fromLabel, () => {
            'count': 0,
            'rssiMin': null,
            'rssiMax': null,
            'rssiSum': 0,
            'rssiN': 0,
            'firstTs': pkt.timestampMs,
            'lastTs': pkt.timestampMs,
          });
      s['count'] = (s['count'] as int) + 1;
      s['lastTs'] = pkt.timestampMs;
      final r = pkt.rssi;
      if (r != null) {
        s['rssiMin'] = s['rssiMin'] == null ? r : min(s['rssiMin'] as int, r);
        s['rssiMax'] = s['rssiMax'] == null ? r : max(s['rssiMax'] as int, r);
        s['rssiSum'] = (s['rssiSum'] as int) + r;
        s['rssiN'] = (s['rssiN'] as int) + 1;
      }
    }
    for (final s in rxStats.values) {
      final n = s.remove('rssiN') as int;
      final sum = s.remove('rssiSum') as int;
      s['rssiAvg'] = n > 0 ? (sum / n).round() : null;
    }

    List<Map<String, Object?>> diagnostics = const [];
    try {
      diagnostics = (await runPreTripDiagnostics())
          .map((d) => {'title': d.title, 'detail': d.detail, 'ok': d.ok})
          .toList();
    } catch (_) {}

    final payload = <String, Object?>{
      'format': 'trekking-flow-field-log/v1',
      'exportedAt': now.toIso8601String(),
      'device': {
        'deviceId': _identity.deviceId,
        'displayName': _identity.displayName,
        'role': _identity.role.name,
        'memberId': _selfMemberId,
        'platform': defaultTargetPlatform.name,
      },
      'trip': {
        'tripCode': _session.tripCode,
        'trackName': _session.track.name,
        'trackPoints': _session.track.points.length,
        'trackDistM': _session.track.totalDistM,
      },
      'state': {
        'transport': _transportMode.name,
        'bluetoothOff': _bluetoothOff,
        'memberIdConflict': _memberIdConflict,
        'realTelemetry': _useRealTelemetry,
        'batteryPct': _realBatteryPct,
        'lastGps': _lastRealGps == null
            ? null
            : {
                'lat': _lastRealGps!.lat,
                'lon': _lastRealGps!.lon,
                'elev': _lastRealGps!.elev,
                'accuracyM': _lastRealGps!.accuracyM,
                'ts': _lastRealGps!.timestampMs,
              },
        'retryingAlert': _retryJob?.alertCode,
      },
      'diagnostics': diagnostics,
      'members': _formation.ordered
          .map((m) => {
                'id': m.id,
                'name': m.name,
                'role': m.role.name,
                'lat': m.lat,
                'lon': m.lon,
                'elev': m.elev,
                'batteryPct': m.batteryPct,
                'ageSec': m.state.ageSec,
                'idleSec': m.state.idleSec,
                'alertCode': m.state.alertCode,
                'lastSeenMs': m.state.lastSeenMs,
                'trackDistM': m.trackDistM.round(),
                'offTrackM': m.offTrackM,
              })
          .toList(),
      'formation': {
        'totalSpreadM': _formation.totalSpreadM,
        'connectedCount': _formation.connectedCount,
        'anomalies': _formation.anomalies
            .map((a) => {
                  'type': a.type.name,
                  'memberId': a.memberId,
                  'fromId': a.fromId,
                  'toId': a.toId,
                  'value': a.value,
                })
            .toList(),
      },
      'alerts': alerts
          .map((a) => {
                'ts': a.createdAtMs,
                'iso': DateTime.fromMillisecondsSinceEpoch(a.createdAtMs).toIso8601String(),
                'senderId': a.senderId,
                'senderName': a.senderName,
                'alertCode': a.alertCode,
                'targetResponderId': a.targetResponderId,
                'leaderId': a.leaderId,
                'lat': a.lat,
                'lon': a.lon,
                'elev': a.elev,
                'ackMask': a.ackMask,
                'responderGoingId': a.responderGoingId,
              })
          .toList(),
      'stats': {
        'packets': packets.length,
        'tx': packets.where((r) => r.direction == PacketDirection.tx.name).length,
        'rx': packets.where((r) => r.direction == PacketDirection.rx.name).length,
        'relay': packets.where((r) => r.direction == PacketDirection.relay.name).length,
        'rxBySender': rxStats,
      },
      'packets': packets.map((r) => r.toJson()).toList(),
    };

    final dir = await _packManager.getExportsDirectory();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final safeDevice = _identity.deviceId.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
    final safeTrip = _session.tripCode.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '_');
    final file = File(p.join(dir, 'trekflow-$safeTrip-$safeDevice-m$_selfMemberId-$stamp.json'));
    await file.writeAsString(const JsonEncoder.withIndent(' ').convert(payload), flush: true);
    return file;
  }

  /// Writes the field log, then opens Android's "Save as" so the user can put it in
  /// Downloads / Drive / Zalo. The internal copy is always kept.
  Future<String> exportFieldLog() async {
    final file = await buildFieldLogFile();
    final name = p.basename(file.path);
    String? savedAs;
    try {
      savedAs = await _packManager.exportFileToUser(file.path, name);
    } catch (e) {
      debugPrint('Export dialog unavailable: $e');
    }
    _statusMessage = savedAs != null
        ? 'Đã xuất log test: $savedAs'
        : 'Đã lưu log trong bộ nhớ app: $name';
    notifyListeners();
    return file.path;
  }

  @override
  void dispose() {
    _simPlayTimer?.cancel();
    _retryTimer?.cancel();
    _logFlushTimer?.cancel();
    _membersPersistTimer?.cancel();
    unawaited(_flushPacketLogs());
    _radioSub?.cancel();
    _conflictSub?.cancel();
    _membersSub?.cancel();
    _alertSub?.cancel();
    _logSub?.cancel();
    _posSub?.cancel();
    _headSub?.cancel();
    _telemetry.stop();
    _foreground.stop();
    _shareServer.stop();
    _mbtilesArchive?.close();
    _sim.dispose();
    _ble.dispose();
    _lora.dispose();
    database?.close();
    super.dispose();
  }
}

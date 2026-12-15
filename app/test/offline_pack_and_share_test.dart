import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trekking_flow/core/app_controller.dart';
import 'package:trekking_flow/core/background/device_telemetry_service.dart';
import 'package:trekking_flow/core/background/trek_foreground_service.dart';
import 'package:trekking_flow/core/geo/gpx_parser.dart';
import 'package:trekking_flow/core/identity/device_identity.dart';
import 'package:trekking_flow/core/storage/local_map_share_server.dart';
import 'package:trekking_flow/core/storage/mbtiles_tile_provider.dart';
import 'package:trekking_flow/core/storage/offline_pack_manager.dart';

Future<void> _createSampleMbtilesFile(String path) async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 1,
      onCreate: (db, _) async {
        await db.execute('CREATE TABLE metadata (name TEXT, value TEXT)');
        await db.execute(
          'CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)',
        );
      },
    ),
  );
  await db.insert('metadata', {'name': 'name', 'value': 'ta-nang-test'});
  await db.insert('metadata', {'name': 'format', 'value': 'png'});
  await db.insert('metadata', {'name': 'minzoom', 'value': '12'});
  await db.insert('metadata', {'name': 'maxzoom', 'value': '15'});
  await db.insert('metadata', {
    'name': 'bounds',
    'value': '108.45,11.55,108.60,11.65',
  });

  final tmsY = MbtilesMapArchive.slippyYToTmsY(14, 7652);
  await db.insert('tiles', {
    'zoom_level': 14,
    'tile_column': 13128,
    'tile_row': tmsY,
    'tile_data': kTransparentTilePng,
  });
  await db.close();
}

void main() {
  final gpxXml = File('assets/tracks/ta-nang-sample.gpx').readAsStringSync();
  final sampleTrack = GpxParser.parse(gpxXml);

  test('MbtilesMapArchive opens SQLite file, converts Slippy XYZ to TMS Y, and serves PNG bytes', () async {
    final tempDir = await Directory.systemTemp.createTemp('trek_mbtiles_');
    MbtilesMapArchive? archive;
    try {
      final mbPath = p.join(tempDir.path, 'ta-nang-test.mbtiles');
      await _createSampleMbtilesFile(mbPath);

      archive = await MbtilesMapArchive.open(mbPath, factory: databaseFactoryFfi);
      expect(archive.metadata.name, 'ta-nang-test');
      expect(archive.metadata.format, 'png');
      expect(archive.metadata.isRaster, isTrue);
      expect(archive.metadata.minZoom, 12);
      expect(archive.metadata.maxZoom, 15);
      expect(archive.fileSizeBytes, greaterThan(0));

      final tileBytes = await archive.getTileBytes(14, 13128, 7652);
      expect(tileBytes, isNotNull);
      expect(tileBytes, orderedEquals(kTransparentTilePng));

      final missingTile = await archive.getTileBytes(14, 0, 0);
      expect(missingTile, isNull);
    } finally {
      await archive?.close();
      await tempDir.delete(recursive: true);
    }
  });

  test('OfflinePackManager copies and lists .mbtiles packs in local directory', () async {
    final tempDir = await Directory.systemTemp.createTemp('trek_pack_mgr_');
    try {
      final srcDir = Directory(p.join(tempDir.path, 'src'));
      final packsDir = Directory(p.join(tempDir.path, 'packs'));
      await srcDir.create(recursive: true);

      final srcFile = File(p.join(srcDir.path, 'bidoup.mbtiles'));
      await _createSampleMbtilesFile(srcFile.path);

      final manager = OfflinePackManager(
        baseDirResolver: () async => packsDir.path,
      );
      final imported = await manager.copyLocalFileIntoPacks(srcFile.path);
      expect(imported.name, 'bidoup.mbtiles');
      expect(File(imported.path).existsSync(), isTrue);
      expect(imported.sizeBytes, greaterThan(0));

      final listed = await manager.listSavedMbtiles();
      expect(listed.length, 1);
      expect(listed.first.name, 'bidoup.mbtiles');
      expect(listed.first.path, imported.path);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('LocalMapShareServer shares QR + GPX + MBTiles over loopback HTTP and updates PreTripDiagnostics', () async {
    expect(
      LocalMapShareClient.normalizeBaseUrl('TFW1:192.168.43.1:8787/'),
      'http://192.168.43.1:8787',
    );
    final tempDir = await Directory.systemTemp.createTemp('trek_wifi_share_');
    final leaderPacksDir = p.join(tempDir.path, 'leader_packs');
    final memberPacksDir = p.join(tempDir.path, 'member_packs');
    await Directory(leaderPacksDir).create(recursive: true);
    await Directory(memberPacksDir).create(recursive: true);

    final leaderMockTelemetry = MockTelemetryProvider()..batteryLevelValue = 82;
    final memberMockTelemetry = MockTelemetryProvider()..batteryLevelValue = 75;

    final leaderController = TrekAppController(
      identityStore: InMemoryIdentityStore(),
      telemetryProvider: leaderMockTelemetry,
      foregroundController: NoopForegroundServiceBridge(),
      packManager: OfflinePackManager(baseDirResolver: () async => leaderPacksDir),
    );
    final memberController = TrekAppController(
      identityStore: InMemoryIdentityStore(),
      telemetryProvider: memberMockTelemetry,
      foregroundController: NoopForegroundServiceBridge(),
      packManager: OfflinePackManager(baseDirResolver: () async => memberPacksDir),
    );

    try {
      final leaderMbPath = p.join(leaderPacksDir, 'ta-nang-test.mbtiles');
      await _createSampleMbtilesFile(leaderMbPath);

      await leaderController.initialize(initialTrack: sampleTrack);
      await leaderController.loadGpxFromXml(gpxXml);
      await leaderController.loadMbtilesFromPath(leaderMbPath, factory: databaseFactoryFfi);

      final url = await leaderController.startLocalWifiShare(
        port: 0,
        bindAddress: InternetAddress.loopbackIPv4,
      );
      expect(leaderController.isShareServerRunning, isTrue);
      expect(leaderController.shareServerUrl, url);
      expect(leaderController.shareServerQr, 'TFW1:$url');

      await memberController.initialize(initialTrack: sampleTrack);
      final diagBefore = await memberController.runPreTripDiagnostics();
      final mapDiagBefore = diagBefore.firstWhere(
        (d) => d.title.contains('.mbtiles'),
      );
      expect(mapDiagBefore.ok, isFalse);

      await memberController.downloadPackFromLocalWifi(
        leaderController.shareServerQr!,
        factory: databaseFactoryFfi,
      );

      expect(memberController.wifiDownloadProgress, 1.0);
      expect(memberController.track.points.length, sampleTrack.points.length);
      expect(memberController.mbtilesArchive, isNotNull);
      expect(memberController.mbtilesArchive!.metadata.name, 'ta-nang-test');

      final downloadedTile = await memberController.mbtilesArchive!.getTileBytes(14, 13128, 7652);
      expect(downloadedTile, orderedEquals(kTransparentTilePng));

      final diagAfter = await memberController.runPreTripDiagnostics();
      final mapDiagAfter = diagAfter.firstWhere(
        (d) => d.title.contains('.mbtiles'),
      );
      expect(mapDiagAfter.ok, isTrue);
    } finally {
      await leaderController.stopLocalWifiShare();
      await leaderController.mbtilesArchive?.close();
      await memberController.mbtilesArchive?.close();
      leaderController.dispose();
      memberController.dispose();
      await leaderMockTelemetry.dispose();
      await memberMockTelemetry.dispose();
      await tempDir.delete(recursive: true);
    }
  });
}

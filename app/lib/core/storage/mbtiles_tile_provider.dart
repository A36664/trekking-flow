import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:sqflite/sqflite.dart';

class MbtilesMetadata {
  const MbtilesMetadata({
    required this.name,
    required this.format,
    this.minZoom = 0,
    this.maxZoom = 18,
    this.bounds,
  });

  final String name;
  final String format;
  final int minZoom;
  final int maxZoom;
  final String? bounds;

  bool get isRaster =>
      format == 'png' || format == 'jpg' || format == 'jpeg' || format == 'webp';
}

/// Minimal 1x1 transparent PNG returned when an out-of-bounds tile is requested
/// so offline map panning never triggers red tile error widgets.
final Uint8List kTransparentTilePng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x60, 0x00, 0x00, 0x00,
  0x02, 0x00, 0x01, 0xE2, 0x21, 0xBC, 0x33, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

/// Opens a standard SQLite `.mbtiles` archive offline and serves raster tiles by XYZ/TMS.
class MbtilesMapArchive {
  MbtilesMapArchive._(
    this._db, {
    required this.filePath,
    required this.metadata,
    required this.fileSizeBytes,
  });

  final String filePath;
  final Database _db;
  final MbtilesMetadata metadata;
  final int fileSizeBytes;

  static Future<MbtilesMapArchive> open(
    String filePath, {
    DatabaseFactory? factory,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('MBTiles file not found', filePath);
    }

    final activeFactory = factory ?? databaseFactory;
    final db = await activeFactory.openDatabase(
      filePath,
      options: OpenDatabaseOptions(readOnly: true),
    );

    final metaRows = await db.query('metadata');
    final metaMap = <String, String>{};
    for (final r in metaRows) {
      final k = r['name']?.toString();
      final v = r['value']?.toString();
      if (k != null && v != null) metaMap[k] = v;
    }

    final metadata = MbtilesMetadata(
      name: metaMap['name'] ?? file.uri.pathSegments.last,
      format: (metaMap['format'] ?? 'png').toLowerCase(),
      minZoom: int.tryParse(metaMap['minzoom'] ?? '') ?? 0,
      maxZoom: int.tryParse(metaMap['maxzoom'] ?? '') ?? 18,
      bounds: metaMap['bounds'],
    );

    return MbtilesMapArchive._(
      db,
      filePath: filePath,
      metadata: metadata,
      fileSizeBytes: await file.length(),
    );
  }

  /// MBTiles spec uses TMS Y-axis (origin bottom-left), whereas Slippy XYZ uses top-left.
  static int slippyYToTmsY(int z, int xyzY) => (1 << z) - 1 - xyzY;

  Future<Uint8List?> getTileBytes(int z, int x, int xyzY) async {
    if (z < 0 || z > 22) return null;
    final tmsY = slippyYToTmsY(z, xyzY);
    final rows = await _db.query(
      'tiles',
      columns: ['tile_data'],
      where: 'zoom_level = ? AND tile_column = ? AND tile_row = ?',
      whereArgs: [z, x, tmsY],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final data = rows.first['tile_data'];
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    return null;
  }

  Future<void> close() async {
    await _db.close();
  }
}

class MbtilesTileProvider extends TileProvider {
  MbtilesTileProvider(this.archive);

  final MbtilesMapArchive archive;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    return _MbtilesTileImageProvider(
      archive: archive,
      z: coordinates.z,
      x: coordinates.x,
      y: coordinates.y,
    );
  }
}

@immutable
class _MbtilesTileImageProvider extends ImageProvider<_MbtilesTileImageProvider> {
  const _MbtilesTileImageProvider({
    required this.archive,
    required this.z,
    required this.x,
    required this.y,
  });

  final MbtilesMapArchive archive;
  final int z;
  final int x;
  final int y;

  @override
  Future<_MbtilesTileImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_MbtilesTileImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _MbtilesTileImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: 1.0,
      debugLabel: 'MBTiles($z/$x/$y)',
    );
  }

  Future<ui.Codec> _loadAsync(
    _MbtilesTileImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await key.archive.getTileBytes(key.z, key.x, key.y) ?? kTransparentTilePng;
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _MbtilesTileImageProvider &&
          other.archive.filePath == archive.filePath &&
          other.z == z &&
          other.x == x &&
          other.y == y;

  @override
  int get hashCode => Object.hash(archive.filePath, z, x, y);
}

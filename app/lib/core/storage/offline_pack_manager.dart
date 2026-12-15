import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class ImportedOfflineFile {
  const ImportedOfflineFile({
    required this.name,
    required this.path,
    required this.sizeBytes,
  });

  final String name;
  final String path;
  final int sizeBytes;
}

abstract class NativeFilePickerBridge {
  Future<ImportedOfflineFile?> pickAndCopyFile(String targetDir);

  /// Opens the system "Save as" dialog (Storage Access Framework) and copies [sourcePath]
  /// to the location the user picks (Downloads, Drive...). Returns the saved display name,
  /// or null when the user cancels.
  Future<String?> exportFile({
    required String sourcePath,
    required String suggestedName,
    String mimeType = 'application/json',
  });
}

class MethodChannelFilePickerBridge implements NativeFilePickerBridge {
  static const _channel = MethodChannel('vn.trekkingflow/file_io');

  @override
  Future<ImportedOfflineFile?> pickAndCopyFile(String targetDir) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'pickAndCopyFile',
      {'targetDir': targetDir},
    );
    if (res == null) return null;
    return ImportedOfflineFile(
      name: res['name'] as String,
      path: res['path'] as String,
      sizeBytes: (res['size'] as num).toInt(),
    );
  }

  @override
  Future<String?> exportFile({
    required String sourcePath,
    required String suggestedName,
    String mimeType = 'application/json',
  }) async {
    final res = await _channel.invokeMapMethod<String, dynamic>('exportFile', {
      'sourcePath': sourcePath,
      'suggestedName': suggestedName,
      'mimeType': mimeType,
    });
    if (res == null) return null;
    return (res['name'] as String?) ?? suggestedName;
  }
}

/// Manages local `.gpx` and `.mbtiles` offline packs in app documents storage.
class OfflinePackManager {
  OfflinePackManager({
    NativeFilePickerBridge? picker,
    Future<String> Function()? baseDirResolver,
  })  : _picker = picker ?? MethodChannelFilePickerBridge(),
        _baseDirResolver = baseDirResolver ?? _defaultBaseDir;

  final NativeFilePickerBridge _picker;
  final Future<String> Function() _baseDirResolver;

  static Future<String> _defaultBaseDir() async {
    final docs = await getApplicationDocumentsDirectory();
    return p.join(docs.path, 'offline_packs');
  }

  Future<String> getPacksDirectory() async {
    final dir = await _baseDirResolver();
    await Directory(dir).create(recursive: true);
    return dir;
  }

  /// Internal folder holding exported field-test logs (kept even if the user cancels
  /// the "Save as" dialog, so nothing is lost).
  Future<String> getExportsDirectory() async {
    final dir = p.join(p.dirname(await _baseDirResolver()), 'exports');
    await Directory(dir).create(recursive: true);
    return dir;
  }

  Future<String?> exportFileToUser(String sourcePath, String suggestedName) {
    return _picker.exportFile(sourcePath: sourcePath, suggestedName: suggestedName);
  }

  Future<ImportedOfflineFile?> pickFileIntoPacks() async {
    final dir = await getPacksDirectory();
    return _picker.pickAndCopyFile(dir);
  }

  Future<ImportedOfflineFile> copyLocalFileIntoPacks(String sourcePath) async {
    final src = File(sourcePath);
    if (!await src.exists()) {
      throw FileSystemException('Source file not found', sourcePath);
    }
    final dir = await getPacksDirectory();
    final dst = File(p.join(dir, p.basename(sourcePath)));
    await src.copy(dst.path);
    return ImportedOfflineFile(
      name: p.basename(dst.path),
      path: dst.path,
      sizeBytes: await dst.length(),
    );
  }

  Future<List<ImportedOfflineFile>> listSavedMbtiles() async {
    final dir = Directory(await getPacksDirectory());
    if (!await dir.exists()) return [];
    final out = <ImportedOfflineFile>[];
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.toLowerCase().endsWith('.mbtiles')) {
        out.add(ImportedOfflineFile(
          name: p.basename(entity.path),
          path: entity.path,
          sizeBytes: await entity.length(),
        ));
      }
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }
}

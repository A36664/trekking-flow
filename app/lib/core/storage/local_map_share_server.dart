import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

class LocalShareManifest {
  const LocalShareManifest({
    required this.tripCode,
    required this.tripName,
    required this.qrString,
    required this.hasGpx,
    required this.hasMbtiles,
    this.mbtilesFileName,
    this.mbtilesBytes = 0,
  });

  final String tripCode;
  final String tripName;
  final String qrString;
  final bool hasGpx;
  final bool hasMbtiles;
  final String? mbtilesFileName;
  final int mbtilesBytes;

  Map<String, dynamic> toJson() => {
        'tripCode': tripCode,
        'tripName': tripName,
        'qrString': qrString,
        'hasGpx': hasGpx,
        'hasMbtiles': hasMbtiles,
        'mbtilesFileName': mbtilesFileName,
        'mbtilesBytes': mbtilesBytes,
      };

  factory LocalShareManifest.fromJson(Map<String, dynamic> json) {
    return LocalShareManifest(
      tripCode: json['tripCode'] as String,
      tripName: json['tripName'] as String,
      qrString: json['qrString'] as String,
      hasGpx: (json['hasGpx'] as bool?) ?? false,
      hasMbtiles: (json['hasMbtiles'] as bool?) ?? false,
      mbtilesFileName: json['mbtilesFileName'] as String?,
      mbtilesBytes: (json['mbtilesBytes'] as int?) ?? 0,
    );
  }
}

class DownloadedOfflinePack {
  const DownloadedOfflinePack({
    required this.manifest,
    this.gpxXml,
    this.mbtilesPath,
  });

  final LocalShareManifest manifest;
  final String? gpxXml;
  final String? mbtilesPath;
}

/// Embedded HTTP server for offline trailhead file transfer (Leader Hotspot -> Member phones)
/// requiring 0 bytes of mobile data.
class LocalMapShareServer {
  HttpServer? _server;
  String? _shareUrl;

  bool get isRunning => _server != null;
  String? get shareUrl => _shareUrl;
  String? get shareQrString => _shareUrl != null ? 'TFW1:$_shareUrl' : null;

  static Future<String> detectLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('192.168.43.') || ip.startsWith('192.168.')) {
            return ip;
          }
          fallback ??= ip;
        }
      }
      if (fallback != null) return fallback;
    } catch (_) {}
    return '127.0.0.1';
  }

  Future<String> start({
    required String tripCode,
    required String tripName,
    required String qrString,
    String? gpxXml,
    String? mbtilesPath,
    int port = 8787,
    InternetAddress? bindAddress,
  }) async {
    await stop();

    File? mbFile;
    int mbSize = 0;
    String? mbName;
    if (mbtilesPath != null && mbtilesPath.isNotEmpty) {
      final candidate = File(mbtilesPath);
      if (await candidate.exists()) {
        mbFile = candidate;
        mbSize = await candidate.length();
        mbName = p.basename(candidate.path);
      }
    }

    final manifest = LocalShareManifest(
      tripCode: tripCode,
      tripName: tripName,
      qrString: qrString,
      hasGpx: gpxXml != null && gpxXml.isNotEmpty,
      hasMbtiles: mbFile != null,
      mbtilesFileName: mbName,
      mbtilesBytes: mbSize,
    );

    final addr = bindAddress ?? InternetAddress.anyIPv4;
    _server = await HttpServer.bind(addr, port, shared: true);

    final hostIp = bindAddress != null && bindAddress != InternetAddress.anyIPv4
        ? bindAddress.address
        : await detectLocalIp();
    _shareUrl = 'http://$hostIp:${_server!.port}';

    final activeMbFile = mbFile;
    _server!.listen((HttpRequest req) async {
      try {
        final path = req.uri.path;
        if (path == '/manifest.json') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(manifest.toJson()));
        } else if (path == '/track.gpx' && gpxXml != null) {
          req.response.headers.contentType = ContentType('application', 'gpx+xml', charset: 'utf-8');
          req.response.write(gpxXml);
        } else if (path == '/map.mbtiles' && activeMbFile != null && await activeMbFile.exists()) {
          req.response.headers.contentType = ContentType.binary;
          req.response.headers.contentLength = mbSize;
          await req.response.addStream(activeMbFile.openRead());
        } else {
          req.response.statusCode = HttpStatus.notFound;
          req.response.write('Not found');
        }
      } catch (_) {
        req.response.statusCode = HttpStatus.internalServerError;
      } finally {
        await req.response.close();
      }
    });

    return _shareUrl!;
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _shareUrl = null;
  }
}

class LocalMapShareClient {
  static String normalizeBaseUrl(String rawInput) {
    var url = rawInput.trim();
    if (url.startsWith('TFW1:')) {
      url = url.substring(5).trim();
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'http://$url';
    }
    return url.endsWith('/') ? url.substring(0, url.length - 1) : url;
  }

  static Future<DownloadedOfflinePack> downloadPack({
    required String serverUrl,
    required String destinationDir,
    void Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    final baseUrl = normalizeBaseUrl(serverUrl);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);

    try {
      final manifestReq = await client.getUrl(Uri.parse('$baseUrl/manifest.json'));
      final manifestRes = await manifestReq.close();
      if (manifestRes.statusCode != HttpStatus.ok) {
        throw HttpException('Server returned HTTP ${manifestRes.statusCode}');
      }
      final manifestBody = await utf8.decoder.bind(manifestRes).join();
      final manifest = LocalShareManifest.fromJson(
        jsonDecode(manifestBody) as Map<String, dynamic>,
      );

      String? gpxXml;
      if (manifest.hasGpx) {
        final gpxReq = await client.getUrl(Uri.parse('$baseUrl/track.gpx'));
        final gpxRes = await gpxReq.close();
        if (gpxRes.statusCode == HttpStatus.ok) {
          gpxXml = await utf8.decoder.bind(gpxRes).join();
        }
      }

      String? mbtilesPath;
      if (manifest.hasMbtiles) {
        await Directory(destinationDir).create(recursive: true);
        final fileName = manifest.mbtilesFileName ?? '${manifest.tripCode}.mbtiles';
        final targetFile = File(p.join(destinationDir, fileName));
        final mapReq = await client.getUrl(Uri.parse('$baseUrl/map.mbtiles'));
        final mapRes = await mapReq.close();
        if (mapRes.statusCode == HttpStatus.ok) {
          final sink = targetFile.openWrite();
          var received = 0;
          await for (final chunk in mapRes) {
            sink.add(chunk);
            received += chunk.length;
            onProgress?.call(received, manifest.mbtilesBytes);
          }
          await sink.close();
          mbtilesPath = targetFile.path;
        }
      }

      return DownloadedOfflinePack(
        manifest: manifest,
        gpxXml: gpxXml,
        mbtilesPath: mbtilesPath,
      );
    } finally {
      client.close(force: true);
    }
  }
}

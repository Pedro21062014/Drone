import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:path_provider/path_provider.dart';

class TileCoordKey {
  final int z;
  final int x;
  final int y;

  const TileCoordKey(this.z, this.x, this.y);

  String relativePath(String layerKey) => '$layerKey/$z/$x/$y.tile';

  @override
  bool operator ==(Object other) =>
      other is TileCoordKey && other.z == z && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(z, x, y);
}

class OfflineMapRegion {
  final String id;
  final String name;
  final double centerLat;
  final double centerLng;
  final double radiusMeters;
  final int minZoom;
  final int maxZoom;
  final String layerKey;
  final int tileCount;
  final int sizeBytes;
  final DateTime createdAt;

  const OfflineMapRegion({
    required this.id,
    required this.name,
    required this.centerLat,
    required this.centerLng,
    required this.radiusMeters,
    required this.minZoom,
    required this.maxZoom,
    this.layerKey = 'satellite',
    required this.tileCount,
    required this.sizeBytes,
    required this.createdAt,
  });

  double get sizeMb => sizeBytes / (1024 * 1024);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'centerLat': centerLat,
        'centerLng': centerLng,
        'radiusMeters': radiusMeters,
        'minZoom': minZoom,
        'maxZoom': maxZoom,
        'layerKey': layerKey,
        'tileCount': tileCount,
        'sizeBytes': sizeBytes,
        'createdAt': createdAt.toIso8601String(),
      };

  factory OfflineMapRegion.fromJson(Map<String, dynamic> json) =>
      OfflineMapRegion(
        id: json['id'] as String,
        name: json['name'] as String,
        centerLat: (json['centerLat'] as num).toDouble(),
        centerLng: (json['centerLng'] as num).toDouble(),
        radiusMeters: (json['radiusMeters'] as num).toDouble(),
        minZoom: json['minZoom'] as int,
        maxZoom: json['maxZoom'] as int,
        layerKey: json['layerKey'] as String? ?? 'satellite',
        tileCount: json['tileCount'] as int? ?? 0,
        sizeBytes: json['sizeBytes'] as int? ?? 0,
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.now(),
      );
}

class OfflineTileDownloadProgress {
  final bool isDownloading;
  final String regionName;
  final int downloaded;
  final int total;
  final int bytesDownloaded;
  final bool cancelled;
  final String? error;

  const OfflineTileDownloadProgress({
    this.isDownloading = false,
    this.regionName = '',
    this.downloaded = 0,
    this.total = 0,
    this.bytesDownloaded = 0,
    this.cancelled = false,
    this.error,
  });

  double get fraction =>
      total > 0 ? (downloaded / total).clamp(0.0, 1.0) : 0.0;
}

class OfflineMapCacheManager extends ChangeNotifier {
  OfflineMapCacheManager._();
  static final OfflineMapCacheManager instance = OfflineMapCacheManager._();

  static const String satelliteLayerKey = 'satellite';
  static const String streetLayerKey = 'street';

  static const String satelliteUrlTemplate =
      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}';
  static const String streetUrlTemplate =
      'https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png';

  List<OfflineMapRegion> _regions = [];
  OfflineTileDownloadProgress _progress = const OfflineTileDownloadProgress();
  bool _initialized = false;
  bool _cancelRequested = false;
  Directory? _overrideRootDir;

  List<OfflineMapRegion> get regions => List.unmodifiable(_regions);
  OfflineTileDownloadProgress get progress => _progress;

  /// Permite configurar diretório customizado (útil em testes unitários).
  void setOverrideRootDirForTest(Directory? dir) {
    _overrideRootDir = dir;
    _initialized = false;
  }

  Future<Directory?> _rootDir() async {
    if (_overrideRootDir != null) {
      if (!await _overrideRootDir!.exists()) {
        await _overrideRootDir!.create(recursive: true);
      }
      return _overrideRootDir;
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/skyfly_tiles');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (_) {
      return null;
    }
  }

  Future<void> ensureInitialized() async {
    if (_initialized) return;
    _initialized = true;
    await reloadRegions();
  }

  Future<void> reloadRegions() async {
    final root = await _rootDir();
    if (root == null) return;
    final metaFile = File('${root.path}/regions.json');
    if (!await metaFile.exists()) {
      _regions = [];
      notifyListeners();
      return;
    }
    try {
      final decoded = jsonDecode(await metaFile.readAsString());
      if (decoded is List) {
        _regions = decoded
            .whereType<Map<String, dynamic>>()
            .map(OfflineMapRegion.fromJson)
            .toList();
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _saveRegionsMeta() async {
    final root = await _rootDir();
    if (root == null) return;
    final metaFile = File('${root.path}/regions.json');
    await metaFile.writeAsString(
      jsonEncode(_regions.map((r) => r.toJson()).toList()),
      flush: true,
    );
  }

  // ==================== CÁLCULO WEB MERCATOR ====================

  static int lonToTileX(double lon, int z) {
    final n = 1 << z;
    return (((lon + 180.0) / 360.0) * n).floor().clamp(0, n - 1);
  }

  static int latToTileY(double lat, int z) {
    final clampedLat = lat.clamp(-85.05112878, 85.05112878);
    final latRad = clampedLat * math.pi / 180.0;
    final n = 1 << z;
    final y = ((1.0 -
                math.log(math.tan(latRad) + 1.0 / math.cos(latRad)) / math.pi) /
            2.0 *
            n)
        .floor();
    return y.clamp(0, n - 1);
  }

  static List<TileCoordKey> computeTilesForRadius({
    required double centerLat,
    required double centerLng,
    required double radiusMeters,
    required int minZoom,
    required int maxZoom,
    int maxTiles = 2500,
  }) {
    final zMin = math.min(minZoom, maxZoom).clamp(1, 19);
    final zMax = math.max(minZoom, maxZoom).clamp(1, 19);
    final dLat = radiusMeters / 111320.0;
    final cosLat = math.cos(centerLat * math.pi / 180.0).abs().clamp(0.15, 1.0);
    final dLng = radiusMeters / (111320.0 * cosLat);

    final minLat = centerLat - dLat;
    final maxLat = centerLat + dLat;
    final minLng = centerLng - dLng;
    final maxLng = centerLng + dLng;

    final tiles = <TileCoordKey>[];
    for (int z = zMin; z <= zMax; z++) {
      final x0 = lonToTileX(minLng, z);
      final x1 = lonToTileX(maxLng, z);
      final y0 = latToTileY(maxLat, z);
      final y1 = latToTileY(minLat, z);
      for (int x = math.min(x0, x1); x <= math.max(x0, x1); x++) {
        for (int y = math.min(y0, y1); y <= math.max(y0, y1); y++) {
          tiles.add(TileCoordKey(z, x, y));
          if (tiles.length >= maxTiles) return tiles;
        }
      }
    }
    return tiles;
  }

  static String tileUrl(String layerKey, int z, int x, int y) {
    final tpl = layerKey == streetLayerKey
        ? streetUrlTemplate
        : satelliteUrlTemplate;
    return tpl
        .replaceAll('{z}', z.toString())
        .replaceAll('{x}', x.toString())
        .replaceAll('{y}', y.toString());
  }

  Future<File?> tileFileFor(String layerKey, int z, int x, int y) async {
    final root = await _rootDir();
    if (root == null) return null;
    return File('${root.path}/$layerKey/$z/$x/$y.tile');
  }

  // ==================== DOWNLOAD MULTI-ZOOM & DELEÇÃO ====================

  void cancelDownload() {
    _cancelRequested = true;
  }

  Future<OfflineMapRegion?> downloadRegion({
    required String name,
    required double centerLat,
    required double centerLng,
    required double radiusMeters,
    int minZoom = 13,
    int maxZoom = 17,
    bool includeStreet = false,
  }) async {
    await ensureInitialized();
    if (_progress.isDownloading) return null;

    final root = await _rootDir();
    if (root == null) return null;

    _cancelRequested = false;
    final coords = computeTilesForRadius(
      centerLat: centerLat,
      centerLng: centerLng,
      radiusMeters: radiusMeters,
      minZoom: minZoom,
      maxZoom: maxZoom,
    );

    final layers = <String>[
      satelliteLayerKey,
      if (includeStreet) streetLayerKey,
    ];
    final tasks = <(String, TileCoordKey)>[
      for (final layer in layers)
        for (final c in coords) (layer, c),
    ];

    final total = tasks.length;
    int done = 0;
    int totalBytes = 0;
    int successTiles = 0;
    final savedRelPaths = <String>[];

    _progress = OfflineTileDownloadProgress(
      isDownloading: true,
      regionName: name,
      downloaded: 0,
      total: total,
      bytesDownloaded: 0,
    );
    notifyListeners();

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    int cursor = 0;
    const workers = 6;

    Future<void> worker() async {
      while (!_cancelRequested) {
        final idx = cursor++;
        if (idx >= tasks.length) break;
        final (layer, coord) = tasks[idx];
        final rel = coord.relativePath(layer);
        final file = File('${root.path}/$rel');
        try {
          if (await file.exists()) {
            final len = await file.length();
            if (len > 64) {
              totalBytes += len;
              successTiles++;
              savedRelPaths.add(rel);
              done++;
              if (done % 4 == 0 || done == total) {
                _progress = OfflineTileDownloadProgress(
                  isDownloading: true,
                  regionName: name,
                  downloaded: done,
                  total: total,
                  bytesDownloaded: totalBytes,
                );
                notifyListeners();
              }
              continue;
            }
          }

          final uri = Uri.parse(tileUrl(layer, coord.z, coord.x, coord.y));
          final req = await client.getUrl(uri);
          req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.17');
          final res = await req.close().timeout(const Duration(seconds: 8));
          if (res.statusCode == 200) {
            final bytes = await consolidateHttpClientResponseBytes(res);
            if (bytes.length > 64) {
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes, flush: false);
              totalBytes += bytes.length;
              successTiles++;
              savedRelPaths.add(rel);
            }
          } else {
            await res.drain<void>();
          }
        } catch (_) {
          // Ignora falhas individuais de tiles fora de cobertura
        }
        done++;
        if (done % 4 == 0 || done == total) {
          _progress = OfflineTileDownloadProgress(
            isDownloading: true,
            regionName: name,
            downloaded: done,
            total: total,
            bytesDownloaded: totalBytes,
          );
          notifyListeners();
        }
      }
    }

    try {
      await Future.wait(List.generate(workers, (_) => worker()));
    } finally {
      client.close(force: true);
    }

    if (_cancelRequested && successTiles == 0) {
      _progress = const OfflineTileDownloadProgress(cancelled: true);
      notifyListeners();
      return null;
    }

    final id = DateTime.now().millisecondsSinceEpoch.toString();
    final region = OfflineMapRegion(
      id: id,
      name: name,
      centerLat: centerLat,
      centerLng: centerLng,
      radiusMeters: radiusMeters,
      minZoom: math.min(minZoom, maxZoom),
      maxZoom: math.max(minZoom, maxZoom),
      layerKey: includeStreet ? 'satellite+street' : 'satellite',
      tileCount: successTiles,
      sizeBytes: totalBytes,
      createdAt: DateTime.now(),
    );

    final indexDir = Directory('${root.path}/region_tiles');
    if (!await indexDir.exists()) {
      await indexDir.create(recursive: true);
    }
    await File('${indexDir.path}/$id.json').writeAsString(
      jsonEncode(savedRelPaths),
      flush: true,
    );

    _regions.insert(0, region);
    await _saveRegionsMeta();

    _progress = OfflineTileDownloadProgress(
      isDownloading: false,
      regionName: name,
      downloaded: done,
      total: total,
      bytesDownloaded: totalBytes,
      cancelled: _cancelRequested,
    );
    notifyListeners();
    return region;
  }

  Future<void> deleteRegion(String regionId) async {
    await ensureInitialized();
    final root = await _rootDir();
    if (root == null) return;

    _regions.removeWhere((r) => r.id == regionId);
    await _saveRegionsMeta();

    final indexDir = Directory('${root.path}/region_tiles');
    final targetIndex = File('${indexDir.path}/$regionId.json');
    List<String> targetRels = const [];
    if (await targetIndex.exists()) {
      try {
        final raw = jsonDecode(await targetIndex.readAsString());
        if (raw is List) {
          targetRels = raw.whereType<String>().toList();
        }
      } catch (_) {}
      await targetIndex.delete();
    }

    // Protege tiles compartilhados por outras regiões ainda salvas
    final keepSet = <String>{};
    if (await indexDir.exists()) {
      for (final f in indexDir.listSync().whereType<File>()) {
        if (!f.path.endsWith('.json')) continue;
        try {
          final raw = jsonDecode(await f.readAsString());
          if (raw is List) {
            keepSet.addAll(raw.whereType<String>());
          }
        } catch (_) {}
      }
    }

    for (final rel in targetRels) {
      if (keepSet.contains(rel)) continue;
      final tileFile = File('${root.path}/$rel');
      try {
        if (await tileFile.exists()) {
          await tileFile.delete();
        }
      } catch (_) {}
    }

    notifyListeners();
  }
}

/// `TileProvider` para `flutter_map` que lê PRIMEIRO o cache offline em disco
/// (`OfflineMapCacheManager`) e só recorre à rede quando online, salvando
/// oportunisticamente tiles novos em disco.
class CachedSatelliteTileProvider extends TileProvider {
  final String layerKey;

  CachedSatelliteTileProvider({this.layerKey = OfflineMapCacheManager.satelliteLayerKey});

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final url = getTileUrl(coordinates, options);
    return _CachedTileImageProvider(
      url: url,
      layerKey: layerKey,
      z: coordinates.z,
      x: coordinates.x,
      y: coordinates.y,
    );
  }
}

class _CachedTileImageProvider extends ImageProvider<_CachedTileImageProvider> {
  final String url;
  final String layerKey;
  final int z;
  final int x;
  final int y;

  const _CachedTileImageProvider({
    required this.url,
    required this.layerKey,
    required this.z,
    required this.x,
    required this.y,
  });

  @override
  Future<_CachedTileImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_CachedTileImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _CachedTileImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: 1.0,
      debugLabel: url,
    );
  }

  Future<ui.Codec> _loadAsync(
    _CachedTileImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    final cacheFile = await OfflineMapCacheManager.instance
        .tileFileFor(key.layerKey, key.z, key.x, key.y);

    // 1. Offline-first: lê direto do cache em disco quando existe (zero internet!)
    if (cacheFile != null && await cacheFile.exists()) {
      final bytes = await cacheFile.readAsBytes();
      if (bytes.length > 64) {
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        return decode(buffer);
      }
    }

    // 2. Fallback online quando não conectado ao Wi-Fi isolado do drone
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse(key.url));
      req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.17');
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        throw HttpException('Tile HTTP ${res.statusCode}', uri: Uri.parse(key.url));
      }
      final bytes = await consolidateHttpClientResponseBytes(res);
      if (bytes.length <= 64) {
        throw StateError('Tile vazio');
      }
      if (cacheFile != null) {
        unawaited(
          cacheFile.parent
              .create(recursive: true)
              .then((_) => cacheFile.writeAsBytes(bytes, flush: false))
              .catchError((_) => cacheFile),
        );
      }
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      return await decode(buffer);
    } finally {
      client.close(force: true);
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _CachedTileImageProvider &&
      other.layerKey == layerKey &&
      other.z == z &&
      other.x == x &&
      other.y == y;

  @override
  int get hashCode => Object.hash(layerKey, z, x, y);
}

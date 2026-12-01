import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:path_provider/path_provider.dart';

import 'offline_tile_sniffer.dart';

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

class CachedTileLookupResult {
  final Uint8List bytes;
  final int dz;
  final int subX;
  final int subY;

  /// `true` quando o tile encontrado é o cartão "Map data not yet available"
  /// (sem imagem). Nesse caso o chamador prefere o placeholder do app ou o
  /// zoom pai real, nunca o cartão cinza.
  final bool placeholder;

  const CachedTileLookupResult({
    required this.bytes,
    this.dz = 0,
    this.subX = 0,
    this.subY = 0,
    this.placeholder = false,
  });

  bool get isExact => dz == 0;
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
  /// Mapa padrão (ruas) 100% gratuito e sem chave de API.
  /// `tile.openstreetmap.org` é o serviço oficial do OpenStreetMap, livre para
  /// uso moderado (o app usa cache agressivo em disco para não abusar).
  static const String streetUrlTemplate =
      'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

  /// Fallback de mapa padrão (também sem chave) caso o OSM esteja bloqueado.
  static const String streetFallbackUrlTemplate =
      'https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png';

  /// Zoom máximo em que o provedor de satélite entrega imagem real. Evita que
  /// o mapa peça tiles acima da cobertura (que voltam como "Map data not yet
  /// available") — o flutter_map reamostra o último nível válido.
  static const int maxNativeZoom = 19;

  /// Cache rápido em memória com o veredito do "cartão cinza" por tile, para
  /// não decodificar a mesma imagem repetidas vezes.
  static final Map<String, bool> _placeholderVerdict = <String, bool>{};

  /// Devolve `true` quando os bytes são o cartão "sem imagem" do provedor.
  static bool isPlaceholderTile(Uint8List bytes, {String? cacheKey}) {
    if (cacheKey != null) {
      final cached = _placeholderVerdict[cacheKey];
      if (cached != null) return cached;
    }
    final verdict = OfflineTileSniffer.isPlaceholderCard(bytes);
    if (cacheKey != null) {
      if (_placeholderVerdict.length > 4000) _placeholderVerdict.clear();
      _placeholderVerdict[cacheKey] = verdict;
    }
    return verdict;
  }

  List<OfflineMapRegion> _regions = [];
  OfflineTileDownloadProgress _progress = const OfflineTileDownloadProgress();
  bool _initialized = false;
  bool _cancelRequested = false;
  bool _droneWifiOfflineHint = false;
  DateTime? _lastNetworkErrorAt;
  Directory? _overrideRootDir;

  List<OfflineMapRegion> get regions => List.unmodifiable(_regions);
  OfflineTileDownloadProgress get progress => _progress;

  bool get shouldPreferCacheOverNetwork =>
      _droneWifiOfflineHint ||
      (_lastNetworkErrorAt != null &&
          DateTime.now().difference(_lastNetworkErrorAt!).inSeconds < 20);

  void setDroneWifiOfflineHint(bool active) {
    _droneWifiOfflineHint = active;
    if (!active) {
      _lastNetworkErrorAt = null;
    }
  }

  void reportNetworkFailure() {
    _lastNetworkErrorAt = DateTime.now();
  }

  void reportNetworkSuccess() {
    _lastNetworkErrorAt = null;
  }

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

  static String streetFallbackTileUrl(int z, int x, int y) =>
      streetFallbackUrlTemplate
          .replaceAll('{z}', z.toString())
          .replaceAll('{x}', x.toString())
          .replaceAll('{y}', y.toString());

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

  /// Procura primeiro o tile exato em disco; se não existir, procura em níveis
  /// de zoom pais em cache (até 4 níveis acima) ou na camada alternativa,
  /// permitindo zoom contínuo mesmo completamente sem internet.
  Future<CachedTileLookupResult?> lookupCachedTileOrParent(
    String layerKey,
    int z,
    int x,
    int y, {
    bool allowExact = true,
    bool allowParent = true,
    bool allowCrossLayer = true,
  }) async {
    final root = await _rootDir();
    if (root == null) return null;

    final layersToCheck = <String>[
      layerKey,
      if (allowCrossLayer)
        (layerKey == streetLayerKey ? satelliteLayerKey : streetLayerKey),
    ];

    // Tile exato salvo antes da correção do "Map data not yet available":
    // devolvemos já marcado como sem imagem para o mapa usar o pai real.
    if (allowExact) {
      for (final layer in layersToCheck) {
        final f = File('${root.path}/$layer/$z/$x/$y.tile');
        if (await f.exists()) {
          final bytes = await f.readAsBytes();
          if (bytes.length > 64) {
            final key = '$layer/$z/$x/$y';
            if (isPlaceholderTile(bytes, cacheKey: key)) {
              return CachedTileLookupResult(
                bytes: bytes,
                placeholder: true,
              );
            }
            return CachedTileLookupResult(bytes: bytes);
          }
        }
      }
    }

    if (allowParent) {
      for (final layer in layersToCheck) {
        for (int dz = 1; dz <= 4; dz++) {
          final pz = z - dz;
          if (pz < 1) break;
          final px = x >> dz;
          final py = y >> dz;
          final f = File('${root.path}/$layer/$pz/$px/$py.tile');
          if (await f.exists()) {
            final bytes = await f.readAsBytes();
            if (bytes.length > 64) {
              final key = '$layer/$pz/$px/$py';
              if (isPlaceholderTile(bytes, cacheKey: key)) {
                // Este nível também era cartão sem imagem: procura mais acima.
                continue;
              }
              final mask = (1 << dz) - 1;
              return CachedTileLookupResult(
                bytes: bytes,
                dz: dz,
                subX: x & mask,
                subY: y & mask,
              );
            }
          }
        }
      }
    }
    return null;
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

  static Uint8List? _cachedPlaceholderPng;

  Future<ui.Codec> _decodeCroppedParent(
    CachedTileLookupResult hit,
    ImageDecoderCallback decode,
  ) async {
    if (hit.isExact) {
      final buffer = await ui.ImmutableBuffer.fromUint8List(hit.bytes);
      return await decode(buffer);
    }
    final parentCodec = await ui.instantiateImageCodec(hit.bytes);
    final frameInfo = await parentCodec.getNextFrame();
    final parentImg = frameInfo.image;
    final subCount = 1 << hit.dz;
    final srcW = parentImg.width / subCount;
    final srcH = parentImg.height / subCount;
    final srcRect = ui.Rect.fromLTWH(
      hit.subX * srcW,
      hit.subY * srcH,
      srcW,
      srcH,
    );
    const outSize = 256.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      parentImg,
      srcRect,
      const ui.Rect.fromLTWH(0, 0, outSize, outSize),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    final outImg = await picture.toImage(outSize.toInt(), outSize.toInt());
    final byteData = await outImg.toByteData(format: ui.ImageByteFormat.png);
    parentImg.dispose();
    outImg.dispose();
    parentCodec.dispose();
    if (byteData == null) {
      final buffer = await ui.ImmutableBuffer.fromUint8List(hit.bytes);
      return await decode(buffer);
    }
    final buffer =
        await ui.ImmutableBuffer.fromUint8List(byteData.buffer.asUint8List());
    return await decode(buffer);
  }

  Future<ui.Codec> _offlinePlaceholderCodec(ImageDecoderCallback decode) async {
    if (_cachedPlaceholderPng == null) {
      const s = 256;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, s * 1.0, s * 1.0),
        ui.Paint()..color = const ui.Color(0xFF141922),
      );
      final gridPaint = ui.Paint()
        ..color = const ui.Color(0xFF1E2633)
        ..strokeWidth = 1.0;
      for (int i = 0; i <= s; i += 64) {
        canvas.drawLine(ui.Offset(i.toDouble(), 0), ui.Offset(i.toDouble(), s * 1.0), gridPaint);
        canvas.drawLine(ui.Offset(0, i.toDouble()), ui.Offset(s * 1.0, i.toDouble()), gridPaint);
      }
      final pic = recorder.endRecording();
      final img = await pic.toImage(s, s);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      _cachedPlaceholderPng = bd?.buffer.asUint8List();
    }
    final bytes = _cachedPlaceholderPng;
    if (bytes == null) {
      throw StateError('Tile offline indisponível');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return await decode(buffer);
  }

  /// Baixa da rede o tile de um nível de zoom ACIMA (mais afastado) do tile
  /// pedido. É o que salva o zoom aproximado quando o satélite não tem imagem
  /// naquele nível: o mapa mostra a imagem real do nível de cobertura em vez
  /// do cartão "Map data not yet available".
  Future<CachedTileLookupResult?> _fetchParentTileFromNetwork(
    _CachedTileImageProvider key, {
    int maxLevelsUp = 4,
  }) async {
    final mgr = OfflineMapCacheManager.instance;
    for (int dz = 1; dz <= maxLevelsUp; dz++) {
      final pz = key.z - dz;
      if (pz < 1) return null;
      final px = key.x >> dz;
      final py = key.y >> dz;
      final url = OfflineMapCacheManager.tileUrl(key.layerKey, pz, px, py);
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      try {
        final req = await client.getUrl(Uri.parse(url));
        req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.28');
        final res = await req.close().timeout(const Duration(seconds: 5));
        if (res.statusCode != HttpStatus.ok) {
          await res.drain<void>();
          continue;
        }
        final bytes = await consolidateHttpClientResponseBytes(res);
        if (bytes.length <= 64) continue;
        if (OfflineMapCacheManager.isPlaceholderTile(
          bytes,
          cacheKey: '${key.layerKey}/$pz/$px/$py',
        )) {
          continue;
        }
        // Aproveita e guarda no cache offline para as próximas aberturas.
        final parentFile = await mgr.tileFileFor(key.layerKey, pz, px, py);
        if (parentFile != null) {
          unawaited(
            parentFile.parent
                .create(recursive: true)
                .then((_) => parentFile.writeAsBytes(bytes, flush: false))
                .catchError((_) => parentFile),
          );
        }
        final mask = (1 << dz) - 1;
        return CachedTileLookupResult(
          bytes: bytes,
          dz: dz,
          subX: key.x & mask,
          subY: key.y & mask,
        );
      } catch (_) {
        continue;
      } finally {
        client.close(force: true);
      }
    }
    return null;
  }

  Future<ui.Codec> _loadAsync(
    _CachedTileImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    final mgr = OfflineMapCacheManager.instance;
    final cacheFile = await mgr.tileFileFor(key.layerKey, key.z, key.x, key.y);

    // 1. Offline-first: lê direto do cache em disco quando existe (zero internet!)
    if (cacheFile != null && await cacheFile.exists()) {
      final bytes = await cacheFile.readAsBytes();
      if (bytes.length > 64) {
        final cacheKey = '${key.layerKey}/${key.z}/${key.x}/${key.y}';
        if (!OfflineMapCacheManager.isPlaceholderTile(bytes,
            cacheKey: cacheKey)) {
          final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
          return await decode(buffer);
        }
        // Tile salvo antes da correção: cartão "Map data not yet available".
        // Apaga para nunca mais ser usado e tenta um nível de zoom real.
        unawaited(cacheFile.delete().catchError((_) => cacheFile));
        final parentHit = await mgr.lookupCachedTileOrParent(
          key.layerKey,
          key.z,
          key.x,
          key.y,
          allowExact: false,
          allowParent: true,
          allowCrossLayer: true,
        );
        if (parentHit != null) {
          return await _decodeCroppedParent(parentHit, decode);
        }
        return await _offlinePlaceholderCodec(decode);
      }
    }

    // 2. Se estamos conectados no Wi-Fi isolado do drone ou sem internet recente,
    // prioriza imediatamente o tile pai / camada alternativa em disco sem travar na rede!
    if (mgr.shouldPreferCacheOverNetwork) {
      final cachedHit = await mgr.lookupCachedTileOrParent(
        key.layerKey,
        key.z,
        key.x,
        key.y,
        allowExact: true,
        allowParent: true,
        allowCrossLayer: true,
      );
      if (cachedHit != null && !cachedHit.placeholder) {
        return await _decodeCroppedParent(cachedHit, decode);
      }
    }

    // 3. Fallback online rápido (timeout curto se estiver no Wi-Fi isolado)
    final client = HttpClient()
      ..connectionTimeout = Duration(
        milliseconds: mgr.shouldPreferCacheOverNetwork ? 1200 : 3000,
      );
    try {
      final req = await client.getUrl(Uri.parse(key.url));
      req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.18');
      final res = await req.close().timeout(
            Duration(
              milliseconds: mgr.shouldPreferCacheOverNetwork ? 1600 : 4500,
            ),
          );
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        throw HttpException('Tile HTTP ${res.statusCode}', uri: Uri.parse(key.url));
      }
      final bytes = await consolidateHttpClientResponseBytes(res);
      if (bytes.length <= 64) {
        throw StateError('Tile vazio');
      }
      mgr.reportNetworkSuccess();
      // O provedor de satélite responde 200 com um cartão cinza escrito
      // "Map data not yet available" onde não há imagem. Isso NÃO é um tile
      // válido: nunca é gravado no cache e o mapa cai para o zoom pai.
      final isPlaceholder = OfflineMapCacheManager.isPlaceholderTile(
        bytes,
        cacheKey: '${key.layerKey}/${key.z}/${key.x}/${key.y}',
      );
      if (isPlaceholder) {
        final parentHit = await mgr.lookupCachedTileOrParent(
          key.layerKey,
          key.z,
          key.x,
          key.y,
          allowExact: false,
          allowParent: true,
          allowCrossLayer: true,
        );
        if (parentHit != null) {
          return await _decodeCroppedParent(parentHit, decode);
        }
        // Sem cache do nível pai: tenta a imagem do nível nativo máximo
        // direto na rede (o que o satélite realmente tem de cobertura).
        final nativeHit = await _fetchParentTileFromNetwork(
          key,
          maxLevelsUp: 4,
        );
        if (nativeHit != null) {
          return await _decodeCroppedParent(nativeHit, decode);
        }
        return await _offlinePlaceholderCodec(decode);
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
    } catch (_) {
      mgr.reportNetworkFailure();
      // 3b. Camada de ruas: tenta o provedor gratuito alternativo (CARTO),
      // também sem chave de API, antes de cair no cache/placeholder.
      if (key.layerKey == OfflineMapCacheManager.streetLayerKey) {
        try {
          final retryUrl = OfflineMapCacheManager.streetFallbackTileUrl(
            key.z,
            key.x,
            key.y,
          );
          final retryClient = HttpClient()..connectionTimeout = const Duration(seconds: 3);
          try {
            final req = await retryClient.getUrl(Uri.parse(retryUrl));
            req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.22');
            final res = await req.close().timeout(const Duration(seconds: 4));
            if (res.statusCode == HttpStatus.ok) {
              final bytes = await consolidateHttpClientResponseBytes(res);
              if (bytes.length > 64) {
                if (cacheFile != null) {
                  unawaited(cacheFile.parent
                      .create(recursive: true)
                      .then((_) => cacheFile.writeAsBytes(bytes, flush: false))
                      .catchError((_) => cacheFile));
                }
                final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
                return await decode(buffer);
              }
            } else {
              await res.drain<void>();
            }
          } finally {
            retryClient.close(force: true);
          }
        } catch (_) {}
      }
      // 4. Fallback pós-falha de rede: usa zoom pai ou placeholder limpo sem travar mapa
      final fallbackHit = await mgr.lookupCachedTileOrParent(
        key.layerKey,
        key.z,
        key.x,
        key.y,
        allowExact: false,
        allowParent: true,
        allowCrossLayer: true,
      );
      if (fallbackHit != null && !fallbackHit.placeholder) {
        return await _decodeCroppedParent(fallbackHit, decode);
      }
      // Último recurso antes do placeholder: imagem real do nível de cobertura
      // direto do provedor (só vale a pena se houver rede).
      if (!mgr.shouldPreferCacheOverNetwork) {
        final nativeHit = await _fetchParentTileFromNetwork(key, maxLevelsUp: 3);
        if (nativeHit != null) {
          return await _decodeCroppedParent(nativeHit, decode);
        }
      }
      return await _offlinePlaceholderCodec(decode);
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

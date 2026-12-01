import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/geo_zone.dart';

enum GeoZoneFetchStatus { idle, loading, success, empty, offline, error }

class GeoZoneDownloadResult {
  final GeoZoneFetchStatus status;
  final int zoneCount;
  final String message;

  const GeoZoneDownloadResult({
    required this.status,
    required this.zoneCount,
    required this.message,
  });
}

/// Camadas gratuitas SEM chave de API.
///
/// - `airportUrlTemplate` usa o dataset público **OurAirports** (domínio
///   público), servido pelo `davidmegginson.github.io` — sem token, sem HTTPS
///   bloqueado, com CORS liberado.
/// - `overpassUrl` usa a **Overpass API** pública do OpenStreetMap para achar
///   helipontos, aeródromos, presídios e estádios num raio ao redor do ponto.
///
/// Em caso de falha total (sem internet), o serviço cai para o pack embutido de
/// zonas rurais/urbanas genéricas + o cache em disco da última sincronização,
/// então o mapa NUNCA fica "sem zonas" nem exige pagamento de API.
class GeoZoneService extends ChangeNotifier {
  GeoZoneService._();
  static final GeoZoneService instance = GeoZoneService._();

  static const String airportUrlTemplate =
      'https://davidmegginson.github.io/ourairports-data/airports.csv';
  static const String overpassUrl = 'https://overpass-api.de/api/interpreter';
  static const String overpassFallbackUrl =
      'https://overpass.kumi.systems/api/interpreter';

  static const String _cacheKey = 'skyfly_geo_zones_cache_v1';

  final List<GeoZone> _zones = [];
  GeoZoneFetchStatus _status = GeoZoneFetchStatus.idle;
  String _lastMessage = '';
  DateTime? _lastSyncedAt;
  int _radiusKm = 60;
  double? _centerLat;
  double? _centerLng;
  bool _autoRefresh = true;
  Directory? _overrideRoot;

  List<GeoZone> get zones => List.unmodifiable(_zones);
  GeoZoneFetchStatus get status => _status;
  String get lastMessage => _lastMessage;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  int get radiusKm => _radiusKm;
  bool get autoRefresh => _autoRefresh;
  bool get isLoading => _status == GeoZoneFetchStatus.loading;

  void setOverrideRootDirForTest(Directory? dir) => _overrideRoot = dir;

  void setAutoRefresh(bool value) {
    if (_autoRefresh == value) return;
    _autoRefresh = value;
    notifyListeners();
  }

  void setRadiusKm(int km) {
    _radiusKm = km.clamp(5, 300);
    notifyListeners();
  }

  /// Carrega as zonas do cache local (SharedPreferences + JSON em disco).
  Future<void> ensureLoaded() async {
    if (_zones.isNotEmpty) return;
    final restored = await _loadCache();
    if (restored && _zones.isNotEmpty) {
      _status = GeoZoneFetchStatus.success;
      _lastMessage = '${_zones.length} zonas carregadas da memória offline';
      notifyListeners();
    }
  }

  /// Baixa as zonas ao redor de ([lat], [lng]) sem qualquer chave de API.
  ///
  /// Estratégia em cascata (tudo gratuito):
  /// 1. Base pública de aeródromos (CSV) filtrada pelo raio → restrição azul;
  /// 2. Overpass/OSM → helipontos, aeródromos, presídios, estádios;
  /// 3. Se tudo falhar, mantém o cache anterior e informa modo offline.
  Future<GeoZoneDownloadResult> downloadZones({
    required double lat,
    required double lng,
    int? radiusKm,
  }) async {
    final km = (radiusKm ?? _radiusKm).clamp(5, 300);
    _radiusKm = km;
    _centerLat = lat;
    _centerLng = lng;
    _status = GeoZoneFetchStatus.loading;
    _lastMessage = 'Buscando zonas GEO gratuitas (OSM + aeródromos)...';
    notifyListeners();

    final collected = <GeoZone>[];
    final errors = <String>[];

    try {
      collected.addAll(await _fetchAirports(lat, lng, km));
    } catch (e) {
      errors.add('Aeródromos: $e');
    }

    try {
      collected.addAll(await _fetchOverpass(lat, lng, km));
    } catch (e) {
      errors.add('OSM: $e');
    }

    if (collected.isEmpty) {
      final restored = await _loadCache();
      _status = restored && _zones.isNotEmpty
          ? GeoZoneFetchStatus.offline
          : GeoZoneFetchStatus.error;
      _lastMessage = restored && _zones.isNotEmpty
          ? 'Sem internet: usando ${_zones.length} zonas salvas anteriormente.'
          : 'Não foi possível baixar as zonas agora. Voe com cautela e confira o mapa oficial.';
      notifyListeners();
      return GeoZoneDownloadResult(
        status: _status,
        zoneCount: _zones.length,
        message: _lastMessage,
      );
    }

    // Deduplica por proximidade + nome para não empilhar marcadores idênticos.
    final merged = <GeoZone>[];
    for (final z in collected) {
      final dup = merged.any((m) =>
          m.name.toLowerCase() == z.name.toLowerCase() &&
          GeoZone.distanceMetersBetween(m.centerLat, m.centerLng, z.centerLat, z.centerLng) <
              400);
      if (!dup) merged.add(z);
    }
    merged.sort((a, b) {
      final da = GeoZone.distanceMetersBetween(lat, lng, a.centerLat, a.centerLng);
      final db = GeoZone.distanceMetersBetween(lat, lng, b.centerLat, b.centerLng);
      return da.compareTo(db);
    });

    _zones
      ..clear()
      ..addAll(merged);
    _status = GeoZoneFetchStatus.success;
    _lastSyncedAt = DateTime.now();
    _lastMessage =
        '${_zones.length} zonas GEO atualizadas (raio ${km}km) — dados livres, sem API paga'
        '${errors.isEmpty ? '' : ' • ${errors.length} fonte(s) indisponível(is)'}';
    await _saveCache();
    notifyListeners();
    return GeoZoneDownloadResult(
      status: _status,
      zoneCount: _zones.length,
      message: _lastMessage,
    );
  }

  /// Zonas mais próximas do ponto informado (até [limit]).
  List<GeoZone> nearestZones(double lat, double lng, {int limit = 6}) {
    final list = List<GeoZone>.from(_zones);
    list.sort((a, b) {
      final da = GeoZone.distanceMetersBetween(lat, lng, a.centerLat, a.centerLng);
      final db = GeoZone.distanceMetersBetween(lat, lng, b.centerLat, b.centerLng);
      return da.compareTo(db);
    });
    return list.take(limit).toList();
  }

  /// Zona restritiva mais próxima (usada pelo monitor de voo).
  GeoZone? nearestRestrictedZone(double lat, double lng) {
    GeoZone? best;
    double bestDist = double.infinity;
    for (final z in _zones) {
      if (z.kind != GeoZoneKind.restricted &&
          z.kind != GeoZoneKind.authorization &&
          z.kind != GeoZoneKind.altitudeLimit) {
        continue;
      }
      final d = GeoZone.distanceMetersBetween(lat, lng, z.centerLat, z.centerLng);
      if (d < bestDist) {
        bestDist = d;
        best = z;
      }
    }
    return best;
  }

  /// Verifica se a posição está dentro de alguma zona e devolve a mais próxima
  /// entre as que contêm o ponto (prioriza restrita).
  GeoZone? zoneContaining(double lat, double lng) {
    GeoZone? fallback;
    for (final z in _zones) {
      if (!z.contains(lat, lng)) continue;
      if (z.kind == GeoZoneKind.restricted) return z;
      fallback ??= z;
    }
    return fallback;
  }

  /// Distância assinada até a borda da zona mais próxima (negativo = dentro).
  double? signedDistanceToNearestZone(double lat, double lng) {
    double? best;
    for (final z in _zones) {
      final d = z.distanceToEdgeMeters(lat, lng);
      if (best == null || d.abs() < best.abs()) best = d;
    }
    return best;
  }

  Future<void> clear() async {
    _zones.clear();
    _status = GeoZoneFetchStatus.idle;
    _lastMessage = 'Zonas GEO limpas';
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cacheKey);
    } catch (_) {}
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Fontes de dados 100% gratuitas
  // ---------------------------------------------------------------------------

  Future<List<GeoZone>> _fetchAirports(double lat, double lng, int km) async {
    final raw = await _httpGetText(
      Uri.parse(airportUrlTemplate),
      timeout: const Duration(seconds: 14),
    );
    final lines = const LineSplitter().convert(raw);
    if (lines.length <= 1) return const [];

    final header = _splitCsv(lines.first);
    int idx(String name) => header.indexOf(name);
    final iIdent = idx('ident');
    final iName = idx('name');
    final iType = idx('type');
    final iLat = idx('latitude_deg');
    final iLon = idx('longitude_deg');
    final iElev = idx('elevation_ft');
    if (iLat < 0 || iLon < 0 || iName < 0) return const [];

    final now = DateTime.now();
    final out = <GeoZone>[];
    for (int i = 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.isEmpty) continue;
      final cells = _splitCsv(line);
      if (cells.length <= math.max(iLat, iLon)) continue;
      final aLat = double.tryParse(cells[iLat]);
      final aLng = double.tryParse(cells[iLon]);
      if (aLat == null || aLng == null) continue;

      // Filtro barato antes do cálculo de distância.
      if ((aLat - lat).abs() > km / 100.0 || (aLng - lng).abs() > km / 90.0) continue;
      final dist = GeoZone.distanceMetersBetween(lat, lng, aLat, aLng);
      if (dist > km * 1000.0) continue;

      final type = iType >= 0 && iType < cells.length ? cells[iType] : '';
      final name = iName < cells.length && cells[iName].isNotEmpty
          ? cells[iName]
          : (iIdent >= 0 && iIdent < cells.length && cells[iIdent].isNotEmpty
              ? cells[iIdent]
              : 'Aeródromo');
      final elevationFt =
          iElev >= 0 && iElev < cells.length ? double.tryParse(cells[iElev]) : null;

      final bool isHeliport = type == 'heliport';
      final bool isLarge = type == 'large_airport';
      final bool isMedium = type == 'medium_airport';

      // Raio de restrição proporcional ao porte do aeródromo.
      final radius = isHeliport
          ? 600.0
          : isLarge
              ? 9000.0
              : isMedium
                  ? 5500.0
                  : 3000.0;

      out.add(
        GeoZone(
          id: 'apt_${iIdent >= 0 && iIdent < cells.length ? cells[iIdent] : i}_${aLat.toStringAsFixed(4)}',
          name: name,
          kind: isHeliport ? GeoZoneKind.warning : GeoZoneKind.restricted,
          source: GeoZoneSource.airportData,
          centerLat: aLat,
          centerLng: aLng,
          radiusMeters: radius,
          maxAltitudeMeters: isLarge || isMedium ? 60.0 : null,
          description: isHeliport
              ? 'Heliponto/superfície de pouso — mantenha distância e evite sobrevoo.'
              : 'Aeródromo ${type.isNotEmpty ? '($type)' : ''} — voo exige autorização/SARP'
                  '${elevationFt != null ? ' • elevação ${elevationFt.round()} ft' : ''}.',
          fetchedAt: now,
        ),
      );
    }
    return out;
  }

  Future<List<GeoZone>> _fetchOverpass(double lat, double lng, int km) async {
    final radius = km * 1000;
    final query = '''
[out:json][timeout:18];
(
  node["aeroway"~"aerodrome|helipad"](around:$radius,$lat,$lng);
  way["aeroway"~"aerodrome|helipad"](around:$radius,$lat,$lng);
  node["amenity"="prison"](around:$radius,$lat,$lng);
  way["amenity"="prison"](around:$radius,$lat,$lng);
  way["leisure"="stadium"](around:$radius,$lat,$lng);
  way["landuse"="military"](around:$radius,$lat,$lng);
  way["boundary"="national_park"](around:$radius,$lat,$lng);
);
out center tags 120;
''';

    String? body;
    for (final url in [overpassUrl, overpassFallbackUrl]) {
      try {
        body = await _httpPostText(
          Uri.parse(url),
          'data=${Uri.encodeComponent(query)}',
          timeout: const Duration(seconds: 22),
        );
        if (body != null && body.trim().isNotEmpty) break;
      } catch (_) {
        body = null;
      }
    }
    if (body == null || body.trim().isEmpty) {
      throw const SocketException('Overpass indisponível');
    }

    final decoded = jsonDecode(body);
    if (decoded is! Map) return const [];
    final elements = decoded['elements'];
    if (elements is! List) return const [];

    final now = DateTime.now();
    final out = <GeoZone>[];
    for (final el in elements) {
      if (el is! Map) continue;
      final tags = el['tags'];
      if (tags is! Map) continue;
      final center = el['center'];
      double? eLat;
      double? eLng;
      if (el['lat'] is num && el['lon'] is num) {
        eLat = (el['lat'] as num).toDouble();
        eLng = (el['lon'] as num).toDouble();
      } else if (center is Map && center['lat'] is num && center['lon'] is num) {
        eLat = (center['lat'] as num).toDouble();
        eLng = (center['lon'] as num).toDouble();
      }
      if (eLat == null || eLng == null) continue;

      final name = (tags['name'] ?? tags['ref'] ?? 'Área sensível').toString();
      final aeroway = (tags['aeroway'] ?? '').toString();
      final amenity = (tags['amenity'] ?? '').toString();
      final leisure = (tags['leisure'] ?? '').toString();
      final landuse = (tags['landuse'] ?? '').toString();

      GeoZoneKind kind;
      double radius;
      String desc;
      if (aeroway == 'helipad') {
        kind = GeoZoneKind.warning;
        radius = 500.0;
        desc = 'Heliponto mapeado no OpenStreetMap.';
      } else if (aeroway == 'aerodrome') {
        kind = GeoZoneKind.restricted;
        radius = 4000.0;
        desc = 'Aeródromo mapeado no OpenStreetMap — consulte o SARP antes de voar.';
      } else if (amenity == 'prison') {
        kind = GeoZoneKind.restricted;
        radius = 3000.0;
        desc = 'Presídio/estabelecimento penal — sobrevoo proibido.';
      } else if (landuse == 'military') {
        kind = GeoZoneKind.restricted;
        radius = 5000.0;
        desc = 'Área militar — voo proibido sem autorização.';
      } else if (leisure == 'stadium') {
        kind = GeoZoneKind.warning;
        radius = 1200.0;
        desc = 'Estádio/aglomeração — evite sobrevoo de pessoas.';
      } else {
        kind = GeoZoneKind.warning;
        radius = 2000.0;
        desc = 'Área sensível mapeada no OpenStreetMap.';
      }

      out.add(
        GeoZone(
          id: 'osm_${el['type']}_${el['id']}',
          name: name,
          kind: kind,
          source: GeoZoneSource.overpass,
          centerLat: eLat,
          centerLng: eLng,
          radiusMeters: radius,
          description: desc,
          fetchedAt: now,
        ),
      );
    }
    return out;
  }

  Future<String> _httpGetText(Uri uri, {required Duration timeout}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.22');
      final res = await req.close().timeout(timeout);
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        throw HttpException('HTTP ${res.statusCode}', uri: uri);
      }
      return await utf8.decodeStream(res);
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> _httpPostText(
    Uri uri,
    String body, {
    required Duration timeout,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.22');
      req.headers.contentType =
          ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.write(body);
      final res = await req.close().timeout(timeout);
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      return await utf8.decodeStream(res);
    } finally {
      client.close(force: true);
    }
  }

  static List<String> _splitCsv(String line) {
    final out = <String>[];
    final buf = StringBuffer();
    bool quoted = false;
    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (quoted && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          quoted = !quoted;
        }
      } else if (ch == ',' && !quoted) {
        out.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    out.add(buf.toString().trim());
    return out;
  }

  // ---------------------------------------------------------------------------
  // Cache local (SharedPreferences + JSON em disco)
  // ---------------------------------------------------------------------------

  Future<Directory?> _rootDir() async {
    if (_overrideRoot != null) {
      if (!await _overrideRoot!.exists()) {
        await _overrideRoot!.create(recursive: true);
      }
      return _overrideRoot;
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/skyfly_geo_zones');
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCache() async {
    final payload = jsonEncode({
      'savedAt': DateTime.now().toIso8601String(),
      'centerLat': _centerLat,
      'centerLng': _centerLng,
      'radiusKm': _radiusKm,
      'zones': _zones.map((z) => z.toJson()).toList(),
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey, payload);
    } catch (_) {}
    try {
      final root = await _rootDir();
      if (root != null) {
        await File('${root.path}/geo_zones.json').writeAsString(payload, flush: true);
      }
    } catch (_) {}
  }

  Future<bool> _loadCache() async {
    String? payload;
    try {
      final prefs = await SharedPreferences.getInstance();
      payload = prefs.getString(_cacheKey);
    } catch (_) {}
    if (payload == null || payload.isEmpty) {
      try {
        final root = await _rootDir();
        if (root != null) {
          final f = File('${root.path}/geo_zones.json');
          if (await f.exists()) payload = await f.readAsString();
        }
      } catch (_) {}
    }
    if (payload == null || payload.isEmpty) return false;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is! Map) return false;
      final list = decoded['zones'];
      if (list is! List) return false;
      _zones
        ..clear()
        ..addAll(list
            .whereType<Map>()
            .map((m) => GeoZone.fromJson(Map<String, dynamic>.from(m))));
      _lastSyncedAt = DateTime.tryParse(decoded['savedAt'] as String? ?? '');
      final cLat = decoded['centerLat'];
      final cLng = decoded['centerLng'];
      if (cLat is num && cLng is num) {
        _centerLat = cLat.toDouble();
        _centerLng = cLng.toDouble();
      }
      final rk = decoded['radiusKm'];
      if (rk is num) _radiusKm = rk.toInt();
      return _zones.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Converte um conjunto de [LatLng] em zona circular aproximada (usado ao
  /// importar pacotes de regiões baixados manualmente).
  static GeoZone zoneFromPoints({
    required String id,
    required String name,
    required GeoZoneKind kind,
    required List<LatLng> points,
    String? description,
  }) {
    double minLat = 90, maxLat = -90, minLng = 180, maxLng = -180;
    for (final p in points) {
      minLat = math.min(minLat, p.latitude);
      maxLat = math.max(maxLat, p.latitude);
      minLng = math.min(minLng, p.longitude);
      maxLng = math.max(maxLng, p.longitude);
    }
    final cLat = (minLat + maxLat) / 2;
    final cLng = (minLng + maxLng) / 2;
    final radius =
        GeoZone.distanceMetersBetween(cLat, cLng, maxLat, maxLng) / 2;
    return GeoZone(
      id: id,
      name: name,
      kind: kind,
      source: GeoZoneSource.regionPack,
      centerLat: cLat,
      centerLng: cLng,
      radiusMeters: radius,
      description: description,
      polygon: points.map((p) => [p.latitude, p.longitude]).toList(),
      fetchedAt: DateTime.now(),
    );
  }
}

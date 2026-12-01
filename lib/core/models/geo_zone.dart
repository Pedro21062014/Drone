import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Tipo de zona GEO/restrição de voo exibida no mapa.
enum GeoZoneKind {
  restricted, // Vermelha — proibido voar (militar, aeroporto, presídio)
  authorization, // Azul — precisa de autorização (entorno de aeródromo)
  altitudeLimit, // Cinza/Laranja — limite de altitude (ex: 60m/120m)
  warning, // Amarela — heliponto, estádio, área sensível
  recommended, // Verde — Fly Spot / área livre recomendada
}

/// Fonte de origem do dado da zona (transparência para o piloto).
enum GeoZoneSource {
  overpass, // OpenStreetMap via Overpass API (gratuito, sem chave de API)
  airportData, // Base pública de aeródromos (OurAirports, domínio público)
  regionPack, // Pacote de regiões baixado manualmente pelo piloto
  userDefined, // Zona criada pelo piloto no app
}

/// Zona GEO circular (a forma mais comum para aeródromos/helipontos) com
/// geometria poligonal opcional quando o dado original vem do OpenStreetMap.
class GeoZone {
  final String id;
  final String name;
  final GeoZoneKind kind;
  final GeoZoneSource source;
  final double centerLat;
  final double centerLng;
  final double radiusMeters;
  final double? maxAltitudeMeters;
  final String? description;
  final List<List<double>>? polygon; // pares [lat, lng]
  final DateTime fetchedAt;

  const GeoZone({
    required this.id,
    required this.name,
    required this.kind,
    this.source = GeoZoneSource.overpass,
    required this.centerLat,
    required this.centerLng,
    required this.radiusMeters,
    this.maxAltitudeMeters,
    this.description,
    this.polygon,
    required this.fetchedAt,
  });

  LatLng get center => LatLng(centerLat, centerLng);

  List<LatLng> get polygonPoints => (polygon ?? const [])
      .map((p) => LatLng(p[0], p[1]))
      .toList(growable: false);

  bool get isPolygon => polygon != null && polygon!.length >= 3;

  String get kindLabel {
    switch (kind) {
      case GeoZoneKind.restricted:
        return 'Restrita';
      case GeoZoneKind.authorization:
        return 'Autorização';
      case GeoZoneKind.altitudeLimit:
        return 'Limite de Altitude';
      case GeoZoneKind.warning:
        return 'Alerta';
      case GeoZoneKind.recommended:
        return 'Recomendada';
    }
  }

  String get sourceLabel {
    switch (source) {
      case GeoZoneSource.overpass:
        return 'OpenStreetMap (Overpass)';
      case GeoZoneSource.airportData:
        return 'Base pública de aeródromos';
      case GeoZoneSource.regionPack:
        return 'Pacote de regiões offline';
      case GeoZoneSource.userDefined:
        return 'Definida pelo piloto';
    }
  }

  /// Distância métrica aproximada do ponto até a borda da zona.
  /// Positivo = fora da zona; negativo = dentro (profundidade).
  double distanceToEdgeMeters(double lat, double lng) {
    if (isPolygon) {
      final inside = _pointInPolygon(lat, lng);
      final edge = _distanceToPolygonMeters(lat, lng);
      return inside ? -edge : edge;
    }
    final d = _haversineMeters(lat, lng, centerLat, centerLng);
    return d - radiusMeters;
  }

  bool contains(double lat, double lng) => distanceToEdgeMeters(lat, lng) <= 0;

  bool _pointInPolygon(double lat, double lng) {
    final pts = polygon!;
    bool inside = false;
    for (int i = 0, j = pts.length - 1; i < pts.length; j = i++) {
      final yi = pts[i][0], xi = pts[i][1];
      final yj = pts[j][0], xj = pts[j][1];
      final intersect =
          ((yi > lat) != (yj > lat)) && (lng < (xj - xi) * (lat - yi) / (yj - yi) + xi);
      if (intersect) inside = !inside;
    }
    return inside;
  }

  double _distanceToPolygonMeters(double lat, double lng) {
    final pts = polygon!;
    double best = double.infinity;
    for (int i = 0; i < pts.length; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % pts.length];
      final d = _distanceToSegmentMeters(lat, lng, a[0], a[1], b[0], b[1]);
      if (d < best) best = d;
    }
    return best == double.infinity ? 0.0 : best;
  }

  static double _distanceToSegmentMeters(
    double pLat,
    double pLng,
    double aLat,
    double aLng,
    double bLat,
    double bLng,
  ) {
    // Projeção equiretangular local (suficiente para poucos quilômetros).
    final cos = math.cos(pLat * math.pi / 180.0);
    double sx(double lng) => (lng - pLng) * 111320.0 * cos;
    double sy(double lat) => (lat - pLat) * 110540.0;
    final ax = sx(aLng), ay = sy(aLat);
    final bx = sx(bLng), by = sy(bLat);
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    double t = len2 <= 1e-9 ? 0.0 : (-(ax * dx + ay * dy) / len2);
    t = t.clamp(0.0, 1.0);
    final cx = ax + dx * t, cy = ay + dy * t;
    return math.sqrt(cx * cx + cy * cy);
  }

  static double _haversineMeters(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLng = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return 2 * r * math.asin(math.min(1.0, math.sqrt(a)));
  }

  static double distanceMetersBetween(double lat1, double lng1, double lat2, double lng2) =>
      _haversineMeters(lat1, lng1, lat2, lng2);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'source': source.name,
        'centerLat': centerLat,
        'centerLng': centerLng,
        'radiusMeters': radiusMeters,
        'maxAltitudeMeters': maxAltitudeMeters,
        'description': description,
        'polygon': polygon,
        'fetchedAt': fetchedAt.toIso8601String(),
      };

  factory GeoZone.fromJson(Map<String, dynamic> json) {
    final rawPoly = json['polygon'];
    return GeoZone(
      id: json['id'] as String? ?? 'zone_${json['centerLat']}_${json['centerLng']}',
      name: json['name'] as String? ?? 'Zona GEO',
      kind: GeoZoneKind.values.firstWhere(
        (k) => k.name == json['kind'],
        orElse: () => GeoZoneKind.warning,
      ),
      source: GeoZoneSource.values.firstWhere(
        (s) => s.name == json['source'],
        orElse: () => GeoZoneSource.overpass,
      ),
      centerLat: (json['centerLat'] as num?)?.toDouble() ?? 0.0,
      centerLng: (json['centerLng'] as num?)?.toDouble() ?? 0.0,
      radiusMeters: (json['radiusMeters'] as num?)?.toDouble() ?? 0.0,
      maxAltitudeMeters: (json['maxAltitudeMeters'] as num?)?.toDouble(),
      description: json['description'] as String?,
      polygon: rawPoly is List
          ? rawPoly
              .whereType<List>()
              .map((p) => p
                  .whereType<num>()
                  .map((v) => v.toDouble())
                  .toList(growable: false))
              .where((p) => p.length >= 2)
              .toList(growable: false)
          : null,
      fetchedAt: DateTime.tryParse(json['fetchedAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/managers/geo_zone_service.dart';
import '../../core/managers/offline_map_cache_manager.dart';
import '../../core/models/geo_zone.dart';
import '../widgets/alert_settings_sheet.dart';
import '../../core/theme/dji_theme.dart';

/// Mapa Pré-Voo (Fly Spots & Zonas GEO) com localização GPS real do usuário,
/// alternância Satélite / Mapa Padrão, cache offline de tiles de satélite
/// multi-zoom por região e botão Centralizar no GPS.
class PreflightMapScreen extends StatefulWidget {
  const PreflightMapScreen({super.key});

  @override
  State<PreflightMapScreen> createState() => _PreflightMapScreenState();
}

class _PreflightMapScreenState extends State<PreflightMapScreen> {
  final MapController _mapController = MapController();
  bool _showGeoZones = true;
  bool _satellite = false; // padrão: mapa (grátis, sem chave). Satélite é opcional
  bool _locating = false;
  bool _autoZonesChecked = false;

  @override
  void initState() {
    super.initState();
    OfflineMapCacheManager.instance.ensureInitialized();
    GeoZoneService.instance.ensureLoaded();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _centerOnUserGps();
      await _autoDownloadZonesIfNeeded();
    });
  }

  /// Baixa as zonas GEO automaticamente na primeira abertura (dados livres).
  Future<void> _autoDownloadZonesIfNeeded() async {
    if (_autoZonesChecked) return;
    _autoZonesChecked = true;
    final svc = GeoZoneService.instance;
    if (svc.zones.isNotEmpty || svc.isLoading) return;
    final center = context.read<DroneController>().userLocation;
    if (center == null) return;
    if (!mounted) return;
    await _downloadZones(center, silent: true);
  }

  Future<void> _downloadZones(LatLng center, {bool silent = false}) async {
    final svc = GeoZoneService.instance;
    final result = await svc.downloadZones(
      lat: center.latitude,
      lng: center.longitude,
    );
    if (!mounted) return;
    if (!silent || result.zoneCount == 0) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 5),
            backgroundColor: result.zoneCount > 0
                ? const Color(0xEB0E2A1C)
                : const Color(0xEB2A1414),
            content: Text(
              result.message,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
        );
    }
  }

  static Color _zoneColor(GeoZoneKind kind) {
    switch (kind) {
      case GeoZoneKind.restricted:
        return DjiTheme.djiRed;
      case GeoZoneKind.authorization:
        return DjiTheme.primaryBlue;
      case GeoZoneKind.altitudeLimit:
        return Colors.orange;
      case GeoZoneKind.warning:
        return DjiTheme.djiYellow;
      case GeoZoneKind.recommended:
        return DjiTheme.djiGreen;
    }
  }

  Future<void> _centerOnUserGps() async {
    setState(() => _locating = true);
    final pos = await context.read<DroneController>().requestUserLocation();
    if (!mounted) return;
    setState(() => _locating = false);
    if (pos != null) {
      _mapController.move(pos, 15.0);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'Ative o GPS e permita acesso à localização para centralizar o mapa.'),
        ),
      );
    }
  }

  void _openOfflineMapsSheet(LatLng currentCenter) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: DjiTheme.surfaceDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _OfflineMapsSheet(
        initialCenter: currentCenter,
        onJumpToRegion: (region) {
          Navigator.pop(context);
          _mapController.move(
            LatLng(region.centerLat, region.centerLng),
            region.minZoom.toDouble().clamp(12.0, 17.0),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final center = ctrl.userLocation ??
        LatLng(ctrl.telemetry.latitude, ctrl.telemetry.longitude);

    return ListenableBuilder(
      listenable: OfflineMapCacheManager.instance,
      builder: (context, _) {
        final cacheMgr = OfflineMapCacheManager.instance;
        final prog = cacheMgr.progress;
        final regions = cacheMgr.regions;

        return Scaffold(
          appBar: AppBar(
            backgroundColor: DjiTheme.surfaceDark,
            title: const Text('Fly Spots & Zonas GEO',
                style: TextStyle(fontSize: 16)),
            actions: [
              IconButton(
                tooltip: 'Mapas Satélite Offline (${regions.length})',
                icon: Badge(
                  isLabelVisible: regions.isNotEmpty || prog.isDownloading,
                  label: Text(
                    prog.isDownloading ? '↓' : '${regions.length}',
                    style: const TextStyle(fontSize: 9),
                  ),
                  child: Icon(
                    Icons.download_for_offline_outlined,
                    color: prog.isDownloading
                        ? DjiTheme.djiGreen
                        : Colors.white,
                  ),
                ),
                onPressed: () {
                  LatLng target = center;
                  try {
                    target = _mapController.camera.center;
                  } catch (_) {}
                  _openOfflineMapsSheet(target);
                },
              ),
              IconButton(
                tooltip: 'Baixar / atualizar zonas GEO (grátis, sem API)',
                icon: GeoZoneService.instance.isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Badge(
                        isLabelVisible:
                            GeoZoneService.instance.zones.isNotEmpty,
                        label: Text('${GeoZoneService.instance.zones.length}',
                            style: const TextStyle(fontSize: 9)),
                        child: const Icon(Icons.public),
                      ),
                onPressed: GeoZoneService.instance.isLoading
                    ? null
                    : () {
                        LatLng target = center;
                        try {
                          target = _mapController.camera.center;
                        } catch (_) {}
                        _downloadZones(target);
                      },
              ),
              IconButton(
                tooltip: 'Alternar Satélite / Mapa',
                icon: Icon(
                  _satellite ? Icons.satellite : Icons.map_outlined,
                  color: Colors.white,
                ),
                onPressed: () => setState(() => _satellite = !_satellite),
              ),
              IconButton(
                tooltip: 'Alternar Zonas GEO',
                icon: Icon(
                  _showGeoZones ? Icons.layers : Icons.layers_outlined,
                  color: _showGeoZones ? DjiTheme.primaryBlue : Colors.white54,
                ),
                onPressed: () => setState(() => _showGeoZones = !_showGeoZones),
              ),
              IconButton(
                tooltip: 'Centralizar no meu GPS',
                icon: _locating
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.my_location),
                onPressed: _centerOnUserGps,
              ),
              IconButton(
                tooltip: 'Configurar avisos de voo (som)',
                icon: const Icon(Icons.notifications_active_outlined),
                onPressed: () => AlertSettingsSheet.show(context),
              ),
              IconButton(
                tooltip: 'Legenda de Zonas',
                icon: const Icon(Icons.info_outline),
                onPressed: _showLegendDialog,
              ),
            ],
          ),
          body: Stack(
            children: [
              FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: center,
                  initialZoom: 14.5,
                  minZoom: 3,
                  maxZoom: 19,
                  backgroundColor: const Color(0xFF141922),
                ),
                children: [
                  TileLayer(
                    urlTemplate: _satellite
                        ? OfflineMapCacheManager.satelliteUrlTemplate
                        : OfflineMapCacheManager.streetUrlTemplate,
                    userAgentPackageName: 'com.skyfly.l900',
                    tileProvider: CachedSatelliteTileProvider(
                      layerKey: _satellite
                          ? OfflineMapCacheManager.satelliteLayerKey
                          : OfflineMapCacheManager.streetLayerKey,
                    ),
                  ),
                  if (_showGeoZones) ...[
                    if (GeoZoneService.instance.zones.any((z) => z.isPolygon))
                      PolygonLayer(
                        polygons: GeoZoneService.instance.zones
                            .where((z) => z.isPolygon)
                            .map(
                              (z) => Polygon(
                                points: z.polygonPoints,
                                color: _zoneColor(z.kind).withValues(alpha: 0.14),
                                borderColor: _zoneColor(z.kind),
                                borderStrokeWidth: 1.6,
                              ),
                            )
                            .toList(),
                      ),
                    CircleLayer(
                      circles: [
                        CircleMarker(
                          point: center,
                          radius: 450,
                          useRadiusInMeter: true,
                          color: DjiTheme.djiGreen.withValues(alpha: 0.14),
                          borderColor: DjiTheme.djiGreen,
                          borderStrokeWidth: 2,
                        ),
                        ...GeoZoneService.instance.zones.map(
                          (z) => CircleMarker(
                            point: z.center,
                            radius: z.radiusMeters,
                            useRadiusInMeter: true,
                            color: _zoneColor(z.kind).withValues(alpha: 0.13),
                            borderColor: _zoneColor(z.kind),
                            borderStrokeWidth: 1.6,
                          ),
                        ),
                        ...regions.map(
                          (r) => CircleMarker(
                            point: LatLng(r.centerLat, r.centerLng),
                            radius: r.radiusMeters,
                            useRadiusInMeter: true,
                            color: DjiTheme.primaryBlue.withValues(alpha: 0.08),
                            borderColor: DjiTheme.primaryBlue,
                            borderStrokeWidth: 1.2,
                          ),
                        ),
                      ],
                    ),
                  ],
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: center,
                        width: 30,
                        height: 30,
                        child: Container(
                          decoration: BoxDecoration(
                            color: DjiTheme.primaryBlue,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2.5),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (prog.isDownloading)
                Positioned(
                  top: 12,
                  left: 16,
                  right: 16,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: DjiTheme.hudGlassStrong,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: DjiTheme.primaryBlue),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.downloading,
                                color: DjiTheme.primaryBlue, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Baixando "${prog.regionName}": ${prog.downloaded}/${prog.total} tiles (${(prog.bytesDownloaded / (1024 * 1024)).toStringAsFixed(1)} MB)',
                                style: const TextStyle(
                                    fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                            TextButton(
                              onPressed: cacheMgr.cancelDownload,
                              child: const Text('Cancelar',
                                  style: TextStyle(color: DjiTheme.djiRed)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: prog.fraction,
                          backgroundColor: Colors.white12,
                          color: DjiTheme.djiGreen,
                        ),
                      ],
                    ),
                  ),
                ),
              // Cartão de zonas GEO encontradas próximas a você
              Positioned(
                left: 16,
                right: 16,
                bottom: 92,
                child: GeoZoneService.instance.zones.isEmpty
                    ? const SizedBox.shrink()
                    : Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: DjiTheme.hudGlassStrong,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.shield_outlined,
                                color: DjiTheme.djiRed, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${GeoZoneService.instance.zones.length} zonas GEO no raio de '
                                '${GeoZoneService.instance.radiusKm} km • '
                                '${GeoZoneService.instance.zones.where((z) => z.kind == GeoZoneKind.restricted).length} restritas',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                            TextButton(
                              onPressed: () => _showNearbyZonesSheet(center),
                              child: const Text('Ver lista',
                                  style: TextStyle(fontSize: 11.5)),
                            ),
                          ],
                        ),
                      ),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 16,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: DjiTheme.hudGlassStrong,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle, color: DjiTheme.djiGreen),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              ctrl.userLocation != null
                                  ? 'Localização GPS Real Ativa'
                                  : 'Aguardando GPS do aparelho...',
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            Text(
                              '${center.latitude.toStringAsFixed(5)}, ${center.longitude.toStringAsFixed(5)} • ${regions.length} região(ões) offline',
                              style: const TextStyle(
                                  color: DjiTheme.textSecondary, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: DjiTheme.primaryBlue,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                        ),
                        onPressed: () {
                          LatLng target = center;
                          try {
                            target = _mapController.camera.center;
                          } catch (_) {}
                          _openOfflineMapsSheet(target);
                        },
                        icon: const Icon(Icons.cloud_download_outlined,
                            size: 16),
                        label: const Text('Offline',
                            style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showNearbyZonesSheet(LatLng center) {
    final zones = GeoZoneService.instance.nearestZones(
      center.latitude,
      center.longitude,
      limit: 25,
    );
    showModalBottomSheet(
      context: context,
      backgroundColor: DjiTheme.surfaceDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
              child: Row(
                children: [
                  const Icon(Icons.shield_outlined, color: DjiTheme.djiRed),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Zonas GEO próximas (${zones.length})',
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: zones.length,
                itemBuilder: (ctx, i) {
                  final z = zones[i];
                  final dist = GeoZone.distanceMetersBetween(
                    center.latitude,
                    center.longitude,
                    z.centerLat,
                    z.centerLng,
                  );
                  return ListTile(
                    dense: true,
                    leading: Icon(
                      z.kind == GeoZoneKind.restricted
                          ? Icons.block
                          : (z.kind == GeoZoneKind.warning
                              ? Icons.warning_amber
                              : Icons.info_outline),
                      color: _zoneColor(z.kind),
                    ),
                    title: Text(z.name, style: const TextStyle(fontSize: 13)),
                    subtitle: Text(
                      '${z.kindLabel} • ${(dist / 1000).toStringAsFixed(dist < 1000 ? 2 : 1)} km'
                      '${z.maxAltitudeMeters != null ? ' • limite ${z.maxAltitudeMeters!.round()} m' : ''}\n'
                      '${z.description ?? ''}',
                      style: const TextStyle(
                          fontSize: 11, color: DjiTheme.textSecondary),
                    ),
                    isThreeLine: true,
                    onTap: () {
                      Navigator.pop(context);
                      _mapController.move(z.center, 14.0);
                    },
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(
                'Fonte: ${zones.isEmpty ? '—' : zones.first.sourceLabel} • dados públicos, sem API paga',
                style: const TextStyle(
                    fontSize: 10, color: DjiTheme.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showLegendDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Código de Cores das Zonas GEO'),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _LegendRow(Colors.red, 'Restrita (Vermelha)',
                'Aeroportos/presídios — voo proibido.'),
            _LegendRow(Colors.blue, 'Autorização (Azul)',
                'Entorno de aeródromos / áreas offline salvas.'),
            _LegendRow(Colors.grey, 'Altitude (Cinza)',
                'Limita altitude (ex: 60m ou 120m).'),
            _LegendRow(Colors.amber, 'Alerta (Amarela)',
                'Helipontos, estádios, reservas.'),
            _LegendRow(DjiTheme.djiGreen, 'Recomendada (Verde)',
                'Parques abertos e Fly Spots.'),
            _LegendRow(Colors.white54, 'Fonte dos dados',
                'OpenStreetMap (Overpass) + base pública de aeródromos: gratuitos, baixados direto no aparelho e guardados para uso offline.'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }
}

class _OfflineMapsSheet extends StatefulWidget {
  final LatLng initialCenter;
  final ValueChanged<OfflineMapRegion> onJumpToRegion;

  const _OfflineMapsSheet({
    required this.initialCenter,
    required this.onJumpToRegion,
  });

  @override
  State<_OfflineMapsSheet> createState() => _OfflineMapsSheetState();
}

class _OfflineMapsSheetState extends State<_OfflineMapsSheet> {
  late final TextEditingController _nameCtrl;
  double _radiusMeters = 1500;
  int _minZoom = 13;
  int _maxZoom = 17;
  bool _includeStreet = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(
      text:
          'Spot ${widget.initialCenter.latitude.toStringAsFixed(3)}, ${widget.initialCenter.longitude.toStringAsFixed(3)}',
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: OfflineMapCacheManager.instance,
      builder: (context, _) {
        final mgr = OfflineMapCacheManager.instance;
        final prog = mgr.progress;
        final estTiles = OfflineMapCacheManager.computeTilesForRadius(
              centerLat: widget.initialCenter.latitude,
              centerLng: widget.initialCenter.longitude,
              radiusMeters: _radiusMeters,
              minZoom: _minZoom,
              maxZoom: _maxZoom,
            ).length *
            (_includeStreet ? 2 : 1);

        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 16,
            bottom: MediaQuery.of(context).viewInsets.bottom + 16,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.satellite_alt,
                        color: DjiTheme.primaryBlue),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Mapas de Satélite Offline (Multi-Zoom)',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const Text(
                  'Baixe a área do mapa em casa com internet para usar o satélite offline no campo (Wi-Fi do drone sem internet).',
                  style: TextStyle(color: DjiTheme.textSecondary, fontSize: 11.5),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _nameCtrl,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(
                    labelText: 'Nome da Região',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Text('Raio: ', style: TextStyle(fontSize: 12)),
                    const SizedBox(width: 6),
                    ...[500.0, 1500.0, 3000.0].map(
                      (r) => Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(
                            r >= 1000
                                ? '${(r / 1000).toStringAsFixed(1)} km'
                                : '${r.round()} m',
                            style: const TextStyle(fontSize: 11),
                          ),
                          selected: _radiusMeters == r,
                          onSelected: (_) => setState(() => _radiusMeters = r),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('Z13–Z17 (Padrão)',
                          style: TextStyle(fontSize: 11)),
                      selected: _minZoom == 13 && _maxZoom == 17,
                      onSelected: (_) => setState(() {
                        _minZoom = 13;
                        _maxZoom = 17;
                      }),
                    ),
                    ChoiceChip(
                      label: const Text('Z14–Z18 (HD)',
                          style: TextStyle(fontSize: 11)),
                      selected: _minZoom == 14 && _maxZoom == 18,
                      onSelected: (_) => setState(() {
                        _minZoom = 14;
                        _maxZoom = 18;
                      }),
                    ),
                    ChoiceChip(
                      label: const Text('Z12–Z16 (Amplo)',
                          style: TextStyle(fontSize: 11)),
                      selected: _minZoom == 12 && _maxZoom == 16,
                      onSelected: (_) => setState(() {
                        _minZoom = 12;
                        _maxZoom = 16;
                      }),
                    ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Incluir camada Mapa Padrão também',
                      style: TextStyle(fontSize: 12.5)),
                  value: _includeStreet,
                  onChanged: (v) => setState(() => _includeStreet = v),
                ),
                if (prog.isDownloading) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Baixando "${prog.regionName}": ${prog.downloaded}/${prog.total} tiles (${(prog.bytesDownloaded / (1024 * 1024)).toStringAsFixed(1)} MB)',
                    style: const TextStyle(
                        color: DjiTheme.djiGreen,
                        fontSize: 12,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: prog.fraction),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: OutlinedButton(
                      onPressed: mgr.cancelDownload,
                      child: const Text('Cancelar Download',
                          style: TextStyle(color: DjiTheme.djiRed)),
                    ),
                  ),
                ] else
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: DjiTheme.primaryBlue,
                      ),
                      onPressed: () {
                        final title = _nameCtrl.text.trim().isEmpty
                            ? 'Região Offline'
                            : _nameCtrl.text.trim();
                        mgr.downloadRegion(
                          name: title,
                          centerLat: widget.initialCenter.latitude,
                          centerLng: widget.initialCenter.longitude,
                          radiusMeters: _radiusMeters,
                          minZoom: _minZoom,
                          maxZoom: _maxZoom,
                          includeStreet: _includeStreet,
                        );
                      },
                      icon: const Icon(Icons.download),
                      label: Text(
                        'Baixar Área (~$estTiles tiles • ~${(estTiles * 0.025).toStringAsFixed(1)} MB)',
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                Text(
                  'Regiões Salvas (${mgr.regions.length})',
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                if (mgr.regions.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Nenhuma região offline salva ainda.',
                      style: TextStyle(
                          color: DjiTheme.textSecondary, fontSize: 12),
                    ),
                  )
                else
                  ...mgr.regions.map(
                    (r) => Card(
                      color: const Color(0xFF1A1D24),
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.map,
                            color: DjiTheme.djiGreen, size: 22),
                        title: Text(r.name,
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          'Z${r.minZoom}–Z${r.maxZoom} • ${(r.radiusMeters / 1000).toStringAsFixed(1)}km • ${r.tileCount} tiles (${r.sizeMb.toStringAsFixed(1)} MB)\n${DateFormat('dd/MM HH:mm').format(r.createdAt)}',
                          style: const TextStyle(
                              fontSize: 11, color: DjiTheme.textSecondary),
                        ),
                        isThreeLine: true,
                        onTap: () => widget.onJumpToRegion(r),
                        trailing: IconButton(
                          tooltip: 'Excluir região',
                          icon: const Icon(Icons.delete_outline,
                              color: DjiTheme.djiRed),
                          onPressed: () => mgr.deleteRegion(r.id),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LegendRow extends StatelessWidget {
  final Color color;
  final String title;
  final String desc;
  const _LegendRow(this.color, this.title, this.desc);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 12,
            height: 12,
            margin: const EdgeInsets.only(top: 3, right: 8),
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 13)),
                Text(desc,
                    style: const TextStyle(
                        color: DjiTheme.textSecondary, fontSize: 11)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

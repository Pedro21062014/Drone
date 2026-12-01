import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/managers/geo_zone_service.dart';
import '../../core/managers/offline_map_cache_manager.dart';
import '../../core/models/flight_record.dart';
import '../../core/models/geo_zone.dart';
import '../../core/theme/dji_theme.dart';
import 'flight_replay_screen.dart';

/// Perfil do Piloto, Replay Contínuo de Telemetria (JSON Único), Regiões Offline e "Find My Drone".
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _satellite = true;
  bool _showGeoZones = false;
  bool _downloadingZones = false;

  @override
  void initState() {
    super.initState();
    OfflineMapCacheManager.instance.ensureInitialized();
    GeoZoneService.instance.ensureLoaded();
  }

  Future<void> _downloadGeoZones(LatLng center) async {
    setState(() => _downloadingZones = true);
    final res = await GeoZoneService.instance.downloadZones(
      lat: center.latitude,
      lng: center.longitude,
    );
    if (!mounted) return;
    setState(() {
      _downloadingZones = false;
      _showGeoZones = res.zoneCount > 0;
    });
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 5),
          backgroundColor: res.zoneCount > 0
              ? const Color(0xEB0E2A1C)
              : const Color(0xEB2A1414),
          content: Text(
            res.message,
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
        ),
      );
  }

  /// Gera e salva o vídeo do voo (mapa + caminho) direto da lista de histórico.
  Future<void> _exportFlightVideo(
    BuildContext context,
    DroneController ctrl,
    FlightRecordSummary rec,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          backgroundColor: Color(0xEB10131A),
          duration: Duration(seconds: 3),
          content: Text(
            'Gerando o vídeo do voo (mapa + caminho)… pode levar alguns segundos.',
            style: TextStyle(color: Colors.white, fontSize: 12),
          ),
        ),
      );
    String message;
    try {
      message = await ctrl.exportFlightVideo(rec);
    } catch (e) {
      message = 'Falha ao gerar o vídeo: $e';
    }
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xEB10131A),
          duration: const Duration(seconds: 4),
          content: Text(message,
              style: const TextStyle(color: Colors.white, fontSize: 12)),
        ),
      );
  }

  Future<void> _confirmDeleteRecord(
    BuildContext context,
    DroneController ctrl,
    FlightRecordSummary rec,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Excluir gravação de voo?'),
        content: Text(
          'Remover "${rec.title}" (${rec.sampleCount} amostras) do dispositivo?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: DjiTheme.djiRed),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ctrl.deleteFlightRecord(rec.id);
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

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final records = ctrl.flightRecords;
    final logs = ctrl.flightLogs;

    final totalCount = records.isNotEmpty ? records.length : logs.length;
    final totalSec = records.isNotEmpty
        ? records.fold<int>(0, (acc, e) => acc + e.durationSeconds)
        : logs.fold<int>(0, (acc, e) => acc + e.durationSeconds);
    final totalMin = (totalSec / 60).round();
    final lastDist = records.isNotEmpty
        ? records.first.maxDistanceMeters.round()
        : (logs.isNotEmpty ? logs.first.maxDistanceMeters.round() : 0);

    final lastPos = ctrl.lastKnownDroneLatLng ??
        LatLng(ctrl.telemetry.latitude, ctrl.telemetry.longitude);

    return Scaffold(
      appBar: AppBar(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Perfil, Replay de Voo & Find My Drone',
            style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: 'Baixar zonas GEO gratuitas (OSM + aeródromos)',
            icon: _downloadingZones
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Badge(
                    isLabelVisible: GeoZoneService.instance.zones.isNotEmpty,
                    label: Text('${GeoZoneService.instance.zones.length}',
                        style: const TextStyle(fontSize: 9)),
                    child: const Icon(Icons.public),
                  ),
            onPressed: _downloadingZones
                ? null
                : () => _downloadGeoZones(
                      ctrl.lastKnownDroneLatLng ??
                          LatLng(ctrl.telemetry.latitude, ctrl.telemetry.longitude),
                    ),
          ),
          IconButton(
            tooltip: 'Mostrar zonas GEO no mapa',
            icon: Icon(
              _showGeoZones ? Icons.layers : Icons.layers_outlined,
              color: _showGeoZones ? DjiTheme.primaryBlue : null,
            ),
            onPressed: () => setState(() => _showGeoZones = !_showGeoZones),
          ),
          IconButton(
            tooltip: 'Alternar Satélite / Mapa',
            icon: Icon(_satellite ? Icons.satellite : Icons.map_outlined),
            onPressed: () => setState(() => _satellite = !_satellite),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 1. Cartão de Estatísticas
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: DjiTheme.surfaceDark,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _StatItem('Voos', '$totalCount'),
                _StatItem('Tempo', '$totalMin min'),
                _StatItem('Última Dist.', '$lastDist m'),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // 2. Find My Drone (Offline-first Satellite)
          const Text(
            'Find My Drone (Última Coordenada GPS Salva)',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          const SizedBox(height: 8),
          Container(
            height: 190,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white24),
            ),
            clipBehavior: Clip.antiAlias,
            child: FlutterMap(
              options: MapOptions(
                initialCenter: lastPos,
                initialZoom: 16.5,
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
                if (_showGeoZones)
                  CircleLayer(
                    circles: GeoZoneService.instance.zones
                        .map(
                          (z) => CircleMarker(
                            point: z.center,
                            radius: z.radiusMeters,
                            useRadiusInMeter: true,
                            color: _zoneColor(z.kind).withValues(alpha: 0.16),
                            borderColor: _zoneColor(z.kind),
                            borderStrokeWidth: 1.4,
                          ),
                        )
                        .toList(),
                  ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: lastPos,
                      width: 36,
                      height: 36,
                      child: const Icon(Icons.location_on,
                          color: DjiTheme.djiRed, size: 34),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Coordenadas: ${lastPos.latitude.toStringAsFixed(6)}, ${lastPos.longitude.toStringAsFixed(6)}',
            style: const TextStyle(color: DjiTheme.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 18),

          // 3. Gravações de Telemetria (JSON Único Contínuo + Replay estilo vídeo)
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Gravações de Voo (Replay Telemetria JSON)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
              if (ctrl.isRecordingFlightRecord)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: DjiTheme.djiGreen.withAlpha(40),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: DjiTheme.djiGreen),
                  ),
                  child: Text(
                    'REC ${ctrl.activeFlightSampleCount} pts',
                    style: const TextStyle(
                      color: DjiTheme.djiGreen,
                      fontSize: 10.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (records.isEmpty)
            const Text(
              'Nenhuma gravação contínua salva ainda. Conecte ao drone ou simulador para gravar automaticamente.',
              style: TextStyle(color: DjiTheme.textSecondary, fontSize: 12),
            )
          else
            ...records.map(
              (rec) => Card(
                color: DjiTheme.surfaceDark,
                child: ListTile(
                  leading: const Icon(Icons.play_circle_fill,
                      color: DjiTheme.primaryBlue, size: 30),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          '${rec.title} • ${rec.durationSeconds}s',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: (rec.isGpsFlight
                                  ? DjiTheme.djiGreen
                                  : DjiTheme.djiYellow)
                              .withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: rec.isGpsFlight
                                ? DjiTheme.djiGreen
                                : DjiTheme.djiYellow,
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          rec.resolvedEnvironmentLabel,
                          style: TextStyle(
                            color: rec.isGpsFlight
                                ? DjiTheme.djiGreen
                                : DjiTheme.djiYellow,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  subtitle: Text(
                    'Alt Máx: ${rec.maxAltitudeMeters.toStringAsFixed(1)}m | Dist: ${rec.maxDistanceMeters.toStringAsFixed(1)}m | Vel: ${rec.maxSpeedMs.toStringAsFixed(1)}m/s\nSTS: ${rec.maxSatellites} sats | Vento: ${rec.maxWindMs.toStringAsFixed(1)}m/s | Bat Mín: ${rec.minBatteryPercent.round()}% • ${rec.sampleCount} pts',
                    style: const TextStyle(
                        fontSize: 11, color: DjiTheme.textSecondary),
                  ),
                  isThreeLine: true,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => FlightReplayScreen(summary: rec),
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Reproduzir Voo',
                        icon: const Icon(Icons.play_arrow,
                            color: DjiTheme.djiGreen),
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => FlightReplayScreen(summary: rec),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Baixar vídeo do voo (mapa + caminho)',
                        icon: const Icon(Icons.download_for_offline_outlined,
                            color: DjiTheme.djiGreen),
                        onPressed: () => _exportFlightVideo(context, ctrl, rec),
                      ),
                      IconButton(
                        tooltip: 'Excluir gravação',
                        icon: const Icon(Icons.delete_outline,
                            color: DjiTheme.djiRed),
                        onPressed: () =>
                            _confirmDeleteRecord(context, ctrl, rec),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          const SizedBox(height: 18),

          // 4. Regiões Satélite Offline Salvas
          ListenableBuilder(
            listenable: OfflineMapCacheManager.instance,
            builder: (context, _) {
              final mgr = OfflineMapCacheManager.instance;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Mapas Satélite Offline Salvos (${mgr.regions.length})',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(height: 8),
                  if (mgr.regions.isEmpty)
                    const Text(
                      'Nenhuma área baixada. Abra "Fly Spots" na tela inicial para baixar regiões de satélite offline.',
                      style: TextStyle(
                          color: DjiTheme.textSecondary, fontSize: 12),
                    )
                  else
                    ...mgr.regions.map(
                      (r) => Card(
                        color: DjiTheme.surfaceDark,
                        child: ListTile(
                          leading: const Icon(Icons.satellite_alt,
                              color: DjiTheme.djiGreen),
                          title: Text(r.name,
                              style: const TextStyle(fontSize: 13)),
                          subtitle: Text(
                            'Z${r.minZoom}–Z${r.maxZoom} • ${r.tileCount} tiles (${r.sizeMb.toStringAsFixed(1)} MB)',
                            style: const TextStyle(
                                fontSize: 11, color: DjiTheme.textSecondary),
                          ),
                          trailing: IconButton(
                            tooltip: 'Excluir mapa offline',
                            icon: const Icon(Icons.delete_outline,
                                color: DjiTheme.djiRed),
                            onPressed: () => mgr.deleteRegion(r.id),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),

          if (logs.isNotEmpty) ...[
            const SizedBox(height: 18),
            const Text(
              'Histórico Resumido (Flight Logs)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            const SizedBox(height: 8),
            ...logs.map(
              (log) => Card(
                color: DjiTheme.surfaceDark,
                child: ListTile(
                  leading:
                      const Icon(Icons.flight, color: DjiTheme.primaryBlue),
                  title: Text(
                    '${log.modeName} • ${log.durationSeconds}s',
                    style: const TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    'Alt Máx: ${log.maxAltitudeMeters.toStringAsFixed(1)}m | Dist Máx: ${log.maxDistanceMeters.toStringAsFixed(1)}m',
                    style: const TextStyle(
                        fontSize: 11, color: DjiTheme.textSecondary),
                  ),
                  trailing: Text(
                    DateFormat('dd/MM HH:mm').format(log.timestamp),
                    style: const TextStyle(
                        fontSize: 11, color: DjiTheme.textSecondary),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  final String label;
  final String value;
  const _StatItem(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(value,
            style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: DjiTheme.primaryBlue)),
        Text(label,
            style:
                const TextStyle(fontSize: 12, color: DjiTheme.textSecondary)),
      ],
    );
  }
}

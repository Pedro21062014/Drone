import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/managers/offline_map_cache_manager.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/theme/dji_theme.dart';
import '../widgets/simulated_camera_feed.dart';

/// Tela expandida de Waypoints (Seção 3.2 do PDF DJI Fly):
/// Toque no mapa para adicionar pontos numerados (1, 2, 3...), configurar altitude
/// e tempo de espera, visualizar janela PiP da câmera no canto inferior esquerdo e
/// iniciar/pausar a missão automática.
class WaypointsMapScreen extends StatelessWidget {
  const WaypointsMapScreen({super.key});

  @override
  Widget build(BuildContext context) {
    OfflineMapCacheManager.instance.ensureInitialized();
    final ctrl = context.watch<DroneController>();
    final t = ctrl.telemetry;
    final wps = ctrl.waypoints;
    final selectedIdx = ctrl.selectedWaypointIndex;
    final selectedWp = (selectedIdx != null && selectedIdx < wps.length)
        ? wps[selectedIdx]
        : null;

    final dronePos = LatLng(t.latitude, t.longitude);
    final homePos = LatLng(t.homeLatitude, t.homeLongitude);

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            options: MapOptions(
              initialCenter: dronePos,
              initialZoom: 16.5,
              minZoom: 3,
              maxZoom: 19,
              backgroundColor: const Color(0xFF141922),
              onTap: (_, latLng) => ctrl.addWaypoint(latLng),
            ),
            children: [
              TileLayer(
                urlTemplate: OfflineMapCacheManager.satelliteUrlTemplate,
                userAgentPackageName: 'com.skyfly.l900',
                tileProvider: CachedSatelliteTileProvider(
                  layerKey: OfflineMapCacheManager.satelliteLayerKey,
                ),
              ),
              if (wps.length >= 2)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: wps.map((w) => w.position).toList(),
                      color: DjiTheme.djiGreen,
                      strokeWidth: 3.5,
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  Marker(
                    point: homePos,
                    width: 26,
                    height: 26,
                    child: Container(
                      decoration: const BoxDecoration(
                        color: DjiTheme.djiYellow,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: const Text('H',
                          style: TextStyle(
                              color: Colors.black, fontWeight: FontWeight.bold)),
                    ),
                  ),
                  Marker(
                    point: dronePos,
                    width: 28,
                    height: 28,
                    child: Transform.rotate(
                      angle: t.yawDeg * math.pi / 180.0,
                      child: const Icon(Icons.navigation,
                          color: DjiTheme.primaryBlue, size: 24),
                    ),
                  ),
                  ...wps.asMap().entries.map((entry) {
                    final i = entry.key;
                    final wp = entry.value;
                    final isSel = i == selectedIdx;
                    return Marker(
                      point: wp.position,
                      width: 66,
                      height: 44,
                      child: GestureDetector(
                        onTap: () => ctrl.selectWaypoint(i),
                        child: Column(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                'H ${wp.altitudeMeters.round()}m',
                                style: const TextStyle(
                                    fontSize: 9, color: Colors.white),
                              ),
                            ),
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: isSel
                                    ? DjiTheme.primaryBlue
                                    : DjiTheme.djiGreen,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white, width: 1.5),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                '${wp.index}',
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ],
          ),

          // Topo: Voltar + Título + Ações
          Positioned(
            top: 12,
            left: 14,
            right: 14,
            child: Row(
              children: [
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: DjiTheme.hudGlassStrong),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.arrow_back, size: 18),
                  label: const Text('Voltar ao HUD'),
                ),
                const SizedBox(width: 10),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: DjiTheme.hudGlassStrong,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    'Toque no mapa para adicionar Waypoints (${wps.length})',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                const Spacer(),
                if (wps.isNotEmpty)
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                        backgroundColor: DjiTheme.djiRed),
                    onPressed: ctrl.clearWaypoints,
                    icon: const Icon(Icons.delete_outline,
                        color: Colors.white, size: 18),
                    label: const Text('Limpar',
                        style: TextStyle(color: Colors.white)),
                  ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        t.flightState == DroneFlightState.waypointsActive
                            ? DjiTheme.djiYellow
                            : DjiTheme.djiGreen,
                  ),
                  onPressed: wps.isEmpty
                      ? null
                      : () {
                          if (t.flightState ==
                              DroneFlightState.waypointsActive) {
                            ctrl.pauseWaypointsMission();
                          } else {
                            ctrl.startWaypointsMission();
                          }
                        },
                  icon: Icon(
                    t.flightState == DroneFlightState.waypointsActive
                        ? Icons.pause
                        : Icons.play_arrow,
                    color: Colors.black,
                  ),
                  label: Text(
                    t.flightState == DroneFlightState.waypointsActive
                        ? 'Pausar'
                        : 'Iniciar Rota',
                    style: const TextStyle(
                        color: Colors.black, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),

          // Janela PiP ao vivo da câmera (Canto Inferior Esquerdo)
          Positioned(
            left: 14,
            bottom: 14,
            child: GestureDetector(
              onTap: () => Navigator.pop(context),
              child: Container(
                width: 150,
                height: 92,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white54, width: 1.5),
                ),
                clipBehavior: Clip.antiAlias,
                child: DroneCameraFeed(
                  telemetry: t,
                  settings: ctrl.settings,
                  liveFrame: ctrl.latestVideoFrame,
                  isSimulated:
                      ctrl.connectionMode == DroneConnectionMode.simulator,
                  visualFollowActive: false,
                ),
              ),
            ),
          ),

          // Barra inferior de configuração do Waypoint selecionado
          if (selectedWp != null)
            Positioned(
              left: 178,
              right: 14,
              bottom: 14,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: DjiTheme.hudGlassStrong,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white24),
                ),
                child: Row(
                  children: [
                    Text(
                      'Waypoint ${selectedWp.index}',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    const SizedBox(width: 16),
                    Text('Alt: ${selectedWp.altitudeMeters.round()}m',
                        style: const TextStyle(fontSize: 12)),
                    Expanded(
                      child: Slider(
                        value: selectedWp.altitudeMeters,
                        min: 10,
                        max: 120,
                        onChanged: (v) => ctrl.updateWaypoint(
                          selectedIdx!,
                          selectedWp.copyWith(altitudeMeters: v),
                        ),
                      ),
                    ),
                    Text('Espera: ${selectedWp.hoverSeconds}s',
                        style: const TextStyle(fontSize: 12)),
                    IconButton(
                      icon: const Icon(Icons.add_circle_outline, size: 18),
                      onPressed: () => ctrl.updateWaypoint(
                        selectedIdx!,
                        selectedWp.copyWith(
                          hoverSeconds: (selectedWp.hoverSeconds + 2).clamp(0, 30),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

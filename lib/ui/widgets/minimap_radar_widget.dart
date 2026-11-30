import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import '../../core/managers/offline_map_cache_manager.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/theme/dji_theme.dart';

/// Widget alternável no canto inferior esquerdo do HUD:
/// - Modo Minimapa (ponto Home H amarelo, seta azul de proa, rastro verde)
/// - Modo Indicador de Atitude / Radar (horizonte artificial verde, rosa dos ventos, FOV)
class MinimapRadarWidget extends StatefulWidget {
  final DroneTelemetry telemetry;
  final VoidCallback onExpandMap;

  const MinimapRadarWidget({
    super.key,
    required this.telemetry,
    required this.onExpandMap,
  });

  @override
  State<MinimapRadarWidget> createState() => _MinimapRadarWidgetState();
}

class _MinimapRadarWidgetState extends State<MinimapRadarWidget> {
  bool _radarMode = false;
  bool _minimized = false;

  @override
  Widget build(BuildContext context) {
    if (_minimized) {
      return GestureDetector(
        onTap: () => setState(() => _minimized = false),
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: DjiTheme.hudGlass,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: DjiTheme.borderSubtle),
          ),
          child: const Icon(Icons.map_outlined, color: Colors.white, size: 20),
        ),
      );
    }

    return Container(
      width: 146,
      height: 112,
      decoration: BoxDecoration(
        color: DjiTheme.hudGlassStrong,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24, width: 1.2),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (_radarMode)
            _AttitudeRadarView(telemetry: widget.telemetry)
          else
            _MiniMapView(telemetry: widget.telemetry),
          // Botão recolher (canto inferior esquerdo)
          Positioned(
            left: 4,
            bottom: 4,
            child: _MiniBtn(
              icon: Icons.close_fullscreen,
              onTap: () => setState(() => _minimized = true),
            ),
          ),
          // Botão alternar Mapa / Radar de Atitude (canto inferior direito)
          Positioned(
            right: 4,
            bottom: 4,
            child: _MiniBtn(
              icon: _radarMode ? Icons.map : Icons.explore,
              onTap: () => setState(() => _radarMode = !_radarMode),
            ),
          ),
          // Botão expandir Waypoints / Mapa (canto superior direito)
          Positioned(
            right: 4,
            top: 4,
            child: _MiniBtn(
              icon: Icons.open_in_full,
              onTap: widget.onExpandMap,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _MiniBtn({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(icon, color: Colors.white, size: 13),
      ),
    );
  }
}

class _MiniMapView extends StatefulWidget {
  final DroneTelemetry telemetry;

  const _MiniMapView({required this.telemetry});

  @override
  State<_MiniMapView> createState() => _MiniMapViewState();
}

class _MiniMapViewState extends State<_MiniMapView> {
  final MapController _mapController = MapController();
  bool _satellite = true;

  @override
  void initState() {
    super.initState();
    OfflineMapCacheManager.instance.ensureInitialized();
  }

  @override
  void didUpdateWidget(covariant _MiniMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.telemetry.latitude != widget.telemetry.latitude ||
        oldWidget.telemetry.longitude != widget.telemetry.longitude) {
      try {
        _mapController.move(
          LatLng(widget.telemetry.latitude, widget.telemetry.longitude),
          _mapController.camera.zoom,
        );
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final dronePos =
        LatLng(widget.telemetry.latitude, widget.telemetry.longitude);
    final homePos =
        LatLng(widget.telemetry.homeLatitude, widget.telemetry.homeLongitude);
    final trailPoints = widget.telemetry.flightTrail
        .map((p) => LatLng(p[0], p[1]))
        .toList();

    return Stack(
      fit: StackFit.expand,
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: dronePos,
            initialZoom: 16.0,
            minZoom: 3,
            maxZoom: 19,
            backgroundColor: const Color(0xFF1A202B),
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.none,
            ),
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
            if (trailPoints.length >= 2)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: trailPoints,
                    color: DjiTheme.djiGreen,
                    strokeWidth: 2.5,
                  ),
                ],
              ),
            MarkerLayer(
              markers: [
                Marker(
                  point: homePos,
                  width: 22,
                  height: 22,
                  child: Container(
                    decoration: const BoxDecoration(
                      color: DjiTheme.djiYellow,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: const Text(
                      'H',
                      style: TextStyle(
                        color: Colors.black,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
                Marker(
                  point: dronePos,
                  width: 24,
                  height: 24,
                  child: Transform.rotate(
                    angle: widget.telemetry.yawDeg * math.pi / 180.0,
                    child: const Icon(
                      Icons.navigation,
                      color: DjiTheme.primaryBlue,
                      size: 20,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        // Botão rápido Satélite / Mapa no canto superior esquerdo do minimapa
        Positioned(
          left: 4,
          top: 4,
          child: _MiniBtn(
            icon: _satellite ? Icons.satellite : Icons.map_outlined,
            onTap: () => setState(() => _satellite = !_satellite),
          ),
        ),
      ],
    );
  }
}

class _AttitudeRadarView extends StatelessWidget {
  final DroneTelemetry telemetry;

  const _AttitudeRadarView({required this.telemetry});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _RadarPainter(
        yawDeg: telemetry.yawDeg,
        pitchDeg: telemetry.pitchDeg,
        rollDeg: telemetry.rollDeg,
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final double yawDeg;
  final double pitchDeg;
  final double rollDeg;

  _RadarPainter({
    required this.yawDeg,
    required this.pitchDeg,
    required this.rollDeg,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) * 0.40;

    // Anel externo
    final ringPaint = Paint()
      ..color = Colors.white24
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawCircle(center, radius, ringPaint);
    canvas.drawCircle(center, radius * 0.55, ringPaint);

    // Horizonte artificial verde inclinado conforme Roll/Pitch
    canvas.save();
    canvas.translate(center.dx, center.dy + (pitchDeg * 0.6));
    canvas.rotate(rollDeg * math.pi / 180.0);
    final horizonPaint = Paint()
      ..color = DjiTheme.djiGreen.withValues(alpha: 0.75)
      ..strokeWidth = 2.0;
    canvas.drawLine(
      Offset(-radius * 0.85, 0),
      Offset(radius * 0.85, 0),
      horizonPaint,
    );
    canvas.restore();

    // Setor verde do campo de visão (FOV) da câmera
    final fovPaint = Paint()
      ..color = DjiTheme.djiGreen.withValues(alpha: 0.25)
      ..style = PaintingStyle.fill;
    final yawRad = (yawDeg - 90) * math.pi / 180.0;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      yawRad - 0.38,
      0.76,
      true,
      fovPaint,
    );

    // Ponto Home (H amarelo no centro)
    final hPaint = Paint()..color = DjiTheme.djiYellow;
    canvas.drawCircle(center, 7, hPaint);

    final tp = TextPainter(
      text: const TextSpan(
        text: 'H',
        style: TextStyle(
          color: Colors.black,
          fontWeight: FontWeight.bold,
          fontSize: 9,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));

    // Rosa dos ventos N/S/E/W
    void drawDir(String label, Offset offset) {
      final t = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Colors.white60,
            fontSize: 8,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      t.paint(canvas, offset - Offset(t.width / 2, t.height / 2));
    }

    drawDir('N', center + Offset(0, -radius - 6));
    drawDir('S', center + Offset(0, radius + 6));
    drawDir('W', center + Offset(-radius - 8, 0));
    drawDir('E', center + Offset(radius + 8, 0));
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) =>
      oldDelegate.yawDeg != yawDeg ||
      oldDelegate.pitchDeg != pitchDeg ||
      oldDelegate.rollDeg != rollDeg;
}

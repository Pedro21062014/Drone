import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/theme/dji_theme.dart';

/// Mapa Pré-Voo (Fly Spots & Zonas GEO) com localização GPS real do usuário,
/// alternância Satélite / Mapa Padrão e botão Centralizar no GPS (Pág. 3 do PDF).
class PreflightMapScreen extends StatefulWidget {
  const PreflightMapScreen({super.key});

  @override
  State<PreflightMapScreen> createState() => _PreflightMapScreenState();
}

class _PreflightMapScreenState extends State<PreflightMapScreen> {
  final MapController _mapController = MapController();
  bool _showGeoZones = true;
  bool _satellite = true;
  bool _locating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _centerOnUserGps());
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

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final center = ctrl.userLocation ??
        LatLng(ctrl.telemetry.latitude, ctrl.telemetry.longitude);

    return Scaffold(
      appBar: AppBar(
        backgroundColor: DjiTheme.surfaceDark,
        title:
            const Text('Fly Spots & Zonas GEO', style: TextStyle(fontSize: 16)),
        actions: [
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
            options: MapOptions(initialCenter: center, initialZoom: 14.5),
            children: [
              TileLayer(
                urlTemplate: _satellite
                    ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
                    : 'https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.skyfly.l900',
              ),
              if (_showGeoZones)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: center,
                      radius: 450,
                      useRadiusInMeter: true,
                      color: DjiTheme.djiGreen.withValues(alpha: 0.18),
                      borderColor: DjiTheme.djiGreen,
                      borderStrokeWidth: 2,
                    ),
                  ],
                ),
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
                          '${center.latitude.toStringAsFixed(5)}, ${center.longitude.toStringAsFixed(5)} • Zona Recomendada',
                          style: const TextStyle(
                              color: DjiTheme.textSecondary, fontSize: 11),
                        ),
                      ],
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
                'Entorno de aeródromos.'),
            _LegendRow(Colors.grey, 'Altitude (Cinza)',
                'Limita altitude (ex: 60m ou 120m).'),
            _LegendRow(Colors.amber, 'Alerta (Amarela)',
                'Helipontos, estádios, reservas.'),
            _LegendRow(DjiTheme.djiGreen, 'Recomendada (Verde)',
                'Parques abertos e Fly Spots.'),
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

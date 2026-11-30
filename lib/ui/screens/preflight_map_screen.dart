import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../../core/theme/dji_theme.dart';

/// Mapa Pré-Voo (Fly Spots & Zonas GEO) seguindo a Seção 1.2 do PDF de referência.
class PreflightMapScreen extends StatefulWidget {
  const PreflightMapScreen({super.key});

  @override
  State<PreflightMapScreen> createState() => _PreflightMapScreenState();
}

class _PreflightMapScreenState extends State<PreflightMapScreen> {
  final MapController _mapController = MapController();
  final LatLng _center = const LatLng(-23.550520, -46.633308);
  bool _showGeoZones = true;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Fly Spots & Zonas GEO', style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: 'Alternar Zonas GEO',
            icon: Icon(
              _showGeoZones ? Icons.layers : Icons.layers_outlined,
              color: _showGeoZones ? DjiTheme.primaryBlue : Colors.white54,
            ),
            onPressed: () => setState(() => _showGeoZones = !_showGeoZones),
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
            options: MapOptions(initialCenter: _center, initialZoom: 13.0),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.skyfly.l900',
              ),
              if (_showGeoZones)
                CircleLayer(
                  circles: [
                    // Zona Restrita (Vermelha)
                    CircleMarker(
                      point: const LatLng(-23.562, -46.654),
                      radius: 900,
                      useRadiusInMeter: true,
                      color: Colors.red.withValues(alpha: 0.28),
                      borderColor: Colors.red,
                      borderStrokeWidth: 2,
                    ),
                    // Zona de Altitude 60m (Cinza)
                    CircleMarker(
                      point: const LatLng(-23.545, -46.615),
                      radius: 1200,
                      useRadiusInMeter: true,
                      color: Colors.grey.withValues(alpha: 0.28),
                      borderColor: Colors.grey,
                      borderStrokeWidth: 2,
                    ),
                    // Zona Recomendada / Fly Spot (Verde)
                    CircleMarker(
                      point: _center,
                      radius: 600,
                      useRadiusInMeter: true,
                      color: DjiTheme.djiGreen.withValues(alpha: 0.22),
                      borderColor: DjiTheme.djiGreen,
                      borderStrokeWidth: 2,
                    ),
                  ],
                ),
            ],
          ),
          // Cartão inferior de status da zona local
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: DjiTheme.hudGlassStrong,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white12),
              ),
              child: const Row(
                children: [
                  Icon(Icons.check_circle, color: DjiTheme.djiGreen),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('Zona Recomendada (Fly Spot)',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        Text(
                          'Respeite legislação local (DECEA/ANAC) e mantenha linha de visada.',
                          style: TextStyle(
                              color: DjiTheme.textSecondary, fontSize: 12),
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
            _LegendRow(Colors.red, 'Restrita (Vermelha)', 'Aeroportos/presídios — voo proibido.'),
            _LegendRow(Colors.blue, 'Autorização (Azul)', 'Entorno de aeródromos.'),
            _LegendRow(Colors.grey, 'Altitude (Cinza)', 'Limita altitude (ex: 60m ou 120m).'),
            _LegendRow(Colors.amber, 'Alerta (Amarela)', 'Helipontos, estádios, reservas.'),
            _LegendRow(DjiTheme.djiGreen, 'Recomendada (Verde)', 'Parques abertos e Fly Spots.'),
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
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                Text(desc, style: const TextStyle(color: DjiTheme.textSecondary, fontSize: 11)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

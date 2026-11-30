import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/theme/dji_theme.dart';

/// Perfil do Piloto, Logs de Voo e "Find My Drone" (Seção 6 do PDF DJI Fly).
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final logs = ctrl.flightLogs;
    final totalSec = logs.fold<int>(0, (acc, e) => acc + e.durationSeconds);
    final totalMin = (totalSec / 60).round();
    final lastPos = ctrl.lastKnownDroneLatLng ??
        LatLng(ctrl.telemetry.latitude, ctrl.telemetry.longitude);

    return Scaffold(
      appBar: AppBar(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Perfil & Encontrar meu Drone',
            style: TextStyle(fontSize: 16)),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Cartão de Estatísticas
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
                _StatItem('Voos', '${logs.length}'),
                _StatItem('Tempo', '$totalMin min'),
                _StatItem(
                  'Última Dist.',
                  logs.isNotEmpty
                      ? '${logs.first.maxDistanceMeters.round()} m'
                      : '0 m',
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Find My Drone (Mapa da última coordenada GPS salva)
          const Text(
            'Find My Drone (Última Coordenada GPS Salva)',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          const SizedBox(height: 8),
          Container(
            height: 200,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white24),
            ),
            clipBehavior: Clip.antiAlias,
            child: FlutterMap(
              options: MapOptions(initialCenter: lastPos, initialZoom: 16.5),
              children: [
                TileLayer(
                  urlTemplate:
                      'https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.skyfly.l900',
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
          const SizedBox(height: 8),
          Text(
            'Coordenadas: ${lastPos.latitude.toStringAsFixed(6)}, ${lastPos.longitude.toStringAsFixed(6)}',
            style: const TextStyle(color: DjiTheme.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 18),

          // Histórico de Voos
          const Text(
            'Registros de Voo (Flight Logs)',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          const SizedBox(height: 8),
          if (logs.isEmpty)
            const Text('Nenhum voo registrado ainda.',
                style: TextStyle(color: DjiTheme.textSecondary))
          else
            ...logs.map(
              (log) => Card(
                color: DjiTheme.surfaceDark,
                child: ListTile(
                  leading: const Icon(Icons.flight, color: DjiTheme.primaryBlue),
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

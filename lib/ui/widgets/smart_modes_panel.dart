import 'package:flutter/material.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/protocol/drone_protocol_adapter.dart';
import '../../core/theme/dji_theme.dart';

class SmartModesPanel extends StatefulWidget {
  final DroneController controller;
  final VoidCallback onOpenWaypoints;
  final VoidCallback onClose;

  const SmartModesPanel({
    super.key,
    required this.controller,
    required this.onOpenWaypoints,
    required this.onClose,
  });

  @override
  State<SmartModesPanel> createState() => _SmartModesPanelState();
}

class _SmartModesPanelState extends State<SmartModesPanel> {
  double _orbitRadius = 15.0;
  final double _orbitSpeed = 3.5;
  final double _orbitAlt = 25.0;
  bool _orbitClockwise = true;
  double _followDist = 8.0;

  @override
  Widget build(BuildContext context) {
    final t = widget.controller.telemetry;
    return Container(
      width: 310,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: DjiTheme.hudGlassStrong,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white24),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Modos Inteligentes L900',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: widget.onClose,
                ),
              ],
            ),
            const Divider(color: Colors.white12),
            // Headless
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Modo Headless (Sem Cabeça)',
                  style: TextStyle(fontSize: 13)),
              value: t.headlessMode,
              onChanged: (v) => widget.controller.setHeadless(v),
            ),
            // Follow Me
            const Text('1. Follow Me (Seguir Piloto)',
                style: TextStyle(
                    color: DjiTheme.primaryBlue,
                    fontWeight: FontWeight.bold,
                    fontSize: 12)),
            Slider(
              value: _followDist,
              min: 4,
              max: 25,
              label: '${_followDist.round()} m',
              onChanged: (v) => setState(() => _followDist = v),
            ),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: () {
                      if (t.flightState == DroneFlightState.followMeActive) {
                        widget.controller.stopFollowMe();
                      } else {
                        widget.controller.startGpsFollowMe(
                          minDistanceMeters: _followDist,
                        );
                      }
                      widget.onClose();
                    },
                    child: Text(
                      t.flightState == DroneFlightState.followMeActive
                          ? 'Parar GPS Follow'
                          : 'GPS Follow',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      widget.controller.toggleVisualFollow(
                          !widget.controller.visualFollowActive);
                      widget.onClose();
                    },
                    child: Text(
                      widget.controller.visualFollowActive
                          ? 'Parar Visual'
                          : 'Visual [•]',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            // Órbita 360°
            const Text('2. Órbita 360° (POI / Circle)',
                style: TextStyle(
                    color: DjiTheme.primaryBlue,
                    fontWeight: FontWeight.bold,
                    fontSize: 12)),
            Text(
                'Raio: ${_orbitRadius.round()}m | Vel: ${_orbitSpeed.toStringAsFixed(1)}m/s | Alt: ${_orbitAlt.round()}m',
                style: const TextStyle(
                    fontSize: 11, color: DjiTheme.textSecondary)),
            Slider(
              value: _orbitRadius,
              min: 5,
              max: 40,
              onChanged: (v) => setState(() => _orbitRadius = v),
            ),
            Row(
              children: [
                ChoiceChip(
                  label: const Text('Horário', style: TextStyle(fontSize: 11)),
                  selected: _orbitClockwise,
                  onSelected: (_) => setState(() => _orbitClockwise = true),
                ),
                const SizedBox(width: 6),
                ChoiceChip(
                  label: const Text('Anti-Horário',
                      style: TextStyle(fontSize: 11)),
                  selected: !_orbitClockwise,
                  onSelected: (_) => setState(() => _orbitClockwise = false),
                ),
                const Spacer(),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: DjiTheme.djiGreen),
                  onPressed: () {
                    widget.controller.startOrbit(
                      OrbitConfig(
                        centerLat: t.latitude,
                        centerLng: t.longitude,
                        radiusMeters: _orbitRadius,
                        speedMs: _orbitSpeed,
                        altitudeMeters: _orbitAlt,
                        clockwise: _orbitClockwise,
                      ),
                    );
                    widget.onClose();
                  },
                  child: const Text('Iniciar',
                      style: TextStyle(color: Colors.black, fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Waypoints
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  widget.onClose();
                  widget.onOpenWaypoints();
                },
                icon: const Icon(Icons.route),
                label: const Text('3. Abrir Mapa de Waypoints'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

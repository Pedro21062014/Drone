import 'package:flutter/material.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/managers/visual_body_tracker.dart';
import '../../core/models/drone_telemetry.dart';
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
  double _gpsFollowDist = 8.0;

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final t = ctrl.telemetry;
    final isOrbit = ctrl.visualTrackMode == VisualTrackMode.orbit;
    final isRunning = ctrl.visualTrackingRunning;
    final locked = ctrl.lockedBody;

    return Container(
      width: 325,
      constraints: const BoxConstraints(maxHeight: 330),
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
                  'Modos Inteligentes & Rastreio',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: widget.onClose,
                ),
              ],
            ),
            const Divider(color: Colors.white12),

            // 1. Detecção de Pessoas & Carros (Verde -> Vermelho)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Detecção Pessoas & Carros',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              subtitle: Text(
                locked != null
                    ? '${locked.category == TrackTargetCategory.car ? 'Carro' : (locked.hasFace ? 'Rosto travado' : 'Pessoa')} #${locked.id} em VERMELHO (${locked.estimatedDistanceMeters.toStringAsFixed(1)}m • altura fixa)'
                    : 'Reconhece rosto/carro • Segure o contorno verde p/ travar',
                style: TextStyle(
                  fontSize: 10.5,
                  color: locked != null
                      ? DjiTheme.djiRed
                      : DjiTheme.djiGreen,
                ),
              ),
              value: ctrl.bodyDetectionEnabled,
              onChanged: ctrl.setBodyDetectionEnabled,
            ),

            const SizedBox(height: 6),
            const Text('Modo de Rastreamento do Alvo',
                style: TextStyle(
                    color: DjiTheme.primaryBlue,
                    fontWeight: FontWeight.bold,
                    fontSize: 12)),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: const Center(
                      child: Text('Follow (Linha Reta)',
                          style: TextStyle(fontSize: 11)),
                    ),
                    selected: !isOrbit,
                    onSelected: (_) =>
                        ctrl.setVisualTrackMode(VisualTrackMode.followStraight),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChoiceChip(
                    label: const Center(
                      child: Text('Órbita 360°', style: TextStyle(fontSize: 11)),
                    ),
                    selected: isOrbit,
                    onSelected: (_) =>
                        ctrl.setVisualTrackMode(VisualTrackMode.orbit),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),

            // Distância Follow Me (com freio ativo contra colisão)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Distância Follow Me (ré se ela vier)',
                    style: TextStyle(fontSize: 11, color: Colors.white70)),
                Text('${ctrl.visualFollowDistanceMeters.round()} m',
                    style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: DjiTheme.djiGreen)),
              ],
            ),
            Slider(
              value: ctrl.visualFollowDistanceMeters,
              min: 2,
              max: 15,
              divisions: 13,
              onChanged: ctrl.setVisualFollowDistance,
            ),
            // Status ao vivo do Follow Me: centralizando / seguindo / dando ré
            if (isRunning)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Icon(
                      ctrl.visualGuidance.isBackingUp
                          ? Icons.keyboard_return
                          : (ctrl.visualGuidance.isBraking
                              ? Icons.front_hand
                              : Icons.center_focus_strong),
                      size: 14,
                      color: ctrl.visualGuidance.isBackingUp
                          ? DjiTheme.djiYellow
                          : DjiTheme.djiGreen,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        ctrl.visualGuidance.statusLabel,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 10.5, color: Colors.white70),
                      ),
                    ),
                  ],
                ),
              ),

            // Distância e direção da Órbita
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Distância do Alvo na Órbita',
                    style: TextStyle(fontSize: 11, color: Colors.white70)),
                Text('${ctrl.visualOrbitDistanceMeters.round()} m',
                    style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: DjiTheme.djiYellow)),
              ],
            ),
            Slider(
              value: ctrl.visualOrbitDistanceMeters,
              min: 3,
              max: 15,
              divisions: 12,
              onChanged: ctrl.setVisualOrbitDistance,
            ),
            if (isOrbit) ...[
              Row(
                children: [
                  ChoiceChip(
                    label:
                        const Text('Horário', style: TextStyle(fontSize: 11)),
                    selected: ctrl.visualOrbitClockwise,
                    onSelected: (_) => ctrl.setVisualOrbitClockwise(true),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: const Text('Anti-Horário',
                        style: TextStyle(fontSize: 11)),
                    selected: !ctrl.visualOrbitClockwise,
                    onSelected: (_) => ctrl.setVisualOrbitClockwise(false),
                  ),
                ],
              ),
              const SizedBox(height: 6),
            ],

            // Botão Iniciar / Parar
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor:
                          isRunning ? DjiTheme.djiRed : DjiTheme.djiGreen,
                      foregroundColor: isRunning ? Colors.white : Colors.black,
                    ),
                    onPressed: () async {
                      if (isRunning) {
                        await ctrl.stopVisualTracking();
                      } else {
                        final started = await ctrl.startVisualTracking();
                        if (!started && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              backgroundColor: DjiTheme.djiRed,
                              content: Text(
                                'Segure um corpo verde na câmera para selecioná-lo em vermelho antes de iniciar.',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          );
                          return;
                        }
                      }
                      widget.onClose();
                    },
                    icon: Icon(
                      isRunning ? Icons.stop : Icons.play_arrow,
                      size: 18,
                    ),
                    label: Text(
                      isRunning ? 'Parar' : 'Iniciar',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 12.5),
                    ),
                  ),
                ),
                if (locked != null && !isRunning) ...[
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: ctrl.unlockBody,
                    child: const Text('Limpar', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ],
            ),

            const Divider(color: Colors.white12, height: 18),

            // Headless
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Modo Headless (Sem Cabeça)',
                  style: TextStyle(fontSize: 12)),
              value: t.headlessMode,
              onChanged: ctrl.setHeadless,
            ),

            // GPS Follow (celular)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Follow por GPS do Celular',
                    style: TextStyle(fontSize: 11, color: Colors.white70)),
                Text('${_gpsFollowDist.round()} m',
                    style: const TextStyle(fontSize: 11)),
              ],
            ),
            Slider(
              value: _gpsFollowDist,
              min: 4,
              max: 25,
              onChanged: (v) => setState(() => _gpsFollowDist = v),
            ),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      if (t.flightState == DroneFlightState.followMeActive) {
                        ctrl.stopFollowMe();
                      } else {
                        ctrl.startGpsFollowMe(
                            minDistanceMeters: _gpsFollowDist);
                      }
                      widget.onClose();
                    },
                    child: Text(
                      t.flightState == DroneFlightState.followMeActive
                          ? 'Parar GPS Follow'
                          : 'Iniciar GPS Follow',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      widget.onClose();
                      widget.onOpenWaypoints();
                    },
                    icon: const Icon(Icons.route, size: 15),
                    label: const Text('Waypoints',
                        style: TextStyle(fontSize: 11.5)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

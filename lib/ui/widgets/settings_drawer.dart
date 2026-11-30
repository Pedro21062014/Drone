import 'package:flutter/material.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/protocol/l900_protocol_config.dart';
import '../../core/theme/dji_theme.dart';
import 'calibration_dialog.dart';

/// Painel lateral de configurações em 5 abas fixas no topo (estilo DJI Fly):
/// Safety | Control | Camera | Transmission | About
class SettingsDrawer extends StatefulWidget {
  final DroneController controller;
  final VoidCallback onClose;

  const SettingsDrawer({
    super.key,
    required this.controller,
    required this.onClose,
  });

  @override
  State<SettingsDrawer> createState() => _SettingsDrawerState();
}

class _SettingsDrawerState extends State<SettingsDrawer> {
  int _tabIndex = 0;
  final _tabs = const ['Safety', 'Control', 'Camera', 'Transmission', 'About'];

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.settings;
    return Align(
      alignment: Alignment.centerRight,
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: MediaQuery.of(context).size.width * 0.56,
          height: double.infinity,
          decoration: const BoxDecoration(
            color: DjiTheme.hudGlassStrong,
            border: Border(left: BorderSide(color: Colors.white24)),
          ),
          child: Column(
            children: [
              // Barra de 5 abas fixas no topo
              Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: Colors.white12)),
                ),
                child: Row(
                  children: [
                    ...List.generate(_tabs.length, (i) {
                      final active = _tabIndex == i;
                      return Expanded(
                        child: GestureDetector(
                          onTap: () => setState(() => _tabIndex = i),
                          child: Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(
                                  color: active
                                      ? DjiTheme.primaryBlue
                                      : Colors.transparent,
                                  width: 2.5,
                                ),
                              ),
                            ),
                            child: Text(
                              _tabs[i],
                              style: TextStyle(
                                color: active
                                    ? Colors.white
                                    : DjiTheme.textSecondary,
                                fontWeight: active
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(14),
                  child: _buildTabContent(s),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabContent(FlightSettings s) {
    switch (_tabIndex) {
      case 0:
        return _buildSafetyTab(s);
      case 1:
        return _buildControlTab(s);
      case 2:
        return _buildCameraTab(s);
      case 3:
        return _buildTransmissionTab(s);
      default:
        return _buildAboutTab();
    }
  }

  Widget _buildSafetyTab(FlightSettings s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Assistência & Obstáculos'),
        SegmentedButton<ObstacleAction>(
          segments: const [
            ButtonSegment(value: ObstacleAction.bypass, label: Text('Bypass')),
            ButtonSegment(value: ObstacleAction.brake, label: Text('Brake')),
            ButtonSegment(value: ObstacleAction.off, label: Text('Off')),
          ],
          selected: {s.obstacleAction},
          onSelectionChanged: (v) => widget.controller
              .updateSettings(s.copyWith(obstacleAction: v.first)),
        ),
        const SizedBox(height: 12),
        const _SectionTitle('Retorno Automático (Auto-RTH Preditivo)'),
        _SliderRow(
          label: 'Altitude padrão de RTH',
          valueLabel: '${s.autoRthAltitudeMeters.round()} m',
          value: s.autoRthAltitudeMeters,
          min: 15,
          max: 120,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(autoRthAltitudeMeters: v)),
        ),
        _SliderRow(
          label: 'Velocidade de Retorno RTH',
          valueLabel: '${s.rthReturnSpeedMs.toStringAsFixed(1)} m/s',
          value: s.rthReturnSpeedMs,
          min: 4,
          max: 10,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(rthReturnSpeedMs: v)),
        ),
        _SliderRow(
          label: 'Margem de Segurança Bateria RTH',
          valueLabel: '+${s.rthSafetyMarginPercent.round()}%',
          value: s.rthSafetyMarginPercent,
          min: 5,
          max: 30,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(rthSafetyMarginPercent: v)),
        ),
        _SliderRow(
          label: 'Altitude Máxima',
          valueLabel: '${s.maxAltitudeMeters.round()} m',
          value: s.maxAltitudeMeters,
          min: 30,
          max: 500,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(maxAltitudeMeters: v)),
        ),
        _SliderRow(
          label: 'Distância Máxima',
          valueLabel: '${s.maxDistanceMeters.round()} m',
          value: s.maxDistanceMeters,
          min: 50,
          max: 1500,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(maxDistanceMeters: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Trava de decolagem sem GPS (>= 7 satélites)',
              style: TextStyle(fontSize: 13)),
          value: s.gpsTakeoffLock,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(gpsTakeoffLock: v)),
        ),
        const Divider(color: Colors.white12),
        const _SectionTitle('Calibração de Sensores'),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () {
                  widget.controller.calibrateGyro();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text('Calibração de Giroscópio enviada ao L900!')),
                  );
                },
                icon: const Icon(Icons.balance, size: 16),
                label: const Text('Giroscópio', style: TextStyle(fontSize: 12)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => showDialog(
                  context: context,
                  builder: (_) =>
                      CompassCalibrationDialog(controller: widget.controller),
                ),
                icon: const Icon(Icons.explore, size: 16),
                label: const Text('Bússola', style: TextStyle(fontSize: 12)),
              ),
            ),
          ],
        ),
        if (widget.controller.connectionMode == DroneConnectionMode.simulator) ...[
          const SizedBox(height: 12),
          const _SectionTitle('Teste Rápido (Modo Simulador)'),
          Wrap(
            spacing: 8,
            children: [
              ActionChip(
                label: const Text('Simular Bateria 28%'),
                onPressed: () => widget.controller.debugDrainBatteryTo(28),
              ),
              ActionChip(
                label: const Text('Simular Bateria 19% (Auto-RTH)'),
                onPressed: () => widget.controller.debugDrainBatteryTo(19),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildControlTab(FlightSettings s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Unidades de Medida'),
        SegmentedButton<UnitSystem>(
          segments: const [
            ButtonSegment(value: UnitSystem.metric, label: Text('Métrico (m / m/s)')),
            ButtonSegment(value: UnitSystem.imperial, label: Text('Imperial (ft / mph)')),
          ],
          selected: {s.unitSystem},
          onSelectionChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(unitSystem: v.first)),
        ),
        const SizedBox(height: 12),
        const _SectionTitle('Perfil de Velocidade / Sensibilidade'),
        SegmentedButton<SpeedProfile>(
          segments: const [
            ButtonSegment(value: SpeedProfile.cine, label: Text('Cine (30%)')),
            ButtonSegment(value: SpeedProfile.normal, label: Text('Normal (60%)')),
            ButtonSegment(value: SpeedProfile.sport, label: Text('Sport (100%)')),
          ],
          selected: {s.speedProfile},
          onSelectionChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(speedProfile: v.first)),
        ),
        const SizedBox(height: 12),
        const _SectionTitle('Stick Mode (Joysticks Virtuais)'),
        SegmentedButton<StickMode>(
          segments: const [
            ButtonSegment(value: StickMode.mode1, label: Text('Mode 1')),
            ButtonSegment(value: StickMode.mode2, label: Text('Mode 2')),
            ButtonSegment(value: StickMode.mode3, label: Text('Mode 3')),
          ],
          selected: {s.stickMode},
          onSelectionChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(stickMode: v.first)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Exibir Joysticks Virtuais na tela',
              style: TextStyle(fontSize: 13)),
          subtitle: const Text('Desative se estiver usando o rádio físico',
              style: TextStyle(fontSize: 11, color: DjiTheme.textSecondary)),
          value: s.showVirtualJoysticks,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(showVirtualJoysticks: v)),
        ),
        const _SectionTitle('Trim (Ajuste Fino de Deriva)'),
        _SliderRow(
          label: 'Trim Pitch (Frente/Trás)',
          valueLabel: s.pitchTrim.toStringAsFixed(2),
          value: s.pitchTrim,
          min: -0.20,
          max: 0.20,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(pitchTrim: v)),
        ),
        _SliderRow(
          label: 'Trim Roll (Esq/Dir)',
          valueLabel: s.rollTrim.toStringAsFixed(2),
          value: s.rollTrim,
          min: -0.20,
          max: 0.20,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(rollTrim: v)),
        ),
      ],
    );
  }

  Widget _buildCameraTab(FlightSettings s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Assistentes Visuais'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Grade dos Terços & Diagonais',
              style: TextStyle(fontSize: 13)),
          value: s.showGridlines,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(showGridlines: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Histograma Flutuante', style: TextStyle(fontSize: 13)),
          value: s.showHistogram,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(showHistogram: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Máscara Vertical 9:16 (Reels/TikTok)',
              style: TextStyle(fontSize: 13)),
          value: s.showVerticalMask916,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(showVerticalMask916: v)),
        ),
        const _SectionTitle('Codec de Gravação'),
        SegmentedButton<VideoCodec>(
          segments: const [
            ButtonSegment(value: VideoCodec.h264, label: Text('H.264')),
            ButtonSegment(value: VideoCodec.h265, label: Text('H.265 (HEVC)')),
          ],
          selected: {s.videoCodec},
          onSelectionChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(videoCodec: v.first)),
        ),
        const SizedBox(height: 12),
        const _SectionTitle('Anti-Flicker (Brasil: 60 Hz)'),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'Auto', label: Text('Auto')),
            ButtonSegment(value: '50 Hz', label: Text('50 Hz')),
            ButtonSegment(value: '60 Hz', label: Text('60 Hz')),
          ],
          selected: {s.antiFlicker},
          onSelectionChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(antiFlicker: v.first)),
        ),
      ],
    );
  }

  Widget _buildTransmissionTab(FlightSettings s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Link Wi-Fi 5G (L900 / RX Drone)'),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, label: Text('HD (1080p)')),
            ButtonSegment(value: false, label: Text('Smooth (Baixa Latência)')),
          ],
          selected: {s.hdVideoDefinition},
          onSelectionChanged: (v) => widget.controller
              .updateSettings(s.copyWith(hdVideoDefinition: v.first)),
        ),
        const SizedBox(height: 12),
        const _SectionTitle('Banda de Frequência'),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, label: Text('5.8 GHz (5G Wi-Fi)')),
            ButtonSegment(value: false, label: Text('2.4 GHz')),
          ],
          selected: {s.frequency58Ghz},
          onSelectionChanged: (v) => widget.controller
              .updateSettings(s.copyWith(frequency58Ghz: v.first)),
        ),
        const SizedBox(height: 14),
        const _SectionTitle('Espectro de Canais (dBm / MHz)'),
        Container(
          height: 80,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.black38,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.white12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(18, (i) {
              final noisy = i == 4 || i == 11;
              final h = noisy ? 52.0 : (18.0 + (i % 4) * 6.0);
              return Expanded(
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  height: h,
                  decoration: BoxDecoration(
                    color: noisy ? DjiTheme.djiRed : DjiTheme.djiGreen,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              );
            }),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'IP Drone: ${L900ProtocolConfig.droneIp} | Controle UDP: ${L900ProtocolConfig.controlUdpPort} | Vídeo UDP: ${L900ProtocolConfig.videoUdpPort}',
          style: const TextStyle(color: DjiTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  Widget _buildAboutTab() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle('Aeronave & Protocolo'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Modelo', style: TextStyle(fontSize: 13)),
          trailing: Text('LYZRC L900 / L900 Pro 5G',
              style: TextStyle(color: DjiTheme.textSecondary)),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Camada de Rede', style: TextStyle(fontSize: 13)),
          trailing: Text('UDP/TCP Nativo (Sem DJI SDK)',
              style: TextStyle(color: DjiTheme.djiGreen)),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Versão do App', style: TextStyle(fontSize: 13)),
          trailing: Text('SkyFly L900 v1.0.0',
              style: TextStyle(color: DjiTheme.textSecondary)),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: const TextStyle(
          color: DjiTheme.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 12)),
            Text(valueLabel,
                style: const TextStyle(
                    color: DjiTheme.primaryBlue,
                    fontWeight: FontWeight.bold,
                    fontSize: 12)),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

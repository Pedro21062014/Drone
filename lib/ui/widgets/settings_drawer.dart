import 'package:flutter/material.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/protocol/l900_protocol_config.dart';
import '../../core/theme/dji_theme.dart';
import 'calibration_dialog.dart';

/// Menu lateral de Configurações idêntico às Páginas 8–11 do PDF DJI Fly:
/// Fundo preto translúcido, 5 abas no topo (Safety | Control | Camera | Transmission | About)
/// e controles segmentados retangulares (ativo = fundo branco + texto preto).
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
  late final TextEditingController _ipCtrl;
  late final TextEditingController _portCtrl;

  @override
  void initState() {
    super.initState();
    final liveIp = widget.controller.diagnostics.droneIp;
    final initialIp = (!L900ProtocolConfig.manualEndpointOverride &&
            liveIp.isNotEmpty)
        ? liveIp
        : L900ProtocolConfig.droneIp;
    _ipCtrl = TextEditingController(text: initialIp);
    _portCtrl = TextEditingController(
      text: L900ProtocolConfig.controlUdpPort.toString(),
    );
  }

  @override
  void dispose() {
    _ipCtrl.dispose();
    _portCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.settings;
    return Align(
      alignment: Alignment.centerRight,
      child: Material(
        color: const Color(0xF7111318),
        child: SizedBox(
          width: MediaQuery.of(context).size.width * 0.56,
          height: double.infinity,
          child: Column(
            children: [
              // 5 abas fixas no topo com sublinhado branco (exatamente como pág. 8)
              Container(
                height: 44,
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
                                  color:
                                      active ? Colors.white : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                            ),
                            child: Text(
                              _tabs[i],
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: active ? Colors.white : Colors.white54,
                                fontWeight: active
                                    ? FontWeight.w700
                                    : FontWeight.normal,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                    IconButton(
                      icon: const Icon(Icons.close,
                          color: Colors.white70, size: 19),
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
        const _DjiGroupHeader('Flight Assistance'),
        _DjiSegmentRow<ObstacleAction>(
          label: 'Obstacle Avoidance Action',
          selected: s.obstacleAction,
          options: const [
            (ObstacleAction.bypass, 'Bypass'),
            (ObstacleAction.brake, 'Brake'),
            (ObstacleAction.off, 'Off'),
          ],
          onSelected: (v) =>
              widget.controller.updateSettings(s.copyWith(obstacleAction: v)),
        ),
        const SizedBox(height: 14),
        const _DjiGroupHeader('Flight Protection & Auto-RTH'),
        _DjiSlider(
          label: 'Auto RTH Altitude',
          valueText: '${s.autoRthAltitudeMeters.round()} m',
          value: s.autoRthAltitudeMeters,
          min: 15,
          max: 120,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(autoRthAltitudeMeters: v)),
        ),
        _DjiSlider(
          label: 'RTH Return Speed',
          valueText: '${s.rthReturnSpeedMs.toStringAsFixed(1)} m/s',
          value: s.rthReturnSpeedMs,
          min: 4,
          max: 10,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(rthReturnSpeedMs: v)),
        ),
        _DjiSlider(
          label: 'Auto-RTH Battery Safety Margin',
          valueText: '+${s.rthSafetyMarginPercent.round()}%',
          value: s.rthSafetyMarginPercent,
          min: 5,
          max: 30,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(rthSafetyMarginPercent: v)),
        ),
        _DjiSlider(
          label: 'Max Altitude',
          valueText: '${s.maxAltitudeMeters.round()} m',
          value: s.maxAltitudeMeters,
          min: 30,
          max: 500,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(maxAltitudeMeters: v)),
        ),
        _DjiSlider(
          label: 'Max Distance',
          valueText: '${s.maxDistanceMeters.round()} m',
          value: s.maxDistanceMeters,
          min: 50,
          max: 1500,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(maxDistanceMeters: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('GPS Takeoff Lock (>= 7 sats)',
              style: TextStyle(fontSize: 12.5)),
          value: s.gpsTakeoffLock,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(gpsTakeoffLock: v)),
        ),
        const Divider(color: Colors.white12),
        const _DjiGroupHeader('Sensors & Emergency'),
        Row(
          children: [
            Expanded(
              child: _DjiFlatBtn(
                label: 'Calibrate Gyro',
                onTap: () {
                  widget.controller.calibrateGyro();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Calibração de Giroscópio enviada!')),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _DjiFlatBtn(
                label: 'Calibrate Compass',
                onTap: () => showDialog(
                  context: context,
                  builder: (_) =>
                      CompassCalibrationDialog(controller: widget.controller),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _DjiFlatBtn(
                label: 'Emergency Stop',
                danger: true,
                onTap: () async {
                  final ok = await showEmergencyStopConfirmation(context);
                  if (ok) widget.controller.emergencyStop();
                },
              ),
            ),
          ],
        ),
        if (widget.controller.connectionMode ==
            DroneConnectionMode.simulator) ...[
          const SizedBox(height: 12),
          const _DjiGroupHeader('Simulator Battery Test'),
          Row(
            children: [
              Expanded(
                child: _DjiFlatBtn(
                  label: 'Test 28% (Yellow)',
                  onTap: () => widget.controller.debugDrainBatteryTo(28),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _DjiFlatBtn(
                  label: 'Test 19% (Auto-RTH)',
                  danger: true,
                  onTap: () => widget.controller.debugDrainBatteryTo(19),
                ),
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
        const _DjiGroupHeader('Aircraft'),
        _DjiSegmentRow<UnitSystem>(
          label: 'Units',
          selected: s.unitSystem,
          options: const [
            (UnitSystem.metric, 'Metric (m)'),
            (UnitSystem.imperial, 'Imperial (ft)'),
          ],
          onSelected: (v) =>
              widget.controller.updateSettings(s.copyWith(unitSystem: v)),
        ),
        const SizedBox(height: 12),
        _DjiSegmentRow<SpeedProfile>(
          label: 'Gain & Speed Mode',
          selected: s.speedProfile,
          options: const [
            (SpeedProfile.cine, 'Cine'),
            (SpeedProfile.normal, 'Normal'),
            (SpeedProfile.sport, 'Sport'),
          ],
          onSelected: (v) =>
              widget.controller.updateSettings(s.copyWith(speedProfile: v)),
        ),
        const SizedBox(height: 12),
        _DjiSegmentRow<StickMode>(
          label: 'Stick Mode',
          selected: s.stickMode,
          options: const [
            (StickMode.mode1, 'Mode 1'),
            (StickMode.mode2, 'Mode 2'),
            (StickMode.mode3, 'Mode 3'),
          ],
          onSelected: (v) =>
              widget.controller.updateSettings(s.copyWith(stickMode: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Virtual Joysticks on Screen',
              style: TextStyle(fontSize: 12.5)),
          value: s.showVirtualJoysticks,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(showVirtualJoysticks: v)),
        ),
        _DjiSlider(
          label: 'Pitch Trim',
          valueText: s.pitchTrim.toStringAsFixed(2),
          value: s.pitchTrim,
          min: -0.20,
          max: 0.20,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(pitchTrim: v)),
        ),
        _DjiSlider(
          label: 'Roll Trim',
          valueText: s.rollTrim.toStringAsFixed(2),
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
        const _DjiGroupHeader('Video & Photo'),
        _DjiSegmentRow<VideoCodec>(
          label: 'Coding Format',
          selected: s.videoCodec,
          options: const [
            (VideoCodec.h264, 'H.264'),
            (VideoCodec.h265, 'H.265'),
          ],
          onSelected: (v) =>
              widget.controller.updateSettings(s.copyWith(videoCodec: v)),
        ),
        const SizedBox(height: 12),
        _DjiSegmentRow<String>(
          label: 'Anti-Flicker',
          selected: s.antiFlicker,
          options: const [
            ('Auto', 'Auto'),
            ('50 Hz', '50 Hz'),
            ('60 Hz', '60 Hz'),
          ],
          onSelected: (v) =>
              widget.controller.updateSettings(s.copyWith(antiFlicker: v)),
        ),
        const SizedBox(height: 10),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Linhas da Grade (3x3 e Diagonais)',
              style: TextStyle(fontSize: 12.5)),
          value: s.showGridlines,
          onChanged: (v) =>
              widget.controller.updateSettings(s.copyWith(showGridlines: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Guia Vertical 9:16',
              style: TextStyle(fontSize: 12.5)),
          value: s.showVerticalMask916,
          onChanged: (v) => widget.controller
              .updateSettings(s.copyWith(showVerticalMask916: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Contornos de Detecção (Pessoas/Carros)',
              style: TextStyle(fontSize: 12.5)),
          value: widget.controller.bodyDetectionEnabled,
          onChanged: widget.controller.setBodyDetectionEnabled,
        ),
      ],
    );
  }

  Widget _buildTransmissionTab(FlightSettings s) {
    final diag = widget.controller.diagnostics;
    final t = widget.controller.telemetry;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _DjiGroupHeader('L900 Wi-Fi 5G Link Diagnostics'),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF1A1D24),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: diag.packetsReceived > 0
                  ? DjiTheme.djiGreen
                  : Colors.white12,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                diag.statusText,
                style: TextStyle(
                  color: diag.packetsReceived > 0
                      ? DjiTheme.djiGreen
                      : DjiTheme.djiYellow,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Wi-Fi: ${diag.ssid.isEmpty ? "Desconhecido" : diag.ssid}  |  Android Wi-Fi Bind: ${diag.boundToWifi ? "ATIVO" : "Inativo"}',
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
              Text(
                'IP Local: ${diag.localIp}  |  Gateway Drone: ${diag.droneIp}',
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
              Text(
                'TX: ${diag.packetsSent} pkts  |  RX: ${diag.packetsReceived} (${diag.rawTelemetryPackets} tel)  |  Vídeo: ${diag.videoPacketsReceived} (${diag.decodedFrames} frames)',
                style: const TextStyle(color: Colors.white60, fontSize: 11),
              ),
              Text(
                'Protocolo Tel: ${diag.telemetryProtocol}  |  Stream: ${diag.activeVideoTransport}',
                style: const TextStyle(color: Colors.white54, fontSize: 10.5),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  _sensorChip('IMU', !t.imuFailed),
                  _sensorChip('Bússola', !t.magFailed && !t.magCalibrationNeeded,
                      warn: t.magCalibrationNeeded && !t.magFailed),
                  _sensorChip('Barômetro', !t.baroFailed),
                  _sensorChip('GPS', !t.gpsFailed, warn: t.gpsModeEnabled && !t.gpsLocationOk),
                  if (t.rcBatteryPercent >= 0)
                    _sensorChip('RC ${t.rcBatteryPercent.round()}%', true),
                ],
              ),
              if (diag.savedDefaultLabel.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Padrão salvo: ${diag.savedDefaultLabel}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: DjiTheme.djiGreen,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => widget.controller.clearLearnedDefault(),
                      child: const Text(
                        'Resetar',
                        style: TextStyle(
                          color: DjiTheme.djiYellow,
                          fontSize: 10.5,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (diag.recentRxHex.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text(
                  'Pacotes RX recentes (Hex):',
                  style: TextStyle(color: Colors.white54, fontSize: 10.5),
                ),
                const SizedBox(height: 4),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 96),
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: Colors.black38,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      diag.recentRxHex.join('\n'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontFamily: 'monospace',
                        fontSize: 9.5,
                        height: 1.3,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        const _DjiGroupHeader('Protocolo & IP Manual do L900'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: L900ProtocolProfile.values.map((prof) {
            final sel = L900ProtocolConfig.activeProfile == prof;
            return ChoiceChip(
              label: Text(prof.name, style: const TextStyle(fontSize: 11)),
              selected: sel,
              onSelected: (_) {
                setState(() {
                  L900ProtocolConfig.activeProfile = prof;
                  switch (prof) {
                    case L900ProtocolProfile.rxDroneFhGps:
                    case L900ProtocolProfile.autoDetect:
                      _portCtrl.text = '3456';
                      break;
                    case L900ProtocolProfile.fullhanVison:
                      _portCtrl.text = '3456';
                      break;
                    case L900ProtocolProfile.flowUfo:
                      _ipCtrl.text = '192.168.169.1';
                      _portCtrl.text = '8800';
                      break;
                    case L900ProtocolProfile.lewei5G:
                      _ipCtrl.text = '192.168.0.1';
                      _portCtrl.text = '40000';
                      break;
                    case L900ProtocolProfile.cooingDv:
                      _ipCtrl.text = '192.168.1.1';
                      _portCtrl.text = '7099';
                      break;
                  }
                });
              },
            );
          }).toList(),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              flex: 2,
              child: TextField(
                controller: _ipCtrl,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(
                  labelText: 'IP do Drone',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _portCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(
                  labelText: 'Porta UDP',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0084FF),
                ),
                onPressed: () async {
                  final typedIp = _ipCtrl.text.trim();
                  final typedPort = int.tryParse(_portCtrl.text.trim()) ?? 3456;
                  L900ProtocolConfig.manualEndpointOverride = typedIp.isNotEmpty;
                  if (typedIp.isNotEmpty) {
                    L900ProtocolConfig.droneIp = typedIp;
                  }
                  L900ProtocolConfig.controlUdpPort = typedPort;
                  await widget.controller.setConnectionMode(
                    DroneConnectionMode.wifiL900,
                    forceReconnect: true,
                  );
                  await widget.controller.connect();
                },
                child: const Text('Conectar IP/Porta',
                    style: TextStyle(color: Colors.white, fontSize: 12)),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () async {
                L900ProtocolConfig.manualEndpointOverride = false;
                L900ProtocolConfig.controlUdpPort = 3456;
                await widget.controller.setConnectionMode(
                  DroneConnectionMode.wifiL900,
                  forceReconnect: true,
                );
                await widget.controller.connect();
                if (mounted) {
                  final detected = widget.controller.diagnostics.droneIp;
                  _ipCtrl.text = detected.isNotEmpty
                      ? detected
                      : L900ProtocolConfig.droneIp;
                  _portCtrl.text = '3456';
                }
              },
              child: const Text('Auto Wi-Fi',
                  style: TextStyle(color: Colors.white70, fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _DjiSegmentRow<bool>(
          label: 'Definition',
          selected: s.hdVideoDefinition,
          options: const [(true, 'HD'), (false, 'Smooth')],
          onSelected: (v) => widget.controller
              .updateSettings(s.copyWith(hdVideoDefinition: v)),
        ),
      ],
    );
  }

  Widget _sensorChip(String label, bool ok, {bool warn = false}) {
    final color = !ok
        ? DjiTheme.djiRed
        : (warn ? DjiTheme.djiYellow : DjiTheme.djiGreen);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(32),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withAlpha(140)),
      ),
      child: Text(
        '$label: ${!ok ? "FALHA" : (warn ? "ATENÇÃO" : "OK")}',
        style: TextStyle(color: color, fontSize: 9.5, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _buildAboutTab() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DjiGroupHeader('Aircraft & App Info'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Model', style: TextStyle(fontSize: 12.5)),
          trailing: Text('LYZRC L900 / L900 Pro',
              style: TextStyle(color: Colors.white60, fontSize: 12)),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('App Version', style: TextStyle(fontSize: 12.5)),
          trailing: Text('SkyFly L900 v1.0.17',
              style: TextStyle(color: Colors.white60, fontSize: 12)),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Network Engine', style: TextStyle(fontSize: 12.5)),
          trailing: Text('Android Wi-Fi Bind + Multi-Probe UDP/TCP',
              style: TextStyle(color: DjiTheme.djiGreen, fontSize: 11.5)),
        ),
      ],
    );
  }
}

class _DjiGroupHeader extends StatelessWidget {
  final String text;
  const _DjiGroupHeader(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white54,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _DjiSegmentRow<T> extends StatelessWidget {
  final String label;
  final T selected;
  final List<(T, String)> options;
  final ValueChanged<T> onSelected;

  const _DjiSegmentRow({
    required this.label,
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          flex: 4,
          child: Text(label,
              style: const TextStyle(color: Colors.white, fontSize: 12.5)),
        ),
        Expanded(
          flex: 6,
          child: Container(
            height: 30,
            decoration: BoxDecoration(
              color: const Color(0xFF282B33),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              children: options.map((opt) {
                final active = opt.$1 == selected;
                return Expanded(
                  child: GestureDetector(
                    onTap: () => onSelected(opt.$1),
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: active ? Colors.white : Colors.transparent,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        opt.$2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? Colors.black : Colors.white70,
                          fontSize: 11,
                          fontWeight:
                              active ? FontWeight.w700 : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ],
    );
  }
}

class _DjiSlider extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _DjiSlider({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 12)),
            Text(valueText,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: Colors.white,
            inactiveTrackColor: Colors.white24,
            thumbColor: Colors.white,
            trackHeight: 2,
          ),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

class _DjiFlatBtn extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool danger;

  const _DjiFlatBtn({
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: danger ? DjiTheme.djiRed : const Color(0xFF282B33),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          label,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
              color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

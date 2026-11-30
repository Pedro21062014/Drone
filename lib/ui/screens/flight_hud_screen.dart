import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/managers/smart_battery_rth_manager.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/theme/dji_theme.dart';
import '../widgets/calibration_dialog.dart';
import '../widgets/minimap_radar_widget.dart';
import '../widgets/settings_drawer.dart';
import '../widgets/simulated_camera_feed.dart';
import '../widgets/smart_battery_pill.dart';
import '../widgets/smart_modes_panel.dart';
import '../widgets/virtual_joystick.dart';
import 'album_screen.dart';
import 'waypoints_map_screen.dart';

/// Tela Principal de Voo & Câmera (HUD estilo DJI Fly) em modo paisagem.
class FlightHudScreen extends StatefulWidget {
  const FlightHudScreen({super.key});

  @override
  State<FlightHudScreen> createState() => _FlightHudScreenState();
}

class _FlightHudScreenState extends State<FlightHudScreen> {
  bool _showSettings = false;
  bool _showSmartModes = false;
  bool _showProPanel = false;
  bool _useDownwardCam = false;
  CameraCaptureMode _captureMode = CameraCaptureMode.video;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  String _flightStatusText(DroneTelemetry t) {
    switch (t.flightState) {
      case DroneFlightState.disconnected:
        return 'Desconectado';
      case DroneFlightState.readyToFly:
        return t.satellites >= 7 ? 'GPS OK • Pronto' : 'Sem GPS • Aguardando';
      case DroneFlightState.takingOff:
        return 'Decolando...';
      case DroneFlightState.inFlight:
        return 'Voando (GPS OK)';
      case DroneFlightState.rthActive:
        return 'RTH Ativo';
      case DroneFlightState.landing:
        return 'Pousando...';
      case DroneFlightState.orbitActive:
        return 'Órbita 360° Ativa';
      case DroneFlightState.followMeActive:
        return 'Follow Me Ativo';
      case DroneFlightState.waypointsActive:
        return 'Missão Waypoints';
      case DroneFlightState.emergencyStopped:
        return 'Parada de Emergência';
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final t = ctrl.telemetry;
    final s = ctrl.settings;
    final battSnap = ctrl.batterySnapshot;
    final isImperial = s.unitSystem == UnitSystem.imperial;

    final altVal = isImperial ? t.altitudeMeters * 3.28084 : t.altitudeMeters;
    final distVal =
        isImperial ? t.distanceToHomeMeters * 3.28084 : t.distanceToHomeMeters;
    final hSpeedVal =
        isImperial ? t.horizontalSpeedMs * 2.23694 : t.horizontalSpeedMs;
    final vSpeedVal =
        isImperial ? t.verticalSpeedMs * 2.23694 : t.verticalSpeedMs;
    final unitLen = isImperial ? 'ft' : 'm';
    final unitSpd = isImperial ? 'mph' : 'm/s';

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. FUNDO EM TELA CHEIA: Feed de Vídeo (Real UDP ou Simulador)
          DroneCameraFeed(
            telemetry: t,
            settings: s,
            liveFrame: ctrl.latestVideoFrame,
            isSimulated: ctrl.connectionMode == DroneConnectionMode.simulator,
            visualFollowActive: ctrl.visualFollowActive,
          ),

          // 2. JOYSTICKS VIRTUAIS (sobre o vídeo, abaixo dos botões)
          if (s.showVirtualJoysticks)
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 46),
                child: DualVirtualJoysticks(
                  stickMode: s.stickMode,
                  onChanged: ctrl.updateStickInput,
                ),
              ),
            ),

          // 3. BARRA SUPERIOR (Status, Bateria c/ barrinha amarela RTH, Satélites, Wi-Fi, ...)
          Positioned(
            top: 8,
            left: 14,
            right: 14,
            child: Row(
              children: [
                // Voltar + Modo & Status
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: DjiTheme.hudGlass,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: DjiTheme.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTap: () {
                          ctrl.disconnect();
                          Navigator.pop(context);
                        },
                        child: const Icon(Icons.arrow_back_ios_new,
                            size: 16, color: Colors.white),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        s.speedLabel,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                      const Text('  |  ',
                          style: TextStyle(color: Colors.white38)),
                      Text(
                        _flightStatusText(t),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: t.flightState == DroneFlightState.rthActive
                              ? DjiTheme.djiYellow
                              : Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),

                const Spacer(),

                // Barra de Bateria Inteligente (estilo DJI com marcação amarela RTH)
                SmartBatteryPill(snapshot: battSnap),

                const SizedBox(width: 8),

                // Sinal Wi-Fi 5G + Satélites GPS
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: DjiTheme.hudGlass,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: DjiTheme.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.wifi, size: 15, color: Colors.white),
                      const SizedBox(width: 3),
                      Text('${t.wifiSignalPercent}%',
                          style: const TextStyle(fontSize: 11)),
                      const SizedBox(width: 10),
                      Icon(
                        Icons.satellite_alt,
                        size: 15,
                        color: t.satellites >= 7
                            ? Colors.white
                            : DjiTheme.djiRed,
                      ),
                      const SizedBox(width: 3),
                      Text('${t.satellites}',
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),

                const SizedBox(width: 8),

                // Botão Configurações (...)
                GestureDetector(
                  onTap: () => setState(() => _showSettings = !_showSettings),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: DjiTheme.hudGlass,
                      shape: BoxShape.circle,
                      border: Border.all(color: DjiTheme.borderSubtle),
                    ),
                    child: const Icon(Icons.more_horiz,
                        size: 18, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),

          // 4. ALERTA AMARELO (No limite de alcance)
          if (battSnap.alertLevel == SmartBatteryAlertLevel.yellowWarning)
            Positioned(
              top: 56,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: DjiTheme.djiYellow.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.warning_amber_rounded,
                          color: Colors.black, size: 18),
                      const SizedBox(width: 6),
                      Text(
                        battSnap.statusMessage,
                        style: const TextStyle(
                          color: Colors.black,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 5. LATERAL ESQUERDA (Waypoints, Decolagem/Pouso/RTH, Modos Inteligentes, Emergência, Minimapa)
          Positioned(
            left: 14,
            top: 62,
            bottom: 46,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  children: [
                    _HudSideButton(
                      icon: Icons.route,
                      tooltip: 'Waypoints',
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const WaypointsMapScreen()),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _HudSideButton(
                      icon: t.isMotorsArmed
                          ? Icons.flight_land
                          : Icons.flight_takeoff,
                      color: t.isMotorsArmed
                          ? DjiTheme.djiYellow
                          : DjiTheme.djiGreen,
                      tooltip: t.isMotorsArmed ? 'Pousar' : 'Decolar',
                      onTap: () {
                        if (t.isMotorsArmed) {
                          ctrl.land();
                        } else {
                          final err = ctrl.checkTakeoffAllowed();
                          if (err != null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                  backgroundColor: DjiTheme.djiRed,
                                  content: Text(err)),
                            );
                          } else {
                            ctrl.takeoff();
                          }
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    _HudSideButton(
                      icon: Icons.home_outlined,
                      label: 'H',
                      color: t.flightState == DroneFlightState.rthActive
                          ? DjiTheme.djiYellow
                          : Colors.white,
                      tooltip: 'Return to Home (RTH)',
                      onTap: () {
                        if (t.flightState == DroneFlightState.rthActive) {
                          ctrl.cancelRth();
                        } else {
                          ctrl.triggerRth();
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    _HudSideButton(
                      icon: Icons.auto_awesome,
                      tooltip: 'Modos Inteligentes',
                      onTap: () =>
                          setState(() => _showSmartModes = !_showSmartModes),
                    ),
                    const SizedBox(height: 8),
                    _HudSideButton(
                      icon: Icons.power_settings_new,
                      color: DjiTheme.djiRed,
                      tooltip: 'Parada de Emergência',
                      onTap: () async {
                        final ok = await showEmergencyStopConfirmation(context);
                        if (ok) ctrl.emergencyStop();
                      },
                    ),
                  ],
                ),
                // Minimapa / Radar de Atitude
                MinimapRadarWidget(
                  telemetry: t,
                  onExpandMap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const WaypointsMapScreen()),
                  ),
                ),
              ],
            ),
          ),

          // 6. COLUNA DIREITA (Trocar Câmera, Modo Captura, Zoom, Disparador/REC, Álbum)
          Positioned(
            right: 14,
            top: 66,
            bottom: 48,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _HudSideButton(
                  icon: Icons.cameraswitch_outlined,
                  color: _useDownwardCam ? DjiTheme.primaryBlue : Colors.white,
                  tooltip: 'Alternar Câmera Frontal/Inferior',
                  onTap: () {
                    setState(() => _useDownwardCam = !_useDownwardCam);
                    ctrl.switchCamera(_useDownwardCam);
                  },
                ),
                const SizedBox(height: 8),
                GestureDetector(
                  onTap: () {
                    setState(() {
                      _captureMode = _captureMode == CameraCaptureMode.photo
                          ? CameraCaptureMode.video
                          : CameraCaptureMode.photo;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: DjiTheme.hudGlass,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: DjiTheme.borderSubtle),
                    ),
                    child: Icon(
                      _captureMode == CameraCaptureMode.photo
                          ? Icons.camera_alt
                          : Icons.videocam,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                // Zoom digital 1x / 2x / 3x
                GestureDetector(
                  onTap: () {
                    final nextZoom = s.digitalZoom >= 3.0
                        ? 1.0
                        : (s.digitalZoom + 1.0);
                    ctrl.updateSettings(s.copyWith(digitalZoom: nextZoom));
                  },
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: DjiTheme.hudGlass,
                      shape: BoxShape.circle,
                      border: Border.all(color: DjiTheme.borderSubtle),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '${s.digitalZoom.round()}x',
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // Disparador Foto / REC
                GestureDetector(
                  onTap: () {
                    if (_captureMode == CameraCaptureMode.photo) {
                      ctrl.capturePhoto();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          duration: Duration(seconds: 1),
                          content: Text('Foto capturada e salva no Álbum!'),
                        ),
                      );
                    } else {
                      ctrl.toggleRecording();
                    }
                  },
                  child: Container(
                    width: 50,
                    height: 50,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 3),
                      color: Colors.black38,
                    ),
                    padding: const EdgeInsets.all(5),
                    child: Container(
                      decoration: BoxDecoration(
                        color: _captureMode == CameraCaptureMode.photo
                            ? Colors.white
                            : DjiTheme.djiRed,
                        borderRadius: BorderRadius.circular(
                            t.isRecording ? 6 : 24),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _HudSideButton(
                  icon: Icons.play_arrow,
                  tooltip: 'Álbum',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AlbumScreen()),
                  ),
                ),
              ],
            ),
          ),

          // 7. BOTÃO CENTRAL "STOP" durante Órbita / Follow Me / Waypoints
          if (t.flightState == DroneFlightState.orbitActive ||
              t.flightState == DroneFlightState.followMeActive ||
              t.flightState == DroneFlightState.waypointsActive)
            Positioned(
              bottom: 58,
              left: 0,
              right: 0,
              child: Center(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: DjiTheme.djiRed,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 10),
                  ),
                  onPressed: () {
                    ctrl.stopOrbit();
                    ctrl.stopFollowMe();
                    ctrl.pauseWaypointsMission();
                  },
                  icon: const Icon(Icons.stop, color: Colors.white),
                  label: const Text('STOP',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
                ),
              ),
            ),

          // 8. RODAPÉ (Telemetria H, D, Velocidade, GPS + Inclinação Gimbal + PRO)
          Positioned(
            left: 14,
            right: 14,
            bottom: 8,
            child: Row(
              children: [
                // Telemetria H, D, Velocidade, GPS
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: DjiTheme.hudGlass,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: DjiTheme.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'H ${altVal.toStringAsFixed(1)}$unitLen   D ${distVal.toStringAsFixed(1)}$unitLen',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        'HS ${hSpeedVal.toStringAsFixed(1)}$unitSpd  VS ${vSpeedVal.toStringAsFixed(1)}$unitSpd',
                        style: const TextStyle(
                            color: DjiTheme.textSecondary, fontSize: 11),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        '${t.latitude.toStringAsFixed(5)}, ${t.longitude.toStringAsFixed(5)}',
                        style: const TextStyle(
                            color: DjiTheme.textSecondary, fontSize: 10),
                      ),
                    ],
                  ),
                ),

                const Spacer(),

                // Controle rápido de inclinação do Gimbal
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: DjiTheme.hudGlass,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.video_camera_back,
                          size: 14, color: Colors.white70),
                      SizedBox(
                        width: 80,
                        height: 24,
                        child: Slider(
                          value: t.gimbalTiltDeg,
                          min: -90,
                          max: 0,
                          onChanged: ctrl.setGimbalTilt,
                        ),
                      ),
                      Text('${t.gimbalTiltDeg.round()}°',
                          style: const TextStyle(fontSize: 10)),
                    ],
                  ),
                ),

                const SizedBox(width: 8),

                // Parâmetros de Vídeo + Botão AUTO/PRO
                GestureDetector(
                  onTap: () => setState(() => _showProPanel = !_showProPanel),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: DjiTheme.hudGlass,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _showProPanel
                            ? DjiTheme.primaryBlue
                            : DjiTheme.borderSubtle,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${s.hdVideoDefinition ? "1080P 60" : "720P 30"}  |  ISO ${s.iso}  |  EV ${s.evCompensation.toStringAsFixed(1)}',
                          style: const TextStyle(fontSize: 11),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: _showProPanel
                                ? DjiTheme.primaryBlue
                                : Colors.white24,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            _showProPanel ? 'PRO' : 'AUTO',
                            style: const TextStyle(
                                fontSize: 10, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 9. PAINEL FLUTUANTE DE EXPOSIÇÃO MANUAL (PRO)
          if (_showProPanel)
            Positioned(
              right: 68,
              bottom: 46,
              child: Container(
                width: 240,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: DjiTheme.hudGlassStrong,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white24),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Exposição Manual (PRO)',
                            style: TextStyle(
                                fontSize: 11, fontWeight: FontWeight.bold)),
                        Text('EV ${s.evCompensation.toStringAsFixed(1)}',
                            style: const TextStyle(
                                color: DjiTheme.djiYellow, fontSize: 11)),
                      ],
                    ),
                    Slider(
                      value: s.evCompensation,
                      min: -2.0,
                      max: 2.0,
                      divisions: 8,
                      onChanged: (v) =>
                          ctrl.updateSettings(s.copyWith(evCompensation: v)),
                    ),
                  ],
                ),
              ),
            ),

          // 10. PAINEL DE MODOS INTELIGENTES
          if (_showSmartModes)
            Positioned(
              left: 64,
              top: 62,
              child: SmartModesPanel(
                controller: ctrl,
                onOpenWaypoints: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const WaypointsMapScreen()),
                ),
                onClose: () => setState(() => _showSmartModes = false),
              ),
            ),

          // 11. PAINEL LATERAL DE CONFIGURAÇÕES (5 ABAS)
          if (_showSettings)
            SettingsDrawer(
              controller: ctrl,
              onClose: () => setState(() => _showSettings = false),
            ),

          // 12. MODAL DE CONTAGEM REGRESSIVA DE 5 SEGUNDOS PARA AUTO-RTH CRÍTICO
          if (ctrl.isAutoRthCountdownActive)
            Container(
              color: Colors.black54,
              child: Center(
                child: Container(
                  width: 340,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: DjiTheme.surfaceDark,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: DjiTheme.djiRed, width: 2),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.battery_alert,
                          color: DjiTheme.djiRed, size: 42),
                      const SizedBox(height: 8),
                      const Text(
                        'AUTO-RTH POR BATERIA CRÍTICA',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Retornando ao Ponto Home em ${ctrl.autoRthCountdownSec}s...',
                        style: const TextStyle(
                            color: DjiTheme.djiYellow,
                            fontSize: 16,
                            fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: ctrl.cancelAutoRthCountdown,
                              child: const Text('Cancelar (Assumir)'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                  backgroundColor: DjiTheme.djiRed),
                              onPressed: () {
                                ctrl.cancelAutoRthCountdown();
                                ctrl.triggerRth();
                              },
                              child: const Text('RTH Agora',
                                  style: TextStyle(color: Colors.white)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _HudSideButton extends StatelessWidget {
  final IconData icon;
  final String? label;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  const _HudSideButton({
    required this.icon,
    this.label,
    this.color = Colors.white,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: DjiTheme.hudGlass,
            shape: BoxShape.circle,
            border: Border.all(color: DjiTheme.borderSubtle),
          ),
          alignment: Alignment.center,
          child: label != null
              ? Text(label!,
                  style: TextStyle(
                      color: color, fontWeight: FontWeight.bold, fontSize: 14))
              : Icon(icon, color: color, size: 19),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/managers/smart_battery_rth_manager.dart';
import '../../core/managers/visual_body_tracker.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/theme/dji_theme.dart';
import '../widgets/alert_settings_sheet.dart';
import '../widgets/flight_alert_banner.dart';
import '../widgets/follow_activity_panel.dart';
import '../widgets/minimap_radar_widget.dart';
import '../widgets/settings_drawer.dart';
import '../widgets/simulated_camera_feed.dart';
import '../widgets/smart_battery_pill.dart';
import '../widgets/smart_modes_panel.dart';
import '../widgets/virtual_joystick.dart';
import 'album_screen.dart';
import 'waypoints_map_screen.dart';

/// Tela Principal de Voo & Câmera (HUD) fiel às Páginas 4, 5 e 6 do PDF DJI Fly:
/// - Sem caixas pesadas: elementos limpos com sombra sobre vídeo em tela cheia
/// - Barra superior com gradiente + linha fina de bateria com trecho amarelo RTH + ponto [H]
/// - Coluna direita com seletor de captura em colunas (Photo/Video/QuickShot), Zoom 1x/3x, AF e REC
/// - Rodapé limpo com H / D / velocidade, arco de inclinação do gimbal, parâmetros de vídeo e botão PRO
class FlightHudScreen extends StatefulWidget {
  const FlightHudScreen({super.key});

  @override
  State<FlightHudScreen> createState() => _FlightHudScreenState();
}

class _FlightHudScreenState extends State<FlightHudScreen> {
  bool _showSettings = false;
  bool _showSmartModes = false;
  bool _showProPanel = false;
  bool _showCaptureMenu = false;
  bool _showFollowLog = false;
  bool _useDownwardCam = false;
  CameraCaptureMode _captureMode = CameraCaptureMode.video;
  String _videoResLabel = '1080P';
  int _videoFps = 60;

  StreamSubscription<DroneEventMessage>? _eventSub;
  DroneEventMessage? _activeEvent;
  Timer? _eventBannerTimer;

  static const _hudShadow = [
    Shadow(blurRadius: 5, color: Colors.black87, offset: Offset(0, 1)),
  ];

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _sweepResidualTrims();
      _eventSub = context.read<DroneController>().eventStream.listen((evt) {
        if (!mounted) return;
        // Avisos de segurança (GEO/vento/bateria) têm banner próprio com som.
        if (evt.code.startsWith('alert_')) return;
        _eventBannerTimer?.cancel();
        setState(() => _activeEvent = evt);
        _eventBannerTimer = Timer(const Duration(milliseconds: 3600), () {
          if (mounted) setState(() => _activeEvent = null);
        });
      });
    });
  }

  /// Um trim esquecido (pitch/roll) fazia o drone sair andando sozinho no ar.
  /// Ao abrir o HUD conferimos: se está fora de zero, zeramos e avisamos o
  /// piloto com um recado curto.
  void _sweepResidualTrims() {
    final ctrl = context.read<DroneController>();
    final s = ctrl.settings;
    if (s.pitchTrim.abs() < 0.005 && s.rollTrim.abs() < 0.005) return;
    ctrl.updateSettings(s.copyWith(pitchTrim: 0.0, rollTrim: 0.0));
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          backgroundColor: Color(0xEB10131A),
          duration: Duration(seconds: 4),
          content: Text(
            'Trim de inclinação zerado para o drone não sair andando sozinho. '
            'Ajuste fino agora só vale com o dedo no stick.',
            style: TextStyle(color: Colors.white, fontSize: 12),
          ),
        ),
      );
  }

  @override
  void dispose() {
    // Solta os sticks ao sair do HUD (volta para o menu, minimiza, etc.).
    try {
      context.read<DroneController>().releaseManualControl(force: true);
    } catch (_) {}
    _eventSub?.cancel();
    _eventBannerTimer?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  String _statusLabel(DroneTelemetry t) {
    switch (t.flightState) {
      case DroneFlightState.disconnected:
        return 'Disconnected';
      case DroneFlightState.readyToFly:
        if (!t.gpsModeEnabled) return 'Indoor (Sem GPS) • Pronto';
        if (t.gpsLocationOk || t.satellites >= 7) {
          return 'GPS OK • Pronto p/ Voar';
        }
        return 'Buscando GPS (${t.satellites}) • Pronto';
      case DroneFlightState.takingOff:
        return 'Decolando';
      case DroneFlightState.inFlight:
        return t.flightModeLabel.isNotEmpty
            ? 'Em voo (${t.flightModeLabel})'
            : (t.gpsModeEnabled ? 'Em voo (GPS)' : 'Em voo (Indoor)');
      case DroneFlightState.rthActive:
        return 'Retornando ao Home';
      case DroneFlightState.landing:
        return 'Pousando';
      case DroneFlightState.orbitActive:
        return 'Órbita POI';
      case DroneFlightState.followMeActive:
        return 'Follow Me';
      case DroneFlightState.waypointsActive:
        return 'Waypoints';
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
    final hSpd = isImperial ? t.horizontalSpeedMs * 2.23694 : t.horizontalSpeedMs;
    final vSpd = isImperial ? t.verticalSpeedMs * 2.23694 : t.verticalSpeedMs;
    final uLen = isImperial ? 'ft' : 'm';
    final uSpd = isImperial ? 'mph' : 'm/s';

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. FEED DE VÍDEO EM TELA CHEIA (atrás do notch/câmera)
          DroneCameraFeed(
            telemetry: t,
            settings: s,
            liveFrame: ctrl.latestVideoFrame,
            isSimulated: ctrl.connectionMode == DroneConnectionMode.simulator,
            visualFollowActive: ctrl.visualFollowActive,
            bodyDetectionEnabled: ctrl.bodyDetectionEnabled,
            detectedBodies: ctrl.detectedBodies,
            lockedBodyId: ctrl.lockedBodyId,
            visualTrackingRunning: ctrl.visualTrackingRunning,
            isBraking: ctrl.visualGuidance.isBraking,
            onLongPressLockBody: (norm) {
              final hit = ctrl.lockBodyAtNormalizedPoint(norm);
              if (hit != null && mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      duration: const Duration(milliseconds: 1400),
                      backgroundColor: const Color(0xEB221014),
                      content: Text(
                        'Alvo #${hit.id} travado em vermelho! Escolha Follow ou Órbita e toque em Iniciar.',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ),
                  );
              }
            },
            cameraStatusText: ctrl.diagnostics.cameraStatusText,
            videoPacketsReceived: ctrl.diagnostics.videoPacketsReceived,
            onRetryCamera: () => ctrl.reconnect(),
          ),

          // Gradientes sutis de topo e rodapé
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 76,
            child: IgnorePointer(
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xB8000000), Colors.transparent],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 74,
            child: IgnorePointer(
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xC4000000), Colors.transparent],
                  ),
                ),
              ),
            ),
          ),

          // OVERLAYS DO HUD: protege apenas o lado que tem câmera frontal/notch sem afastar a borda direita!
          Builder(
            builder: (context) {
              final viewPad = MediaQuery.viewPaddingOf(context);
              final leftPad = viewPad.left > 0 ? viewPad.left + 2.0 : 8.0;
              final rightPad = viewPad.right > 0 ? viewPad.right : 8.0;
              return Padding(
                padding: EdgeInsets.only(left: leftPad, right: rightPad),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                // 2. JOYSTICKS VIRTUAIS (quando ativados)
                if (s.showVirtualJoysticks)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 42),
                      child: DualVirtualJoysticks(
                        stickMode: s.stickMode,
                        onChanged: ctrl.updateStickInput,
                      ),
                    ),
                  ),

          // 3. BARRA SUPERIOR CLEAN + LINHA DE BATERIA AMARELA RTH (DJI FLY)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 6, 2, 2),
                  child: Row(
                    children: [
                      // Voltar (<)
                      GestureDetector(
                        onTap: () {
                          // Solta os sticks antes de sair: o drone não pode
                          // sair andando só porque o último comando ficou no rádio.
                          ctrl.releaseManualControl(force: true);
                          ctrl.disconnect();
                          Navigator.pop(context);
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.chevron_left,
                              color: Colors.white, size: 24),
                        ),
                      ),
                      const SizedBox(width: 6),
                      // Modo de Voo (N Mode | In flight)
                      GestureDetector(
                        onTap: () {
                          final next = switch (s.speedProfile) {
                            SpeedProfile.cine => SpeedProfile.normal,
                            SpeedProfile.normal => SpeedProfile.sport,
                            SpeedProfile.sport => SpeedProfile.cine,
                          };
                          ctrl.updateSettings(s.copyWith(speedProfile: next));
                        },
                        child: Text(
                          s.speedLabel,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            shadows: _hudShadow,
                          ),
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10),
                        child: Text('|',
                            style: TextStyle(color: Colors.white38, fontSize: 13)),
                      ),
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                _statusLabel(t),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: t.flightState ==
                                          DroneFlightState.rthActive
                                      ? DjiTheme.djiYellow
                                      : Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  shadows: _hudShadow,
                                ),
                              ),
                            ),
                            if (t.imuFailed ||
                                t.magFailed ||
                                t.baroFailed ||
                                t.gpsFailed ||
                                t.magCalibrationNeeded) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: (t.imuFailed ||
                                          t.magFailed ||
                                          t.gpsFailed)
                                      ? DjiTheme.djiRed.withAlpha(200)
                                      : DjiTheme.djiYellow.withAlpha(210),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  t.imuFailed
                                      ? 'IMU!'
                                      : (t.magFailed
                                          ? 'MAG!'
                                          : (t.gpsFailed
                                              ? 'GPS!'
                                              : (t.baroFailed
                                                  ? 'BARO!'
                                                  : 'CAL MAG'))),
                                  style: TextStyle(
                                    color: (t.imuFailed ||
                                            t.magFailed ||
                                            t.gpsFailed)
                                        ? Colors.white
                                        : Colors.black,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                            if (ctrl.isRecordingFlightRecord) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: Colors.black45,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                      color: DjiTheme.djiGreen.withAlpha(160)),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.fiber_manual_record,
                                        color: DjiTheme.djiGreen, size: 8),
                                    SizedBox(width: 3),
                                    Text(
                                      'LOG',
                                      style: TextStyle(
                                        color: DjiTheme.djiGreen,
                                        fontSize: 9,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),

                      const SizedBox(width: 8),

                      // Bateria (83) 36'52"
                      SmartBatteryPill(snapshot: battSnap),

                      const SizedBox(width: 14),

                      // Barras de sinal RC / Wi-Fi 5G
                      _SignalBars(percent: t.wifiSignalPercent),
                      const SizedBox(width: 4),
                      const Text(
                        'RC',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          shadows: _hudShadow,
                        ),
                      ),

                      const SizedBox(width: 12),

                      // Modo GPS vs Indoor + Satélites GPS (toque para alternar)
                      GestureDetector(
                        onTap: () => ctrl.setGpsMode(!t.gpsModeEnabled),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: !t.gpsModeEnabled
                                ? DjiTheme.djiYellow.withValues(alpha: 0.22)
                                : ((t.gpsLocationOk || t.satellites >= 7)
                                    ? DjiTheme.djiGreen.withValues(alpha: 0.20)
                                    : Colors.black38),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: !t.gpsModeEnabled
                                  ? DjiTheme.djiYellow
                                  : ((t.gpsLocationOk || t.satellites >= 7)
                                      ? DjiTheme.djiGreen
                                      : Colors.white38),
                              width: 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                t.gpsModeEnabled
                                    ? Icons.satellite_alt
                                    : Icons.gps_off,
                                size: 13,
                                color: !t.gpsModeEnabled
                                    ? DjiTheme.djiYellow
                                    : ((t.gpsLocationOk || t.satellites >= 7)
                                        ? DjiTheme.djiGreen
                                        : Colors.white70),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                t.gpsModeEnabled
                                    ? 'GPS ${t.satellites}'
                                    : 'INDOOR (${t.satellites})',
                                style: TextStyle(
                                  color: !t.gpsModeEnabled
                                      ? DjiTheme.djiYellow
                                      : Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  shadows: _hudShadow,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(width: 10),

                      // Alternar Linhas da Grade na câmera (1 toque)
                      GestureDetector(
                        onTap: () => ctrl.updateSettings(
                          s.copyWith(showGridlines: !s.showGridlines),
                        ),
                        child: Tooltip(
                          message: s.showGridlines
                              ? 'Ocultar linhas da grade'
                              : 'Mostrar linhas da grade',
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              s.showGridlines
                                  ? Icons.grid_on
                                  : Icons.grid_off,
                              color: s.showGridlines
                                  ? DjiTheme.djiYellow
                                  : Colors.white54,
                              size: 19,
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(width: 8),

                      // Botão Configurações (...)
                      GestureDetector(
                        onTap: () =>
                            setState(() => _showSettings = !_showSettings),
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.more_horiz,
                              color: Colors.white, size: 22),
                        ),
                      ),
                    ],
                  ),
                ),

                // BARRINHA AMARELA DE BATERIA RTH ESTILO DJI FLY
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: DjiTopBatteryBar(snapshot: battSnap),
                ),
              ],
            ),
          ),

          // 4. NOTIFICAÇÕES DE EVENTOS DO CONTROLE / DRONE + ALERTA DE BATERIA
          if (_activeEvent != null)
            Positioned(
              top: (ctrl.lockedBody != null || ctrl.visualTrackingRunning)
                  ? 98
                  : 52,
              left: 60,
              right: 60,
              child: Center(
                child: GestureDetector(
                  onTap: () => setState(() => _activeEvent = null),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 7),
                    decoration: BoxDecoration(
                      color: switch (_activeEvent!.severity) {
                        DroneEventSeverity.success =>
                          const Color(0xEB102E1C),
                        DroneEventSeverity.warning =>
                          const Color(0xEB332606),
                        DroneEventSeverity.error =>
                          const Color(0xEB3B1014),
                        DroneEventSeverity.info =>
                          const Color(0xEB131A26),
                      },
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: switch (_activeEvent!.severity) {
                          DroneEventSeverity.success => DjiTheme.djiGreen,
                          DroneEventSeverity.warning => DjiTheme.djiYellow,
                          DroneEventSeverity.error => DjiTheme.djiRed,
                          DroneEventSeverity.info => DjiTheme.primaryBlue,
                        },
                        width: 1.4,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black54,
                          blurRadius: 10,
                          offset: Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          switch (_activeEvent!.severity) {
                            DroneEventSeverity.success =>
                              Icons.check_circle_outline,
                            DroneEventSeverity.warning =>
                              Icons.warning_amber_rounded,
                            DroneEventSeverity.error => Icons.error_outline,
                            DroneEventSeverity.info => Icons.info_outline,
                          },
                          size: 16,
                          color: switch (_activeEvent!.severity) {
                            DroneEventSeverity.success => DjiTheme.djiGreen,
                            DroneEventSeverity.warning => DjiTheme.djiYellow,
                            DroneEventSeverity.error => DjiTheme.djiRed,
                            DroneEventSeverity.info => DjiTheme.primaryBlue,
                          },
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _activeEvent!.title,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            maxLines: 2,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (battSnap.alertLevel == SmartBatteryAlertLevel.yellowWarning)
            Positioned(
              top: 52,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                  decoration: BoxDecoration(
                    color: DjiTheme.djiYellow.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    battSnap.statusMessage,
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),

          // 5. LATERAL ESQUERDA CLEAN (Waypoints, Takeoff/Land, RTH H, FocusTrack, Joysticks toggle, Minimapa)
          Positioned(
            left: 6,
            top: 64,
            bottom: 10,
            child: LayoutBuilder(
              builder: (context, leftConstraints) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Em telas baixas (HUD em celular pequeno) a coluna de ícones
                // encolhe em vez de estourar para fora da tela.
                Flexible(
                  child: SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    child: Column(
                      children: [
                    _DjiLeftIcon(
                      icon: Icons.route,
                      tooltip: 'Waypoints',
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const WaypointsMapScreen()),
                      ),
                    ),
                    const SizedBox(height: 5),
                    _DjiLeftIcon(
                      icon: t.isMotorsArmed
                          ? Icons.flight_land
                          : Icons.flight_takeoff,
                      color: t.isMotorsArmed ? DjiTheme.djiYellow : Colors.white,
                      tooltip: t.isMotorsArmed ? 'Pouso Automático' : 'Decolar',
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
                    const SizedBox(height: 5),
                    _DjiLeftIcon(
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
                    const SizedBox(height: 5),
                    _DjiLeftIcon(
                      icon: Icons.center_focus_strong,
                      color: _showSmartModes ? DjiTheme.djiGreen : Colors.white,
                      tooltip: 'FocusTrack / Modos Inteligentes',
                      onTap: () =>
                          setState(() => _showSmartModes = !_showSmartModes),
                    ),
                    const SizedBox(height: 5),
                    _DjiLeftIcon(
                      icon: Icons.gamepad_outlined,
                      color: s.showVirtualJoysticks
                          ? DjiTheme.primaryBlue
                          : Colors.white54,
                      tooltip: 'Mostrar/Ocultar Joysticks Virtuais',
                      onTap: () => ctrl.updateSettings(
                        s.copyWith(
                            showVirtualJoysticks: !s.showVirtualJoysticks),
                      ),
                    ),
                      ],
                    ),
                  ),
                ),

                // Minimapa / Radar + Telemetria ao lado (exatamente como Pág. 4)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    MinimapRadarWidget(
                      telemetry: t,
                      onExpandMap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const WaypointsMapScreen()),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${hSpd.toStringAsFixed(1)}$uSpd    ${vSpd.toStringAsFixed(1)}$uSpd',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 11,
                            shadows: _hudShadow,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'H ${altVal.toStringAsFixed(1)}$uLen   D ${distVal.toStringAsFixed(1)}$uLen',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            shadows: _hudShadow,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
              ),
            ),
          ),

          // 6. COLUNA DIREITA DE CAPTURA (Idêntica à Página 4 e 6 do PDF DJI Fly)
          Positioned(
            right: 2,
            top: 60,
            bottom: 48,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // Botão Modo de Captura (abre menu em colunas)
                GestureDetector(
                  onTap: () =>
                      setState(() => _showCaptureMenu = !_showCaptureMenu),
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: _showCaptureMenu
                          ? Colors.white24
                          : Colors.black38,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      _captureMode == CameraCaptureMode.photo
                          ? Icons.photo_camera_outlined
                          : Icons.videocam_outlined,
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                ),
                const SizedBox(height: 10),

                // Zoom vertical (3 / 1x amarelo) + AF
                GestureDetector(
                  onTap: () {
                    final next = s.digitalZoom >= 3.0 ? 1.0 : s.digitalZoom + 1;
                    ctrl.updateSettings(s.copyWith(digitalZoom: next));
                  },
                  child: Column(
                    children: [
                      const Text(
                        '3',
                        style: TextStyle(
                          color: Colors.white54,
                          fontSize: 11,
                          shadows: _hudShadow,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${s.digitalZoom.round()}x',
                        style: const TextStyle(
                          color: DjiTheme.djiYellow,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          shadows: _hudShadow,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                GestureDetector(
                  onTap: () {
                    setState(() => _useDownwardCam = !_useDownwardCam);
                    ctrl.switchCamera(_useDownwardCam);
                  },
                  child: Text(
                    _useDownwardCam ? 'BOT' : 'AF',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      shadows: _hudShadow,
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Disparador Grande Circular DJI Fly
                GestureDetector(
                  onTap: () async {
                    if (_captureMode == CameraCaptureMode.photo) {
                      await ctrl.capturePhoto();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            duration: Duration(seconds: 1),
                            backgroundColor: Color(0xEB10131A),
                            content: Text(
                              'Foto salva no Álbum!',
                              style: TextStyle(color: Colors.white, fontSize: 12),
                            ),
                          ),
                        );
                      }
                    } else {
                      await ctrl.toggleRecording();
                    }
                  },
                  child: Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2.5),
                      color: Colors.black26,
                    ),
                    padding: const EdgeInsets.all(5),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      decoration: BoxDecoration(
                        color: _captureMode == CameraCaptureMode.photo
                            ? Colors.white
                            : DjiTheme.djiRed,
                        borderRadius: BorderRadius.circular(
                            ctrl.isRecordingActive ? 6 : 24),
                      ),
                    ),
                  ),
                ),
                if (ctrl.isRecordingActive) ...[
                  const SizedBox(height: 5),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: DjiTheme.djiRed.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'REC ${(ctrl.activeRecordingSeconds ~/ 60).toString().padLeft(2, '0')}:${(ctrl.activeRecordingSeconds % 60).toString().padLeft(2, '0')}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),

                // Botão Reprodução / Álbum (▶)
                GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AlbumScreen()),
                  ),
                  child: Container(
                    width: 30,
                    height: 26,
                    decoration: BoxDecoration(
                      color: Colors.black38,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: Colors.white70, width: 1.3),
                    ),
                    child: const Icon(Icons.play_arrow,
                        color: Colors.white, size: 17),
                  ),
                ),
              ],
            ),
          ),

          // 7. MENU EXPANDIDO DE VÍDEO/FOTO EM COLUNAS (Página 6 do PDF)
          if (_showCaptureMenu)
            Positioned(
              right: 66,
              top: 76,
              bottom: 64,
              child: Container(
                width: 245,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xD912151C),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  children: [
                    // Coluna FPS
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [24, 30, 60].map((fps) {
                          final active = _videoFps == fps;
                          return GestureDetector(
                            onTap: () => setState(() => _videoFps = fps),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Text(
                                '${fps}fps',
                                style: TextStyle(
                                  color: active
                                      ? DjiTheme.djiYellow
                                      : Colors.white54,
                                  fontSize: 12,
                                  fontWeight: active
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                    const VerticalDivider(color: Colors.white12, width: 1),
                    // Coluna Resolução
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: ['4K', '2.7K', '1080P'].map((res) {
                          final active = _videoResLabel == res;
                          return GestureDetector(
                            onTap: () => setState(() => _videoResLabel = res),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Text(
                                res,
                                style: TextStyle(
                                  color: active
                                      ? DjiTheme.djiYellow
                                      : Colors.white54,
                                  fontSize: 12,
                                  fontWeight: active
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                    const VerticalDivider(color: Colors.white12, width: 1),
                    // Coluna Categorias
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _CaptureCatBtn(
                            icon: Icons.photo_camera,
                            label: 'Photo',
                            active: _captureMode == CameraCaptureMode.photo,
                            onTap: () => setState(() {
                              _captureMode = CameraCaptureMode.photo;
                              _showCaptureMenu = false;
                            }),
                          ),
                          const SizedBox(height: 12),
                          _CaptureCatBtn(
                            icon: Icons.videocam,
                            label: 'Video',
                            active: _captureMode == CameraCaptureMode.video,
                            onTap: () => setState(() {
                              _captureMode = CameraCaptureMode.video;
                              _showCaptureMenu = false;
                            }),
                          ),
                          const SizedBox(height: 12),
                          _CaptureCatBtn(
                            icon: Icons.auto_awesome,
                            label: 'Quick',
                            active: false,
                            onTap: () => setState(() {
                              _showCaptureMenu = false;
                              _showSmartModes = true;
                            }),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // 8. RODAPÉ DIREITO CLEAN: PARÂMETROS DE CÂMERA + BOTÃO PRO (Pág. 4)
          Positioned(
            right: 2,
            bottom: 10,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$_videoResLabel $_videoFps   SD 08:49',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        shadows: _hudShadow,
                      ),
                    ),
                    Text(
                      'WB ${s.whiteBalanceKelvin}K   S ${s.shutterSpeed}   ISO ${s.iso}   EV ${s.evCompensation.toStringAsFixed(1)}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 10,
                        shadows: _hudShadow,
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 10),
                GestureDetector(
                  onTap: () => setState(() => _showProPanel = !_showProPanel),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                    decoration: BoxDecoration(
                      color: _showProPanel ? Colors.white : Colors.black45,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: Colors.white70, width: 1.1),
                    ),
                    child: Text(
                      _showProPanel ? 'PRO' : 'AUTO',
                      style: TextStyle(
                        color: _showProPanel ? Colors.black : Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 9. PAINEL FLUTUANTE DE EXPOSIÇÃO MANUAL PRO (Página 5 do PDF)
          if (_showProPanel)
            Positioned(
              right: 66,
              bottom: 52,
              child: Container(
                width: 248,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xE014171F),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('ISO',
                        style: TextStyle(color: Colors.white54, fontSize: 10)),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [100, 200, 400, 800, 1600].map((v) {
                        final sel = s.iso == v;
                        return GestureDetector(
                          onTap: () => ctrl.updateSettings(s.copyWith(iso: v)),
                          child: Text(
                            '$v',
                            style: TextStyle(
                              color: sel ? DjiTheme.djiYellow : Colors.white70,
                              fontSize: 12,
                              fontWeight:
                                  sel ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('M.M (EV)',
                            style:
                                TextStyle(color: Colors.white54, fontSize: 10)),
                        Text(
                          s.evCompensation.toStringAsFixed(1),
                          style: const TextStyle(
                            color: DjiTheme.djiYellow,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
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

          // 10. CONTROLE DE RASTREAMENTO VISUAL / FOLLOW / ÓRBITA + PARAR
          if (ctrl.lockedBody != null ||
              ctrl.visualTrackingRunning ||
              t.flightState == DroneFlightState.orbitActive ||
              t.flightState == DroneFlightState.followMeActive ||
              t.flightState == DroneFlightState.waypointsActive)
            Positioned(
              top: 50,
              left: 56,
              right: 56,
              child: Center(
                child: _VisualTrackActionBar(controller: ctrl),
              ),
            )
          else if (ctrl.bodyDetectionEnabled &&
              ctrl.detectedBodies.isNotEmpty &&
              !_showSmartModes)
            Positioned(
              top: 50,
              left: 64,
              right: 64,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xB80E141B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: DjiTheme.djiGreen.withValues(alpha: 0.65)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          '${ctrl.detectedBodies.length} ${ctrl.detectedBodies.length == 1 ? 'alvo detectado' : 'alvos detectados'} (pessoas/carros) • Segure p/ travar',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: DjiTheme.djiGreen,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => ctrl.setBodyDetectionEnabled(false),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: Colors.white12,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            'Ocultar',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 11. PAINEL DE MODOS INTELIGENTES
          if (_showSmartModes)
            Positioned(
              left: 60,
              top: 66,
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

          // 12. PAINEL LATERAL DE CONFIGURAÇÕES (5 ABAS DJI FLY)
          if (_showSettings)
            SettingsDrawer(
              controller: ctrl,
              onClose: () => setState(() => _showSettings = false),
            ),

          // 13. AVISOS DE SEGURANÇA (GEO / VENTO / BATERIA) COM SOM NO CELULAR
          Positioned(
            top: (ctrl.lockedBody != null || ctrl.visualTrackingRunning)
                ? 96
                : 54,
            left: 64,
            right: 64,
            child: const IgnorePointer(
              ignoring: false,
              child: FlightAlertOverlay(compact: true),
            ),
          ),

          // 13b. FOLLOW ME AO VIVO: faixa de status + painel com o log das ações
          if (ctrl.visualTrackingRunning && !_showFollowLog)
            Positioned(
              left: 64,
              bottom: 122,
              child: FollowStatusStrip(
                log: ctrl.followLog,
                onTap: () => setState(() => _showFollowLog = true),
              ),
            ),
          if (_showFollowLog && (ctrl.visualTrackingRunning || ctrl.followLog.entries.isNotEmpty))
            Positioned(
              left: 64,
              top: 96,
              child: FollowActivityPanel(
                log: ctrl.followLog,
                running: ctrl.visualTrackingRunning,
                compact: true,
                onClose: () => setState(() => _showFollowLog = false),
              ),
            ),

          // 14. PÍLULA DE STATUS GEO + VENTO (canto inferior esquerdo)
          // Fica ao lado do minimapa, longe da coluna direita de captura — antes
          // ela flutuava em cima do botão de disparo e da telemetria de câmera.
          Positioned(
            left: 0,
            right: 0,
            bottom: 2,
            child: Center(
              child: GestureDetector(
                onTap: () => AlertSettingsSheet.show(context),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 225),
                  child: const GeoZoneStatusPill(),
                ),
              ),
            ),
          ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _DjiLeftIcon extends StatelessWidget {
  final IconData? icon;
  final String? label;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  const _DjiLeftIcon({
    this.icon,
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
          width: 34,
          height: 34,
          decoration: const BoxDecoration(
            color: Color(0x66000000),
            shape: BoxShape.circle,
          ),
          alignment: Alignment.center,
          child: label != null
              ? Text(
                  label!,
                  style: TextStyle(
                    color: color,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                )
              : Icon(icon, color: color, size: 18),
        ),
      ),
    );
  }
}

class _SignalBars extends StatelessWidget {
  final int percent;
  const _SignalBars({required this.percent});

  @override
  Widget build(BuildContext context) {
    final activeBars = (percent / 20).ceil().clamp(1, 5);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(5, (i) {
        final on = i < activeBars;
        return Container(
          width: 2.5,
          height: 5.0 + (i * 2.2),
          margin: const EdgeInsets.only(right: 1.5),
          color: on ? Colors.white : Colors.white24,
        );
      }),
    );
  }
}

class _CaptureCatBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _CaptureCatBtn({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Icon(icon,
              color: active ? DjiTheme.djiYellow : Colors.white70, size: 18),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              color: active ? DjiTheme.djiYellow : Colors.white70,
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}

class _VisualTrackActionBar extends StatelessWidget {
  final DroneController controller;

  const _VisualTrackActionBar({required this.controller});

  @override
  Widget build(BuildContext context) {
    final t = controller.telemetry;
    final locked = controller.lockedBody;
    final isOrbit = controller.visualTrackMode == VisualTrackMode.orbit;
    final missionActive = t.flightState == DroneFlightState.orbitActive ||
        t.flightState == DroneFlightState.followMeActive ||
        t.flightState == DroneFlightState.waypointsActive;
    final isActive = controller.visualTrackingRunning || missionActive;
    final distMeters = isOrbit
        ? controller.visualOrbitDistanceMeters
        : controller.visualFollowDistanceMeters;
    final isBraking = controller.visualGuidance.isBraking;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xD811151E),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: isBraking
              ? DjiTheme.djiYellow
              : (isActive
                  ? DjiTheme.djiRed
                  : DjiTheme.djiRed.withValues(alpha: 0.75)),
          width: 1.3,
        ),
        boxShadow: const [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isBraking ? Icons.pan_tool_rounded : Icons.gps_fixed,
              size: 14,
              color: isBraking ? DjiTheme.djiYellow : DjiTheme.djiRed,
            ),
            const SizedBox(width: 5),
            Text(
              isBraking
                  ? 'FREANDO!'
                  : (locked != null
                      ? '${locked.category == TrackTargetCategory.car ? 'Carro' : (locked.hasFace ? 'Rosto OK' : 'Alvo')} #${locked.id} (${locked.estimatedDistanceMeters.toStringAsFixed(1)}m)'
                      : 'Modo Ativo'),
              style: TextStyle(
                color: isBraking ? DjiTheme.djiYellow : Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),

            // Follow vs Órbita
            _BarModeChip(
              label: 'Follow',
              selected: !isOrbit,
              onTap: () =>
                  controller.setVisualTrackMode(VisualTrackMode.followStraight),
            ),
            const SizedBox(width: 4),
            _BarModeChip(
              label: 'Órbita',
              selected: isOrbit,
              onTap: () => controller.setVisualTrackMode(VisualTrackMode.orbit),
            ),
            const SizedBox(width: 8),

            // Distância configurável (- / Xm / +)
            GestureDetector(
              onTap: () {
                if (isOrbit) {
                  controller.setVisualOrbitDistance(distMeters - 1.0);
                } else {
                  controller.setVisualFollowDistance(distMeters - 1.0);
                }
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Icon(Icons.remove_circle_outline,
                    color: Colors.white70, size: 16),
              ),
            ),
            Text(
              '${distMeters.round()}m',
              style: const TextStyle(
                color: DjiTheme.djiYellow,
                fontSize: 11.5,
                fontWeight: FontWeight.bold,
              ),
            ),
            GestureDetector(
              onTap: () {
                if (isOrbit) {
                  controller.setVisualOrbitDistance(distMeters + 1.0);
                } else {
                  controller.setVisualFollowDistance(distMeters + 1.0);
                }
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Icon(Icons.add_circle_outline,
                    color: Colors.white70, size: 16),
              ),
            ),
            const SizedBox(width: 8),

            // Botão Iniciar / Parar
            GestureDetector(
              onTap: () async {
                if (isActive) {
                  await controller.stopVisualTracking();
                  await controller.pauseWaypointsMission();
                } else {
                  await controller.startVisualTracking();
                }
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: isActive ? DjiTheme.djiRed : DjiTheme.djiGreen,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isActive ? Icons.stop : Icons.play_arrow,
                      size: 14,
                      color: isActive ? Colors.white : Colors.black,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      isActive ? 'Parar' : 'Iniciar',
                      style: TextStyle(
                        color: isActive ? Colors.white : Colors.black,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            if (!isActive && locked != null) ...[
              const SizedBox(width: 6),
              GestureDetector(
                onTap: controller.unlockBody,
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: Icon(Icons.close, color: Colors.white54, size: 16),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BarModeChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _BarModeChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(
          color: selected ? DjiTheme.primaryBlue : Colors.white10,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : Colors.white70,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}


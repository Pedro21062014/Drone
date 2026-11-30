import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import '../models/drone_telemetry.dart';
import '../models/waypoint_model.dart';
import 'drone_protocol_adapter.dart';

/// Simulador completo de física de voo do LYZRC L900 / L900 Pro.
/// Permite testar HUD, joysticks virtuais, consumo real de bateria 2S (7.4V),
/// cálculo preditivo de Auto-RTH, Órbita 360°, Follow Me e Waypoints antes
/// de conectar o drone real.
class SimulatorDroneAdapter implements DroneProtocolAdapter {
  final _telemetryController = StreamController<DroneTelemetry>.broadcast();
  final _videoController = StreamController<Uint8List>.broadcast();
  final _eventController = StreamController<DroneEventMessage>.broadcast();

  Timer? _physicsTimer;
  ControlInput _input = const ControlInput();
  OrbitConfig? _orbitConfig;
  double _orbitAngleRad = 0.0;
  List<WaypointItem> _waypoints = [];
  int _waypointIndex = 0;
  double _rthTargetAlt = 30.0;

  DroneTelemetry _state = const DroneTelemetry(
    latitude: -23.550520,
    longitude: -46.633308,
    homeLatitude: -23.550520,
    homeLongitude: -46.633308,
    batteryPercent: 92.0,
    batteryVoltage: 8.22,
    satellites: 16,
    gpsModeEnabled: true,
    gpsLocationOk: true,
    flightModeLabel: 'GPS',
    wifiSignalPercent: 96,
    wifiRssiDbm: -45,
  );

  @override
  Stream<DroneTelemetry> get telemetryStream => _telemetryController.stream;

  @override
  Stream<Uint8List> get videoFrameStream => _videoController.stream;

  @override
  Stream<DroneEventMessage> get eventStream => _eventController.stream;

  @override
  bool get isSimulated => true;

  void setRthTargetAltitude(double altMeters) {
    _rthTargetAlt = altMeters;
  }

  void setInitialLocation(double lat, double lng) {
    if (_state.isMotorsArmed) return;
    _state = _state.copyWith(
      latitude: lat,
      longitude: lng,
      homeLatitude: lat,
      homeLongitude: lng,
    );
    _telemetryController.add(_state);
  }

  @override
  Future<bool> connect() async {
    _state = _state.copyWith(
      isConnected: true,
      flightState: DroneFlightState.readyToFly,
      satellites: 16,
      gpsModeEnabled: true,
      gpsLocationOk: true,
      flightModeLabel: 'GPS',
      wifiSignalPercent: 96,
      wifiRssiDbm: -45,
      batteryPercent: 92.0,
      batteryVoltage: 8.22,
    );
    _telemetryController.add(_state);

    _physicsTimer?.cancel();
    _physicsTimer = Timer.periodic(
      const Duration(milliseconds: 50), // 20 Hz
      (_) => _stepPhysics(0.05),
    );
    return true;
  }

  void _stepPhysics(double dt) {
    if (!_state.isConnected) return;

    var alt = _state.altitudeMeters;
    var lat = _state.latitude;
    var lng = _state.longitude;
    var yaw = _state.yawDeg;
    var pitch = _state.pitchDeg;
    var roll = _state.rollDeg;
    var hSpeed = 0.0;
    var vSpeed = 0.0;
    var flightState = _state.flightState;
    var armed = _state.isMotorsArmed;

    // 1. Comportamento por estado de voo
    if (flightState == DroneFlightState.takingOff) {
      vSpeed = 2.0;
      alt += vSpeed * dt;
      if (alt >= 2.2) {
        alt = 2.2;
        vSpeed = 0.0;
        flightState = DroneFlightState.inFlight;
      }
    } else if (flightState == DroneFlightState.landing) {
      vSpeed = -1.6;
      alt += vSpeed * dt;
      if (alt <= 0.0) {
        alt = 0.0;
        vSpeed = 0.0;
        armed = false;
        flightState = DroneFlightState.readyToFly;
      }
    } else if (flightState == DroneFlightState.rthActive) {
      final dLatM = (_state.homeLatitude - lat) * 111320.0;
      final dLngM = (_state.homeLongitude - lng) *
          111320.0 *
          math.cos(lat * math.pi / 180.0);
      final dist = math.sqrt(dLatM * dLatM + dLngM * dLngM);

      if (dist > 1.5) {
        // Sobe até altitude segura de RTH antes de retornar
        if (alt < _rthTargetAlt - 0.5) {
          vSpeed = 2.5;
          alt += vSpeed * dt;
        } else {
          final speed = 6.5;
          hSpeed = speed;
          final bearing = math.atan2(dLngM, dLatM);
          yaw = (bearing * 180.0 / math.pi + 360) % 360;
          lat += (math.cos(bearing) * speed * dt) / 111320.0;
          lng += (math.sin(bearing) * speed * dt) /
              (111320.0 * math.cos(lat * math.pi / 180.0));
        }
      } else {
        // Chegou ao Home -> pousa
        flightState = DroneFlightState.landing;
      }
    } else if (flightState == DroneFlightState.orbitActive && _orbitConfig != null) {
      final cfg = _orbitConfig!;
      final dir = cfg.clockwise ? 1.0 : -1.0;
      final angularSpeed = cfg.speedMs / math.max(cfg.radiusMeters, 3.0);
      _orbitAngleRad += angularSpeed * dt * dir;
      hSpeed = cfg.speedMs;

      final offsetNorth = math.cos(_orbitAngleRad) * cfg.radiusMeters;
      final offsetEast = math.sin(_orbitAngleRad) * cfg.radiusMeters;
      lat = cfg.centerLat + offsetNorth / 111320.0;
      lng = cfg.centerLng +
          offsetEast / (111320.0 * math.cos(cfg.centerLat * math.pi / 180.0));

      // Nariz apontado para o centro do POI
      final toCenterNorth = (cfg.centerLat - lat) * 111320.0;
      final toCenterEast = (cfg.centerLng - lng) *
          111320.0 *
          math.cos(lat * math.pi / 180.0);
      yaw = (math.atan2(toCenterEast, toCenterNorth) * 180.0 / math.pi + 360) % 360;
      alt += ((cfg.altitudeMeters - alt) * 0.8) * dt;
    } else if (flightState == DroneFlightState.waypointsActive &&
        _waypoints.isNotEmpty) {
      final wp = _waypoints[_waypointIndex];
      final dLatM = (wp.position.latitude - lat) * 111320.0;
      final dLngM = (wp.position.longitude - lng) *
          111320.0 *
          math.cos(lat * math.pi / 180.0);
      final dist = math.sqrt(dLatM * dLatM + dLngM * dLngM);

      if (dist > 1.2) {
        const wpSpeed = 5.5;
        hSpeed = wpSpeed;
        final bearing = math.atan2(dLngM, dLatM);
        yaw = (bearing * 180.0 / math.pi + 360) % 360;
        lat += (math.cos(bearing) * wpSpeed * dt) / 111320.0;
        lng += (math.sin(bearing) * wpSpeed * dt) /
            (111320.0 * math.cos(lat * math.pi / 180.0));
        alt += ((wp.altitudeMeters - alt) * 1.2) * dt;
      } else {
        if (_waypointIndex < _waypoints.length - 1) {
          _waypointIndex++;
        } else {
          flightState = DroneFlightState.inFlight;
        }
      }
    } else if (armed &&
        (flightState == DroneFlightState.inFlight ||
            flightState == DroneFlightState.followMeActive)) {
      // Controle manual via Joysticks Virtuais
      yaw = (yaw + _input.yaw * 95.0 * dt + 360.0) % 360.0;
      vSpeed = _input.throttle * 3.5;
      alt = (alt + vSpeed * dt).clamp(0.0, 250.0);

      final forwardMs = _input.pitch * 9.5;
      final rightMs = _input.roll * 9.5;
      hSpeed = math.sqrt(forwardMs * forwardMs + rightMs * rightMs);

      final headingRad =
          (_input.headless ? 0.0 : yaw) * math.pi / 180.0;
      final northMs =
          forwardMs * math.cos(headingRad) - rightMs * math.sin(headingRad);
      final eastMs =
          forwardMs * math.sin(headingRad) + rightMs * math.cos(headingRad);

      lat += (northMs * dt) / 111320.0;
      lng += (eastMs * dt) / (111320.0 * math.cos(lat * math.pi / 180.0));

      pitch = _input.pitch * 18.0;
      roll = _input.roll * 18.0;
    }

    // 2. Distância horizontal até o Home
    final homeDLat = (lat - _state.homeLatitude) * 111320.0;
    final homeDLng = (lng - _state.homeLongitude) *
        111320.0 *
        math.cos(_state.homeLatitude * math.pi / 180.0);
    final distToHome = math.sqrt(homeDLat * homeDLat + homeDLng * homeDLng);

    // 3. Consumo realista de bateria 2S (7.4V) baseado em esforço de voo
    double drainPerSec = armed
        ? (0.085 + (hSpeed * 0.008) + (vSpeed.abs() * 0.012))
        : 0.005;
    // Acelerado ligeiramente (2.2x) no simulador para facilitar testes de RTH!
    final nextBatt =
        (_state.batteryPercent - drainPerSec * dt * 2.2).clamp(0.0, 100.0);

    // Curva realista de tensão 2S LiPo sob carga (8.40V cheia -> 6.80V vazia)
    final loadSag = armed ? (0.12 + hSpeed * 0.015) : 0.0;
    final voltage =
        (6.80 + (nextBatt / 100.0) * 1.60 - loadSag).clamp(6.40, 8.40);

    final remainingSec = drainPerSec > 0
        ? (nextBatt / drainPerSec).round().clamp(0, 1800)
        : 1500;

    // 4. Sinal Wi-Fi 5G decai com distância
    final wifiPct = (98 - (distToHome / 6.0)).round().clamp(15, 99);
    final rssi = (-42 - (distToHome / 9.0)).round().clamp(-92, -38);

    // 5. Atualiza trilha de voo no minimapa
    final trail = List<List<double>>.from(_state.flightTrail);
    if (armed &&
        (trail.isEmpty ||
            (lat - trail.last[0]).abs() > 0.000015 ||
            (lng - trail.last[1]).abs() > 0.000015)) {
      trail.add([lat, lng]);
      if (trail.length > 200) trail.removeAt(0);
    }

    _state = _state.copyWith(
      flightState: flightState,
      isMotorsArmed: armed,
      latitude: lat,
      longitude: lng,
      altitudeMeters: alt,
      distanceToHomeMeters: distToHome,
      horizontalSpeedMs: hSpeed,
      verticalSpeedMs: vSpeed,
      pitchDeg: pitch,
      rollDeg: roll,
      yawDeg: yaw,
      batteryPercent: nextBatt,
      batteryVoltage: voltage,
      drainRatePercentPerSec: drainPerSec,
      estimatedRemainingFlightSec: remainingSec,
      wifiSignalPercent: wifiPct,
      wifiRssiDbm: rssi,
      downwardSensorMeters: alt < 5.0 ? alt : 0.0,
      flightTrail: trail,
      recordingDurationSec: _state.isRecording
          ? _state.recordingDurationSec + (dt >= 0.05 ? 0 : 0)
          : _state.recordingDurationSec,
    );
    _telemetryController.add(_state);
  }

  @override
  Future<void> disconnect() async {
    _physicsTimer?.cancel();
    _state = _state.copyWith(
      isConnected: false,
      flightState: DroneFlightState.disconnected,
    );
    _telemetryController.add(_state);
  }

  @override
  void sendControl(ControlInput input) {
    _input = input;
  }

  @override
  Future<void> takeoff() async {
    _state = _state.copyWith(
      isMotorsArmed: true,
      flightState: DroneFlightState.takingOff,
      homeLatitude: _state.latitude,
      homeLongitude: _state.longitude,
      flightTrail: [
        [_state.latitude, _state.longitude]
      ],
    );
    _telemetryController.add(_state);
  }

  @override
  Future<void> land() async {
    _orbitConfig = null;
    _state = _state.copyWith(flightState: DroneFlightState.landing);
    _telemetryController.add(_state);
  }

  @override
  Future<void> triggerRth() async {
    _orbitConfig = null;
    _state = _state.copyWith(flightState: DroneFlightState.rthActive);
    _telemetryController.add(_state);
  }

  @override
  Future<void> cancelRth() async {
    _state = _state.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_state);
  }

  @override
  Future<void> emergencyStop() async {
    _orbitConfig = null;
    _state = _state.copyWith(
      flightState: DroneFlightState.emergencyStopped,
      isMotorsArmed: false,
      altitudeMeters: 0.0,
      horizontalSpeedMs: 0.0,
      verticalSpeedMs: 0.0,
    );
    _telemetryController.add(_state);
  }

  @override
  Future<void> setHeadless(bool enabled) async {
    _state = _state.copyWith(headlessMode: enabled);
    _telemetryController.add(_state);
    _eventController.add(DroneEventMessage(
      code: enabled ? 'headless_on' : 'headless_off',
      title: enabled ? 'Modo Headless ativado' : 'Modo Headless desativado',
    ));
  }

  @override
  Future<void> setGpsMode(bool enabled) async {
    _state = _state.copyWith(
      gpsModeEnabled: enabled,
      flightModeLabel: enabled ? 'GPS' : 'Indoor',
    );
    _telemetryController.add(_state);
    _eventController.add(DroneEventMessage(
      code: enabled ? 'gps_mode_on' : 'gps_mode_off',
      title: enabled
          ? 'Modo GPS ativado (Hold)'
          : 'GPS desativado — Modo Indoor (Óptico)',
      severity:
          enabled ? DroneEventSeverity.success : DroneEventSeverity.warning,
    ));
  }

  @override
  Future<void> calibrateGyro() async {
    _eventController.add(DroneEventMessage(
      code: 'cal_gyro_ok',
      title: 'Giroscópio calibrado com sucesso!',
      severity: DroneEventSeverity.success,
    ));
  }

  @override
  Future<void> calibrateCompass() async {
    _eventController.add(DroneEventMessage(
      code: 'cal_compass_horiz',
      title: 'Calibração da bússola: gire o drone na horizontal (360°)',
      severity: DroneEventSeverity.info,
    ));
  }

  @override
  Future<void> startOrbit(OrbitConfig config) async {
    _orbitConfig = config;
    _orbitAngleRad = 0.0;
    _state = _state.copyWith(flightState: DroneFlightState.orbitActive);
    _telemetryController.add(_state);
  }

  @override
  Future<void> stopOrbit() async {
    _orbitConfig = null;
    _state = _state.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_state);
  }

  @override
  Future<void> updateFollowMeTarget({
    required double phoneLat,
    required double phoneLng,
    required double minDistanceMeters,
    required double targetAltitudeMeters,
  }) async {
    _state = _state.copyWith(flightState: DroneFlightState.followMeActive);
    final dLat = (phoneLat - _state.latitude) * 111320.0;
    final dLng = (phoneLng - _state.longitude) *
        111320.0 *
        math.cos(_state.latitude * math.pi / 180.0);
    final dist = math.sqrt(dLat * dLat + dLng * dLng);
    if (dist > minDistanceMeters) {
      _input = ControlInput(
        pitch: 0.55,
        throttle: ((targetAltitudeMeters - _state.altitudeMeters) / 10.0)
            .clamp(-0.3, 0.3),
      );
    } else {
      _input = const ControlInput();
    }
    _telemetryController.add(_state);
  }

  @override
  Future<void> stopFollowMe() async {
    _input = const ControlInput();
    _state = _state.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_state);
  }

  @override
  Future<void> startWaypoints(List<WaypointItem> waypoints) async {
    if (waypoints.isEmpty) return;
    _waypoints = List.from(waypoints);
    _waypointIndex = 0;
    _state = _state.copyWith(flightState: DroneFlightState.waypointsActive);
    _telemetryController.add(_state);
  }

  @override
  Future<void> pauseWaypoints() async {
    _waypoints = [];
    _state = _state.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_state);
  }

  @override
  Future<void> cancelWaypoints() async {
    await pauseWaypoints();
  }

  @override
  Future<void> capturePhoto() async {
    _state = _state.copyWith(photoCount: _state.photoCount + 1);
    _telemetryController.add(_state);
  }

  @override
  Future<void> toggleVideoRecording(bool start) async {
    _state = _state.copyWith(
      isRecording: start,
      recordingDurationSec: start ? 0 : _state.recordingDurationSec,
    );
    _telemetryController.add(_state);
  }

  @override
  Future<void> setGimbalTilt(double degrees) async {
    _state = _state.copyWith(gimbalTiltDeg: degrees.clamp(-90.0, 0.0));
    _telemetryController.add(_state);
  }

  @override
  Future<void> switchCamera(bool useDownwardCamera) async {}

  /// Permite simular bateria baixa rapidamente para testar o Auto-RTH
  void debugSetBattery(double percent) {
    final p = percent.clamp(5.0, 100.0);
    _state = _state.copyWith(
      batteryPercent: p,
      batteryVoltage: 6.80 + (p / 100.0) * 1.60,
    );
    _telemetryController.add(_state);
  }

  @override
  void dispose() {
    _physicsTimer?.cancel();
    _telemetryController.close();
    _videoController.close();
    _eventController.close();
  }
}

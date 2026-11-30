import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import '../models/drone_telemetry.dart';
import '../models/flight_log.dart';
import '../models/flight_settings.dart';
import '../models/waypoint_model.dart';
import '../protocol/drone_protocol_adapter.dart';
import '../protocol/l900_protocol_config.dart';
import '../protocol/l900_udp_adapter.dart';
import '../protocol/simulator_drone_adapter.dart';
import 'smart_battery_rth_manager.dart';
import 'storage_manager.dart';

class DroneController extends ChangeNotifier {
  final SmartBatteryRTHManager _batteryManager = SmartBatteryRTHManager();
  final StorageManager _storage = StorageManager();

  DroneProtocolAdapter _adapter = SimulatorDroneAdapter();
  DroneConnectionMode _connectionMode = DroneConnectionMode.simulator;
  FlightSettings _settings = const FlightSettings();
  DroneTelemetry _telemetry = const DroneTelemetry();
  SmartBatteryRthSnapshot _batterySnapshot = const SmartBatteryRthSnapshot();

  StreamSubscription<DroneTelemetry>? _telemetrySub;
  StreamSubscription<Uint8List>? _videoSub;
  StreamSubscription<L900LinkDiagnostics>? _diagSub;
  Timer? _controlLoopTimer;
  Timer? _rthCountdownTimer;
  Timer? _followMeTimer;

  Uint8List? _latestVideoFrame;
  ControlInput _rawStickInput = const ControlInput();
  L900LinkDiagnostics _diagnostics = const L900LinkDiagnostics();

  // Contagem regressiva de 5 segundos para Auto-RTH
  int _autoRthCountdownSec = 0;
  bool _autoRthTriggeredThisFlight = false;
  bool _rthCancelledByPilot = false;

  // Follow Me
  bool _visualFollowActive = false;

  // Waypoints
  final List<WaypointItem> _waypoints = [];
  int? _selectedWaypointIndex;

  // Álbum & Logs
  List<FlightLogEntry> _flightLogs = [];
  List<CapturedMediaItem> _mediaItems = [];
  LatLng? _lastKnownDroneLatLng;
  LatLng? _userLocation;
  bool _locationPermissionGranted = false;
  DateTime? _flightStartTime;
  double _flightMaxAlt = 0;
  double _flightMaxDist = 0;

  // Getters
  DroneConnectionMode get connectionMode => _connectionMode;
  FlightSettings get settings => _settings;
  DroneTelemetry get telemetry => _telemetry;
  SmartBatteryRthSnapshot get batterySnapshot => _batterySnapshot;
  Uint8List? get latestVideoFrame => _latestVideoFrame;
  L900LinkDiagnostics get diagnostics => _diagnostics;
  int get autoRthCountdownSec => _autoRthCountdownSec;
  bool get isAutoRthCountdownActive => _autoRthCountdownSec > 0;
  bool get visualFollowActive => _visualFollowActive;
  List<WaypointItem> get waypoints => List.unmodifiable(_waypoints);
  int? get selectedWaypointIndex => _selectedWaypointIndex;
  List<FlightLogEntry> get flightLogs => List.unmodifiable(_flightLogs);
  List<CapturedMediaItem> get mediaItems => List.unmodifiable(_mediaItems);
  LatLng? get lastKnownDroneLatLng => _lastKnownDroneLatLng;
  LatLng? get userLocation => _userLocation;
  bool get locationPermissionGranted => _locationPermissionGranted;

  DroneController() {
    _initStorage();
  }

  /// Solicita permissão real de localização GPS (Android/iOS) e centraliza
  /// os mapas e o ponto Home do simulador na posição real do usuário.
  Future<LatLng?> requestUserLocation() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return _userLocation;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _locationPermissionGranted = false;
        notifyListeners();
        return null;
      }

      _locationPermissionGranted = true;
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );

      final latLng = LatLng(pos.latitude, pos.longitude);
      _userLocation = latLng;
      _lastKnownDroneLatLng ??= latLng;

      if (_adapter is SimulatorDroneAdapter) {
        (_adapter as SimulatorDroneAdapter)
            .setInitialLocation(pos.latitude, pos.longitude);
      }
      if (!_telemetry.isMotorsArmed) {
        _telemetry = _telemetry.copyWith(
          latitude: pos.latitude,
          longitude: pos.longitude,
          homeLatitude: pos.latitude,
          homeLongitude: pos.longitude,
        );
      }
      notifyListeners();
      return latLng;
    } catch (_) {
      return _userLocation;
    }
  }

  Future<void> _initStorage() async {
    _flightLogs = await _storage.loadFlightLogs();
    _mediaItems = await _storage.loadMedia();
    final lastLoc = await _storage.loadLastKnownDroneLocation();
    if (lastLoc != null) {
      _lastKnownDroneLatLng = LatLng(lastLoc[0], lastLoc[1]);
    }
    notifyListeners();
  }

  Future<void> setConnectionMode(DroneConnectionMode mode) async {
    if (_connectionMode == mode) return;
    await disconnect();
    _connectionMode = mode;
    _adapter = mode == DroneConnectionMode.simulator
        ? SimulatorDroneAdapter()
        : L900UdpAdapter();
    notifyListeners();
  }

  Future<bool> connect() async {
    await _telemetrySub?.cancel();
    await _videoSub?.cancel();
    await _diagSub?.cancel();

    _telemetrySub = _adapter.telemetryStream.listen(_onTelemetry);
    _videoSub = _adapter.videoFrameStream.listen((frame) {
      _latestVideoFrame = frame;
      notifyListeners();
    });
    if (_adapter is L900UdpAdapter) {
      _diagSub = (_adapter as L900UdpAdapter).diagnosticsStream.listen((d) {
        _diagnostics = d;
        notifyListeners();
      });
    }

    if (_adapter is SimulatorDroneAdapter) {
      (_adapter as SimulatorDroneAdapter)
          .setRthTargetAltitude(_settings.autoRthAltitudeMeters);
    }

    final ok = await _adapter.connect();
    if (ok) {
      _startControlLoop();
    }
    notifyListeners();
    return ok;
  }

  Future<void> disconnect() async {
    _controlLoopTimer?.cancel();
    _rthCountdownTimer?.cancel();
    _followMeTimer?.cancel();
    _autoRthCountdownSec = 0;
    await _saveFlightLogIfNeeded();
    await _adapter.disconnect();
    notifyListeners();
  }

  void _startControlLoop() {
    _controlLoopTimer?.cancel();
    _controlLoopTimer = Timer.periodic(
      L900ProtocolConfig.controlLoopInterval, // 25 Hz
      (_) {
        final mult = _settings.speedMultiplier;
        final adjusted = ControlInput(
          throttle: _rawStickInput.throttle * mult,
          yaw: _rawStickInput.yaw * mult * _settings.yawExpo,
          pitch: (_rawStickInput.pitch * mult + _settings.pitchTrim).clamp(-1.0, 1.0),
          roll: (_rawStickInput.roll * mult + _settings.rollTrim).clamp(-1.0, 1.0),
          headless: _telemetry.headlessMode,
        );
        _adapter.sendControl(adjusted);
      },
    );
  }

  void updateStickInput(ControlInput input) {
    _rawStickInput = input;
  }

  void _onTelemetry(DroneTelemetry t) {
    _telemetry = t;
    _lastKnownDroneLatLng = LatLng(t.latitude, t.longitude);

    if (t.isMotorsArmed) {
      _flightStartTime ??= DateTime.now();
      if (t.altitudeMeters > _flightMaxAlt) _flightMaxAlt = t.altitudeMeters;
      if (t.distanceToHomeMeters > _flightMaxDist) {
        _flightMaxDist = t.distanceToHomeMeters;
      }
    } else if (_flightStartTime != null) {
      _saveFlightLogIfNeeded();
      _autoRthTriggeredThisFlight = false;
      _rthCancelledByPilot = false;
    }

    _batterySnapshot = _batteryManager.evaluate(
      telemetry: t,
      settings: _settings,
    );

    // Dispara contagem regressiva de 5s para Auto-RTH se necessário
    if (_batterySnapshot.alertLevel == SmartBatteryAlertLevel.criticalAutoRth &&
        t.flightState != DroneFlightState.rthActive &&
        t.flightState != DroneFlightState.landing &&
        !_autoRthTriggeredThisFlight &&
        !_rthCancelledByPilot &&
        _autoRthCountdownSec == 0) {
      _startAutoRthCountdown();
    }

    notifyListeners();
  }

  void _startAutoRthCountdown() {
    _autoRthCountdownSec = 5;
    _rthCountdownTimer?.cancel();
    _rthCountdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_autoRthCountdownSec <= 1) {
        timer.cancel();
        _autoRthCountdownSec = 0;
        _autoRthTriggeredThisFlight = true;
        triggerRth();
      } else {
        _autoRthCountdownSec--;
      }
      notifyListeners();
    });
  }

  void cancelAutoRthCountdown() {
    _rthCountdownTimer?.cancel();
    _autoRthCountdownSec = 0;
    _rthCancelledByPilot = true;
    notifyListeners();
  }

  Future<void> _saveFlightLogIfNeeded() async {
    if (_flightStartTime == null) return;
    final dur = DateTime.now().difference(_flightStartTime!).inSeconds;
    _flightStartTime = null;
    if (dur < 2) return;

    final entry = FlightLogEntry(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      timestamp: DateTime.now(),
      durationSeconds: dur,
      maxAltitudeMeters: _flightMaxAlt,
      maxDistanceMeters: _flightMaxDist,
      lastLatitude: _telemetry.latitude,
      lastLongitude: _telemetry.longitude,
      modeName: _connectionMode == DroneConnectionMode.simulator
          ? 'Simulador L900'
          : 'LYZRC L900 5G',
    );
    _flightMaxAlt = 0;
    _flightMaxDist = 0;
    await _storage.addFlightLog(entry);
    _flightLogs = await _storage.loadFlightLogs();
  }

  // Comandos de Voo
  String? checkTakeoffAllowed() {
    if (!_telemetry.isConnected) return 'Drone desconectado.';
    if (_settings.gpsTakeoffLock && _telemetry.satellites < 7) {
      return 'Trava de GPS ativa: aguarde >= 7 satélites (atual: ${_telemetry.satellites}).';
    }
    return null;
  }

  Future<void> takeoff() => _adapter.takeoff();
  Future<void> land() => _adapter.land();
  Future<void> triggerRth() => _adapter.triggerRth();
  Future<void> cancelRth() => _adapter.cancelRth();
  Future<void> emergencyStop() => _adapter.emergencyStop();
  Future<void> setHeadless(bool v) => _adapter.setHeadless(v);
  Future<void> calibrateGyro() => _adapter.calibrateGyro();
  Future<void> calibrateCompass() => _adapter.calibrateCompass();

  // Modos Inteligentes
  Future<void> startOrbit(OrbitConfig cfg) => _adapter.startOrbit(cfg);
  Future<void> stopOrbit() => _adapter.stopOrbit();

  Future<void> startGpsFollowMe({
    double minDistanceMeters = 6.0,
    double targetAltitudeMeters = 12.0,
  }) async {
    _followMeTimer?.cancel();
    _followMeTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      try {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 2),
          ),
        );
        await _adapter.updateFollowMeTarget(
          phoneLat: pos.latitude,
          phoneLng: pos.longitude,
          minDistanceMeters: minDistanceMeters,
          targetAltitudeMeters: targetAltitudeMeters,
        );
      } catch (_) {
        // Fallback no simulador caso GPS do dispositivo esteja indisponível
        await _adapter.updateFollowMeTarget(
          phoneLat: _telemetry.homeLatitude + 0.00012,
          phoneLng: _telemetry.homeLongitude + 0.00008,
          minDistanceMeters: minDistanceMeters,
          targetAltitudeMeters: targetAltitudeMeters,
        );
      }
    });
  }

  Future<void> stopFollowMe() async {
    _followMeTimer?.cancel();
    _visualFollowActive = false;
    await _adapter.stopFollowMe();
    notifyListeners();
  }

  void toggleVisualFollow(bool active) {
    _visualFollowActive = active;
    notifyListeners();
  }

  // Waypoints
  void addWaypoint(LatLng pos) {
    _waypoints.add(
      WaypointItem(
        index: _waypoints.length + 1,
        position: pos,
        altitudeMeters: _settings.autoRthAltitudeMeters,
      ),
    );
    _selectedWaypointIndex = _waypoints.length - 1;
    notifyListeners();
  }

  void updateWaypoint(int index, WaypointItem updated) {
    if (index < 0 || index >= _waypoints.length) return;
    _waypoints[index] = updated;
    notifyListeners();
  }

  void selectWaypoint(int? index) {
    _selectedWaypointIndex = index;
    notifyListeners();
  }

  void clearWaypoints() {
    _waypoints.clear();
    _selectedWaypointIndex = null;
    notifyListeners();
  }

  Future<void> startWaypointsMission() => _adapter.startWaypoints(_waypoints);
  Future<void> pauseWaypointsMission() => _adapter.pauseWaypoints();

  // Câmera & Álbum
  Future<void> capturePhoto() async {
    await _adapter.capturePhoto();
    final item = CapturedMediaItem(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      title: 'L900_IMG_${_mediaItems.length + 1}.JPG',
      type: MediaType.photo,
      createdAt: DateTime.now(),
      resolution: _settings.hdVideoDefinition ? '4K' : '1080p',
    );
    _mediaItems.insert(0, item);
    await _storage.saveMedia(_mediaItems);
    notifyListeners();
  }

  Future<void> toggleRecording() async {
    final next = !_telemetry.isRecording;
    await _adapter.toggleVideoRecording(next);
    if (!next) {
      final item = CapturedMediaItem(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        title: 'L900_VID_${_mediaItems.length + 1}.MP4',
        type: MediaType.video,
        createdAt: DateTime.now(),
        durationSeconds: 18,
        resolution: _settings.hdVideoDefinition ? '1080p 60' : '720p 30',
      );
      _mediaItems.insert(0, item);
      await _storage.saveMedia(_mediaItems);
    }
    notifyListeners();
  }

  Future<void> toggleMediaFavorite(String id) async {
    _mediaItems = _mediaItems
        .map((m) => m.id == id ? m.copyWith(isFavorite: !m.isFavorite) : m)
        .toList();
    await _storage.saveMedia(_mediaItems);
    notifyListeners();
  }

  Future<void> deleteMedia(String id) async {
    _mediaItems.removeWhere((m) => m.id == id);
    await _storage.saveMedia(_mediaItems);
    notifyListeners();
  }

  Future<void> setGimbalTilt(double deg) => _adapter.setGimbalTilt(deg);
  Future<void> switchCamera(bool downward) => _adapter.switchCamera(downward);

  void updateSettings(FlightSettings next) {
    _settings = next;
    if (_adapter is SimulatorDroneAdapter) {
      (_adapter as SimulatorDroneAdapter)
          .setRthTargetAltitude(next.autoRthAltitudeMeters);
    }
    notifyListeners();
  }

  void debugDrainBatteryTo(double percent) {
    if (_adapter is SimulatorDroneAdapter) {
      (_adapter as SimulatorDroneAdapter).debugSetBattery(percent);
    }
  }

  @override
  void dispose() {
    _controlLoopTimer?.cancel();
    _rthCountdownTimer?.cancel();
    _followMeTimer?.cancel();
    _telemetrySub?.cancel();
    _videoSub?.cancel();
    _adapter.dispose();
    super.dispose();
  }
}

import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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

  DroneProtocolAdapter _adapter = L900UdpAdapter();
  DroneConnectionMode _connectionMode = DroneConnectionMode.wifiL900;
  FlightSettings _settings = const FlightSettings();
  DroneTelemetry _telemetry = const DroneTelemetry();
  SmartBatteryRthSnapshot _batterySnapshot = const SmartBatteryRthSnapshot();

  final _eventController = StreamController<DroneEventMessage>.broadcast();
  StreamSubscription<DroneTelemetry>? _telemetrySub;
  StreamSubscription<Uint8List>? _videoSub;
  StreamSubscription<DroneEventMessage>? _eventSub;
  StreamSubscription<L900LinkDiagnostics>? _diagSub;
  Timer? _controlLoopTimer;
  Timer? _rthCountdownTimer;
  Timer? _followMeTimer;
  Timer? _recordingTimer;

  Uint8List? _latestVideoFrame;
  ControlInput _rawStickInput = const ControlInput();
  L900LinkDiagnostics _diagnostics = const L900LinkDiagnostics();

  // Contagem regressiva de 5 segundos para Auto-RTH
  int _autoRthCountdownSec = 0;
  bool _autoRthTriggeredThisFlight = false;
  bool _rthCancelledByPilot = false;

  // Gravação local de quadros de câmera
  bool _isRecordingLocal = false;
  DateTime? _recordingStartedAt;
  int _activeRecordingSeconds = 0;
  String? _activeRecordingDir;
  String? _activeRecordingId;
  int _recordedFrameCount = 0;
  DateTime? _lastSavedClipFrameAt;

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
  bool _disposed = false;
  DateTime? _flightStartTime;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }
  double _flightMaxAlt = 0;
  double _flightMaxDist = 0;

  // Getters
  DroneConnectionMode get connectionMode => _connectionMode;
  FlightSettings get settings => _settings;
  DroneTelemetry get telemetry => _telemetry;
  SmartBatteryRthSnapshot get batterySnapshot => _batterySnapshot;
  Stream<DroneEventMessage> get eventStream => _eventController.stream;
  Uint8List? get latestVideoFrame => _latestVideoFrame;
  L900LinkDiagnostics get diagnostics => _diagnostics;
  int get autoRthCountdownSec => _autoRthCountdownSec;
  bool get isAutoRthCountdownActive => _autoRthCountdownSec > 0;
  bool get isRecordingActive => _isRecordingLocal || _telemetry.isRecording;
  int get activeRecordingSeconds => _activeRecordingSeconds;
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
        _safeNotify();
        return null;
      }

      _locationPermissionGranted = true;
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );
      if (_disposed) return _userLocation;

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
      _safeNotify();
      return latLng;
    } catch (_) {
      return _userLocation;
    }
  }

  Future<void> _initStorage() async {
    _flightLogs = await _storage.loadFlightLogs();
    _mediaItems = await _storage.loadMedia();
    final lastLoc = await _storage.loadLastKnownDroneLocation();
    if (_disposed) return;
    if (lastLoc != null) {
      _lastKnownDroneLatLng = LatLng(lastLoc[0], lastLoc[1]);
    }
    _safeNotify();
  }

  Future<void> setConnectionMode(
    DroneConnectionMode mode, {
    bool forceReconnect = false,
  }) async {
    if (_connectionMode == mode && !forceReconnect) return;
    await disconnect();
    await _telemetrySub?.cancel();
    await _videoSub?.cancel();
    await _eventSub?.cancel();
    await _diagSub?.cancel();
    _adapter.dispose();

    _connectionMode = mode;
    _latestVideoFrame = null;
    _diagnostics = const L900LinkDiagnostics();
    _adapter = mode == DroneConnectionMode.simulator
        ? SimulatorDroneAdapter()
        : L900UdpAdapter();
    notifyListeners();
  }

  Future<bool> connect() async {
    await _telemetrySub?.cancel();
    await _videoSub?.cancel();
    await _eventSub?.cancel();
    await _diagSub?.cancel();
    _latestVideoFrame = null;

    _telemetrySub = _adapter.telemetryStream.listen(_onTelemetry);
    _videoSub = _adapter.videoFrameStream.listen(_onVideoFrame);
    _eventSub = _adapter.eventStream.listen(_onAdapterEvent);

    if (_adapter is L900UdpAdapter) {
      final udp = _adapter as L900UdpAdapter;
      udp.updateHdPreference(_settings.hdVideoDefinition);
      _diagSub = udp.diagnosticsStream.listen((d) {
        _diagnostics = d;
        notifyListeners();
      });
    } else if (_adapter is SimulatorDroneAdapter) {
      (_adapter as SimulatorDroneAdapter)
          .setRthTargetAltitude(_settings.autoRthAltitudeMeters);
    }

    final ok = await _adapter.connect();
    if (_disposed) return ok;
    if (ok) {
      _startControlLoop();
    }
    _safeNotify();
    return ok;
  }

  Future<bool> reconnect() async {
    await disconnect();
    _latestVideoFrame = null;
    return connect();
  }

  Future<void> clearLearnedDefault() async {
    if (_adapter is L900UdpAdapter) {
      await (_adapter as L900UdpAdapter).clearLearnedDefault();
      notifyListeners();
    } else {
      await _storage.clearLearnedEndpoint();
    }
  }

  Future<void> disconnect() async {
    _controlLoopTimer?.cancel();
    _rthCountdownTimer?.cancel();
    _followMeTimer?.cancel();
    _recordingTimer?.cancel();
    _autoRthCountdownSec = 0;

    if (_isRecordingLocal) {
      await _finalizeRecording();
    }
    await _saveFlightLogIfNeeded();
    await _adapter.disconnect();
    notifyListeners();
  }

  void _onAdapterEvent(DroneEventMessage evt) {
    if (!_eventController.isClosed) {
      _eventController.add(evt);
    }
    if (evt.code == 'rc_photo') {
      unawaited(_capturePhotoLocal(sendToDrone: false));
    } else if (evt.code == 'rc_rec_start' && !_isRecordingLocal) {
      unawaited(toggleRecording(sendToDrone: false));
    } else if (evt.code == 'rc_rec_stop' && _isRecordingLocal) {
      unawaited(toggleRecording(sendToDrone: false));
    }
  }

  void _onVideoFrame(Uint8List frame) {
    _latestVideoFrame = frame;
    if (_isRecordingLocal &&
        _activeRecordingDir != null &&
        _recordedFrameCount < 3600) {
      final now = DateTime.now();
      if (_lastSavedClipFrameAt == null ||
          now.difference(_lastSavedClipFrameAt!).inMilliseconds >= 40) {
        _lastSavedClipFrameAt = now;
        _recordedFrameCount++;
        final seq = _recordedFrameCount.toString().padLeft(6, '0');
        final file = File('$_activeRecordingDir/frame_$seq.jpg');
        unawaited(file.writeAsBytes(frame).catchError((_) => file));
      }
    }
    notifyListeners();
  }

  void _startControlLoop() {
    _controlLoopTimer?.cancel();
    _controlLoopTimer = Timer.periodic(
      L900ProtocolConfig.controlLoopInterval, // 20 Hz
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
  Future<void> setGpsMode(bool enabled) => _adapter.setGpsMode(enabled);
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

  // Câmera & Álbum (gravação real de quadros da câmera em disco)
  Future<void> capturePhoto() => _capturePhotoLocal(sendToDrone: true);

  Future<void> _capturePhotoLocal({required bool sendToDrone}) async {
    if (sendToDrone) {
      await _adapter.capturePhoto();
    }
    final id = DateTime.now().millisecondsSinceEpoch.toString();

    Uint8List? bytesToSave = _latestVideoFrame;
    if (bytesToSave == null &&
        _connectionMode == DroneConnectionMode.simulator) {
      try {
        final data = await rootBundle.load('assets/images/sim_aerial_scene.jpg');
        bytesToSave = data.buffer.asUint8List();
      } catch (_) {}
    }

    String? savedPath;
    if (bytesToSave != null && bytesToSave.isNotEmpty) {
      savedPath = await _storage.savePhotoBytes(id, bytesToSave);
    }

    final item = CapturedMediaItem(
      id: id,
      title: 'L900_IMG_${_mediaItems.length + 1}.JPG',
      type: MediaType.photo,
      createdAt: DateTime.now(),
      resolution: _settings.hdVideoDefinition ? '4K' : '1080p',
      filePath: savedPath,
    );
    _mediaItems.insert(0, item);
    await _storage.saveMedia(_mediaItems);
    notifyListeners();
  }

  Future<void> toggleRecording({bool sendToDrone = true}) async {
    final starting = !_isRecordingLocal;
    if (sendToDrone) {
      await _adapter.toggleVideoRecording(starting);
    }

    if (starting) {
      final id = DateTime.now().millisecondsSinceEpoch.toString();
      _activeRecordingId = id;
      _activeRecordingDir = await _storage.createRecordingDirectory(id);
      _recordedFrameCount = 0;
      _lastSavedClipFrameAt = null;
      _recordingStartedAt = DateTime.now();
      _activeRecordingSeconds = 0;
      _isRecordingLocal = true;

      if (_latestVideoFrame != null && _activeRecordingDir != null) {
        _recordedFrameCount = 1;
        final firstFile = File('$_activeRecordingDir/frame_000001.jpg');
        unawaited(firstFile
            .writeAsBytes(_latestVideoFrame!)
            .catchError((_) => firstFile));
      } else if (_connectionMode == DroneConnectionMode.simulator &&
          _activeRecordingDir != null) {
        try {
          final data =
              await rootBundle.load('assets/images/sim_aerial_scene.jpg');
          _recordedFrameCount = 1;
          final firstFile = File('$_activeRecordingDir/frame_000001.jpg');
          await firstFile.writeAsBytes(data.buffer.asUint8List());
        } catch (_) {}
      }

      _recordingTimer?.cancel();
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_isRecordingLocal || _recordingStartedAt == null) return;
        _activeRecordingSeconds =
            DateTime.now().difference(_recordingStartedAt!).inSeconds;
        notifyListeners();
      });
    } else {
      await _finalizeRecording();
    }
    notifyListeners();
  }

  Future<void> _finalizeRecording() async {
    _recordingTimer?.cancel();
    _recordingTimer = null;
    final dur = _recordingStartedAt != null
        ? DateTime.now().difference(_recordingStartedAt!).inSeconds.clamp(1, 36000)
        : 1;
    final id =
        _activeRecordingId ?? DateTime.now().millisecondsSinceEpoch.toString();
    final item = CapturedMediaItem(
      id: id,
      title: 'L900_VID_${_mediaItems.length + 1}.CLIP',
      type: MediaType.video,
      createdAt: DateTime.now(),
      durationSeconds: dur,
      resolution: _settings.hdVideoDefinition ? '1080p 60' : '720p 30',
      filePath: _activeRecordingDir,
      frameCount: _recordedFrameCount,
    );
    _isRecordingLocal = false;
    _recordingStartedAt = null;
    _activeRecordingSeconds = 0;
    _activeRecordingDir = null;
    _activeRecordingId = null;
    _recordedFrameCount = 0;

    _mediaItems.insert(0, item);
    await _storage.saveMedia(_mediaItems);
  }

  Future<void> toggleMediaFavorite(String id) async {
    _mediaItems = _mediaItems
        .map((m) => m.id == id ? m.copyWith(isFavorite: !m.isFavorite) : m)
        .toList();
    await _storage.saveMedia(_mediaItems);
    notifyListeners();
  }

  Future<void> deleteMedia(String id) async {
    final idx = _mediaItems.indexWhere((m) => m.id == id);
    if (idx != -1) {
      await _storage.deleteMediaFiles(_mediaItems[idx]);
      _mediaItems.removeAt(idx);
      await _storage.saveMedia(_mediaItems);
      notifyListeners();
    }
  }

  Future<void> setGimbalTilt(double deg) => _adapter.setGimbalTilt(deg);
  Future<void> switchCamera(bool downward) => _adapter.switchCamera(downward);

  void updateSettings(FlightSettings next) {
    _settings = next;
    if (_adapter is SimulatorDroneAdapter) {
      (_adapter as SimulatorDroneAdapter)
          .setRthTargetAltitude(next.autoRthAltitudeMeters);
    } else if (_adapter is L900UdpAdapter) {
      (_adapter as L900UdpAdapter).updateHdPreference(next.hdVideoDefinition);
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
    _disposed = true;
    _controlLoopTimer?.cancel();
    _rthCountdownTimer?.cancel();
    _followMeTimer?.cancel();
    _recordingTimer?.cancel();
    _telemetrySub?.cancel();
    _videoSub?.cancel();
    _eventSub?.cancel();
    _diagSub?.cancel();
    _eventController.close();
    _adapter.dispose();
    super.dispose();
  }
}

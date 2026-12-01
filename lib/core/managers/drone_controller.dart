import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import '../models/drone_telemetry.dart';
import '../models/flight_log.dart';
import '../models/flight_record.dart';
import '../models/flight_settings.dart';
import '../models/geo_zone.dart';
import '../models/waypoint_model.dart';
import '../protocol/drone_protocol_adapter.dart';
import '../protocol/l900_protocol_config.dart';
import '../protocol/l900_udp_adapter.dart';
import '../protocol/simulator_drone_adapter.dart';
import 'flight_alert_manager.dart';
import 'follow_activity_log.dart';
import 'flight_replay_video_exporter.dart';
import 'flight_safety_monitor.dart';
import 'geo_zone_service.dart';
import 'offline_map_cache_manager.dart';
import 'smart_battery_rth_manager.dart';
import 'storage_manager.dart';
import 'visual_body_tracker.dart';

class DroneController extends ChangeNotifier with WidgetsBindingObserver {
  final SmartBatteryRTHManager _batteryManager = SmartBatteryRTHManager();
  final StorageManager _storage = StorageManager();
  final FlightAlertManager _alertManager = FlightAlertManager.instance;
  final FlightSafetyMonitor _safetyMonitor = FlightSafetyMonitor();
  final FollowActivityLog _followLog = FollowActivityLog();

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

  /// Último instante em que o piloto encostou de fato nos sticks. Usado para
  /// soltar o trim e zerar qualquer resíduo do Follow Me quando os dedos saem
  /// da tela — sem isso o drone podia "ir sozinho para a frente" no ar.
  DateTime? _lastStickTouchAt;
  static const Duration _stickHoldFor = Duration(milliseconds: 400);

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

  // Follow Me / Detecção e Rastreamento Visual de Corpos
  bool _visualFollowActive = false;
  final VisualBodyTracker _bodyTracker = VisualBodyTracker();
  bool _bodyDetectionEnabled = true;
  bool _visualTrackingRunning = false;
  VisualTrackMode _visualTrackMode = VisualTrackMode.followStraight;
  double _visualFollowDistanceMeters = 5.0;
  double _visualOrbitDistanceMeters = 6.0;
  double _visualOrbitSpeedMs = 3.0;
  bool _visualOrbitClockwise = true;
  VisualTrackGuidance _visualGuidance = const VisualTrackGuidance();
  bool _isDetectingBodies = false;
  DateTime? _lastBodyDetectAt;
  Timer? _visualSimTimer;

  // Waypoints
  final List<WaypointItem> _waypoints = [];
  int? _selectedWaypointIndex;

  // Álbum, Logs & Gravação Contínua de Telemetria (JSON único por sessão)
  List<FlightLogEntry> _flightLogs = [];
  List<FlightRecordSummary> _flightRecords = [];
  List<CapturedMediaItem> _mediaItems = [];
  Future<void>? _storageInitFuture;
  Future<void> _frameWriteChain = Future.value();
  LatLng? _lastKnownDroneLatLng;
  LatLng? _userLocation;
  bool _locationPermissionGranted = false;
  bool _disposed = false;
  DateTime? _flightStartTime;

  Timer? _flightSampleTimer;
  String? _activeFlightId;
  DateTime? _activeFlightStartedAt;
  final List<FlightSample> _activeFlightSamples = [];
  bool _flightHasRealData = false;
  double _recMaxAlt = 0;
  double _recMaxDist = 0;
  double _recMaxSpeed = 0;
  double _recMinBat = 100;
  int _recMaxSats = 0;
  int _recMinSats = 999;
  double _recMaxWind = 0;
  double _recWindSum = 0;
  int _recGpsSamples = 0;
  double _recHomeLat = 0;
  double _recHomeLng = 0;
  FlightAlert? _lastAlert;
  double _lastEstimatedWindMs = 0.0;
  String? _activeFlightPath;
  bool _isFinalizingFlightRecord = false;
  int _flushCounter = 0;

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
  Stream<FlightAlert> get alertStream => _alertManager.stream;
  FlightAlert? get lastAlert => _lastAlert;
  bool get insideRestrictedZone => _safetyMonitor.insideZone;
  GeoZone? get activeZone => _safetyMonitor.activeZone;
  bool get rthPromptActive => _safetyMonitor.rthPromptActive;
  FlightAlert? get rthPromptAlert => _safetyMonitor.rthPromptAlert;
  double get estimatedWindMs => _lastEstimatedWindMs;
  GeoZoneService get geoZoneService => GeoZoneService.instance;
  /// `true` enquanto o piloto está segurando algum stick (janela de 400 ms
  /// após o último toque). Fora disso o trim NÃO é enviado ao drone.
  bool get pilotoNosSticks {
    final at = _lastStickTouchAt;
    if (at == null) return false;
    return DateTime.now().difference(at) < _stickHoldFor;
  }

  FollowActivityLog get followLog => _followLog;
  FollowLogEntry? get followCurrent => _followLog.current;
  String get followStatusText => _followLog.headline;
  bool get isRecordingActive => _isRecordingLocal || _telemetry.isRecording;
  int get activeRecordingSeconds => _activeRecordingSeconds;
  bool get visualFollowActive => _visualFollowActive;
  bool get bodyDetectionEnabled => _bodyDetectionEnabled;
  List<DetectedBody> get detectedBodies => _bodyTracker.tracks;
  int? get lockedBodyId => _bodyTracker.lockedTargetId;
  DetectedBody? get lockedBody => _bodyTracker.lockedTarget;
  bool get visualTrackingRunning => _visualTrackingRunning;
  VisualTrackMode get visualTrackMode => _visualTrackMode;
  double get visualFollowDistanceMeters => _visualFollowDistanceMeters;
  double get visualOrbitDistanceMeters => _visualOrbitDistanceMeters;
  double get visualOrbitSpeedMs => _visualOrbitSpeedMs;
  bool get visualOrbitClockwise => _visualOrbitClockwise;
  VisualTrackGuidance get visualGuidance => _visualGuidance;
  List<WaypointItem> get waypoints => List.unmodifiable(_waypoints);
  int? get selectedWaypointIndex => _selectedWaypointIndex;
  List<FlightLogEntry> get flightLogs => List.unmodifiable(_flightLogs);
  List<FlightRecordSummary> get flightRecords => List.unmodifiable(_flightRecords);
  bool get isRecordingFlightRecord => _activeFlightId != null && _flightHasRealData;
  int get activeFlightSampleCount => _activeFlightSamples.length;
  List<CapturedMediaItem> get mediaItems => List.unmodifiable(_mediaItems);
  LatLng? get lastKnownDroneLatLng => _lastKnownDroneLatLng;
  LatLng? get userLocation => _userLocation;
  bool get locationPermissionGranted => _locationPermissionGranted;

  DroneController({Directory? overrideStorageDirForTest}) {
    if (overrideStorageDirForTest != null) {
      _storage.setOverrideDocsDirForTest(overrideStorageDirForTest);
    }
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
    _storageInitFuture = _initStorage();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      // App foi para segundo plano (notificação, troca de tela, bloqueio):
      // solta os comandos que estavam na tela, senão o drone continua
      // recebendo o último stick/trim e se desloca sozinho.
      releaseManualControl();
      unawaited(persistStateForLifecycle());
    }
  }

  /// Zera sticks e resíduos de automação no rádio: par no ar imediato.
  /// Chamado quando o app/HUD perde o foco e também no botão PARAR.
  void releaseManualControl({bool force = false}) {
    _lastStickTouchAt = null;
    final manualNeutral = _rawStickInput.throttle.abs() < 0.02 &&
        _rawStickInput.yaw.abs() < 0.02 &&
        _rawStickInput.pitch.abs() < 0.02 &&
        _rawStickInput.roll.abs() < 0.02;
    if (!force && !_visualTrackingRunning && manualNeutral) return;
    _rawStickInput = const ControlInput();
    _visualGuidance = const VisualTrackGuidance();
    _adapter.sendControl(const ControlInput());
    _safeNotify();
  }

  Future<void> persistStateForLifecycle() async {
    try {
      await _frameWriteChain;
      if (_isRecordingLocal && _activeRecordingId != null) {
        _syncActiveRecordingEntry();
      }
      if (_activeFlightId != null && _activeFlightSamples.isNotEmpty) {
        await _flushActiveFlightRecord(endReason: 'recording_active');
      }
      await _storage.saveMedia(_mediaItems);
      await _storage.saveSettings(_settings);
      await _storage.saveBodyDetectionEnabled(_bodyDetectionEnabled);
    } catch (_) {}
  }

  Future<void> refreshMediaAlbum() async {
    await (_storageInitFuture ?? Future.value());
    try {
      final loaded = await _storage.loadMedia();
      if (_disposed) return;
      _mediaItems = _mergeMediaLists(_mediaItems, loaded);
      _safeNotify();
    } catch (_) {}
  }

  List<CapturedMediaItem> _mergeMediaLists(
    List<CapturedMediaItem> primary,
    List<CapturedMediaItem> secondary,
  ) {
    final map = <String, CapturedMediaItem>{};
    final order = <String>[];
    for (final m in primary) {
      map[m.id] = m;
      order.add(m.id);
    }
    for (final m in secondary) {
      if (!map.containsKey(m.id)) {
        map[m.id] = m;
        order.add(m.id);
      } else {
        final cur = map[m.id]!;
        map[m.id] = cur.copyWith(
          isFavorite: cur.isFavorite || m.isFavorite,
          filePath: (cur.filePath != null && cur.filePath!.isNotEmpty)
              ? cur.filePath
              : m.filePath,
          durationSeconds: m.durationSeconds > cur.durationSeconds
              ? m.durationSeconds
              : cur.durationSeconds,
          frameCount: m.frameCount > cur.frameCount ? m.frameCount : cur.frameCount,
        );
      }
    }
    return order.map((id) => map[id]!).toList();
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
    unawaited(OfflineMapCacheManager.instance.ensureInitialized());
    try {
      _flightLogs = await _storage.loadFlightLogs();
    } catch (_) {}
    try {
      _flightRecords = await _storage.loadFlightRecords();
    } catch (_) {}
    try {
      final loadedMedia = await _storage.loadMedia();
      if (!_disposed) {
        _mediaItems = _mergeMediaLists(_mediaItems, loadedMedia);
      }
    } catch (_) {}
    try {
      final loadedSettings = await _storage.loadSettings();
      if (!_disposed) {
        _settings = loadedSettings;
      }
    } catch (_) {}
    try {
      final bodyDetect = await _storage.loadBodyDetectionEnabled();
      if (!_disposed) {
        _bodyDetectionEnabled = bodyDetect;
      }
    } catch (_) {}
    try {
      final lastLoc = await _storage.loadLastKnownDroneLocation();
      if (!_disposed && lastLoc != null) {
        _lastKnownDroneLatLng = LatLng(lastLoc[0], lastLoc[1]);
      }
    } catch (_) {}
    if (_disposed) return;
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
    _safetyMonitor.reset();
    _lastAlert = null;
    _latestVideoFrame = null;
    _diagnostics = const L900LinkDiagnostics();
    _bodyTracker.resetAll();
    _visualTrackingRunning = false;
    _visualFollowActive = false;
    _visualGuidance = const VisualTrackGuidance();
    _followLog.clear();
    OfflineMapCacheManager.instance.setDroneWifiOfflineHint(false);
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
    unawaited(OfflineMapCacheManager.instance.ensureInitialized());

    _telemetrySub = _adapter.telemetryStream.listen(_onTelemetry);
    _videoSub = _adapter.videoFrameStream.listen(_onVideoFrame);
    _eventSub = _adapter.eventStream.listen(_onAdapterEvent);

    if (_adapter is L900UdpAdapter) {
      final udp = _adapter as L900UdpAdapter;
      udp.updateHdPreference(_settings.hdVideoDefinition);
      _diagSub = udp.diagnosticsStream.listen((d) {
        final wasDisconnected = _diagnostics.wifiDisconnected;
        _diagnostics = d;
        if (d.wifiDisconnected && !wasDisconnected) {
          unawaited(_autoEndOnWifiDisconnect());
        }
        _safeNotify();
      });
    } else if (_adapter is SimulatorDroneAdapter) {
      (_adapter as SimulatorDroneAdapter)
          .setRthTargetAltitude(_settings.autoRthAltitudeMeters);
    }

    final ok = await _adapter.connect();
    if (_disposed) return ok;
    if (ok) {
      OfflineMapCacheManager.instance.setDroneWifiOfflineHint(
        _connectionMode == DroneConnectionMode.wifiL900,
      );
      _startControlLoop();
      _startFlightRecordSession();
      _syncSimulatorBodyLoop();
    }
    _safeNotify();
    return ok;
  }

  Future<void> _autoEndOnWifiDisconnect() async {
    _controlLoopTimer?.cancel();
    _rthCountdownTimer?.cancel();
    _followMeTimer?.cancel();
    _visualSimTimer?.cancel();
    _visualTrackingRunning = false;
    _visualFollowActive = false;
    OfflineMapCacheManager.instance.setDroneWifiOfflineHint(false);
    if (_isRecordingLocal) {
      await _finalizeRecording();
    }
    await _saveFlightLogIfNeeded();
    await _finalizeFlightRecord(endReason: 'wifi_disconnected');
    _safeNotify();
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
    _visualSimTimer?.cancel();
    _autoRthCountdownSec = 0;
    _visualTrackingRunning = false;
    _visualFollowActive = false;
    _visualGuidance = const VisualTrackGuidance();
    OfflineMapCacheManager.instance.setDroneWifiOfflineHint(false);

    if (_isRecordingLocal) {
      await _finalizeRecording();
    }
    await _saveFlightLogIfNeeded();
    await _finalizeFlightRecord(endReason: 'manual_disconnect');
    await _adapter.disconnect();
    _safeNotify();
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
        final seq = _recordedFrameCount;
        final dirPath = _activeRecordingDir!;
        _frameWriteChain = _frameWriteChain.then(
          (_) => _storage.saveRecordingFrame(dirPath, seq, frame),
        );
      }
    }
    if (_bodyDetectionEnabled &&
        _connectionMode == DroneConnectionMode.wifiL900) {
      unawaited(_runLiveBodyDetection(frame));
    }
    notifyListeners();
  }

  Future<void> _runLiveBodyDetection(Uint8List frame) async {
    if (_isDetectingBodies || _disposed) return;
    final now = DateTime.now();
    if (_lastBodyDetectAt != null &&
        now.difference(_lastBodyDetectAt!).inMilliseconds < 110) {
      return;
    }
    _isDetectingBodies = true;
    _lastBodyDetectAt = now;
    try {
      final boxes = await _bodyTracker.detectFromJpeg(frame);
      if (_disposed || !_bodyDetectionEnabled) return;
      _bodyTracker.updateDetections(boxes, DateTime.now());
      _safeNotify();
    } finally {
      _isDetectingBodies = false;
    }
  }

  void _stepSimulatorBodiesOnce() {
    if (_disposed || !_bodyDetectionEnabled) return;
    final now = DateTime.now();
    final activeCmd =
        _visualTrackingRunning ? _visualGuidance.command : _rawStickInput;
    final raw = _bodyTracker.stepSimulatedBodies(
      droneCmd: activeCmd,
      now: now,
    );
    _bodyTracker.updateDetections(raw, now);
    _safeNotify();
  }

  void _syncSimulatorBodyLoop() {
    _visualSimTimer?.cancel();
    if (_connectionMode != DroneConnectionMode.simulator ||
        !_bodyDetectionEnabled) {
      return;
    }
    _stepSimulatorBodiesOnce();
    _visualSimTimer = Timer.periodic(
      const Duration(milliseconds: 120),
      (_) => _stepSimulatorBodiesOnce(),
    );
  }

  void _startControlLoop() {
    _controlLoopTimer?.cancel();
    _controlLoopTimer = Timer.periodic(
      L900ProtocolConfig.controlLoopInterval, // 20 Hz
      (_) {
        final mult = _settings.speedMultiplier;
        final pilotOverride = _rawStickInput.throttle.abs() > 0.14 ||
            _rawStickInput.yaw.abs() > 0.14 ||
            _rawStickInput.pitch.abs() > 0.14 ||
            _rawStickInput.roll.abs() > 0.14;

        if (_visualTrackingRunning && pilotOverride) {
          _recordFollowActivity(
            guidance: _visualGuidance,
            targetDist: _visualTrackMode == VisualTrackMode.orbit
                ? _visualOrbitDistanceMeters
                : _visualFollowDistanceMeters,
            orbit: _visualTrackMode == VisualTrackMode.orbit,
            pilotOverride: true,
          );
        }
        if (_visualTrackingRunning && !pilotOverride) {
          final targetDist = _visualTrackMode == VisualTrackMode.orbit
              ? _visualOrbitDistanceMeters
              : _visualFollowDistanceMeters;
          final guidance = _bodyTracker.computeGuidance(
            mode: _visualTrackMode,
            targetDistanceMeters: targetDist,
            orbitSpeedMs: _visualOrbitSpeedMs,
            orbitClockwise: _visualOrbitClockwise,
            now: DateTime.now(),
          );
          _visualGuidance = guidance;
          _recordFollowActivity(
            guidance: guidance,
            targetDist: targetDist,
            orbit: _visualTrackMode == VisualTrackMode.orbit,
            pilotOverride: false,
          );
          final g = guidance.command;
          final autoMult = math.max(0.85, mult);
          final adjusted = ControlInput(
            throttle: (g.throttle * autoMult).clamp(-1.0, 1.0),
            yaw: (g.yaw * autoMult).clamp(-1.0, 1.0),
            pitch: (g.pitch * autoMult + _settings.pitchTrim).clamp(-1.0, 1.0),
            roll: (g.roll * autoMult + _settings.rollTrim).clamp(-1.0, 1.0),
            headless: _telemetry.headlessMode,
          );
          _adapter.sendControl(adjusted);
          _safeNotify();
          return;
        }

        // Não sobrescreve comandos autônomos do adapter (GPS Follow / Órbita / Waypoint)
        final adapterAutonomous =
            _telemetry.flightState == DroneFlightState.followMeActive ||
            _telemetry.flightState == DroneFlightState.orbitActive ||
            _telemetry.flightState == DroneFlightState.waypointsActive;
        if (adapterAutonomous && !pilotOverride) {
          return;
        }

        // Comando manual: o trim só entra enquanto o piloto está de fato nos
        // sticks. Antes o pitchTrim era somado em TODO tick de 20 Hz, então um
        // trim de 0,12 fazia o drone andar sozinho para frente no ar (e o
        // piloto via "o drone foi sozinho" sem tocar em nada).
        final holdTrim = _settings.applyTrimAlways || pilotoNosSticks;
        final trimPitch = holdTrim ? _settings.pitchTrim : 0.0;
        final trimRoll = holdTrim ? _settings.rollTrim : 0.0;
        final adjusted = ControlInput(
          throttle: _rawStickInput.throttle * mult,
          yaw: _rawStickInput.yaw * mult * _settings.yawExpo,
          pitch: (_rawStickInput.pitch * mult + trimPitch).clamp(-1.0, 1.0),
          roll: (_rawStickInput.roll * mult + trimRoll).clamp(-1.0, 1.0),
          headless: _telemetry.headlessMode,
        );
        _adapter.sendControl(adjusted);
      },
    );
  }

  /// Registra no log o que o Follow Me está fazendo e avisa o piloto (banner +
  /// som curto) quando a AÇÃO muda — ré, seguindo, girando, freando etc.
  void _recordFollowActivity({
    required VisualTrackGuidance guidance,
    required double targetDist,
    required bool orbit,
    required bool pilotOverride,
  }) {
    final added = _followLog.record(
      guidance: guidance,
      targetDistanceMeters: targetDist,
      now: DateTime.now(),
      pilotOverride: pilotOverride,
      orbit: orbit,
      running: _visualTrackingRunning,
      simulator: _connectionMode == DroneConnectionMode.simulator,
    );
    if (!added) return;
    final entry = _followLog.current;
    if (entry == null) return;
    final critical = entry.kind == FollowActionKind.backingUp ||
        entry.kind == FollowActionKind.braking;
    if (!_eventController.isClosed) {
      _eventController.add(
        DroneEventMessage(
          code: 'follow_${entry.kind.name}',
          title: entry.kind.label,
          detail: entry.message,
          severity: critical
              ? DroneEventSeverity.warning
              : DroneEventSeverity.info,
        ),
      );
    }
    unawaited(
      _alertManager.emit(
        FlightAlert(
          id: 'follow_${entry.kind.name}_${entry.at.millisecondsSinceEpoch}',
          kind: FlightAlertKind.confirmation,
          severity: critical
              ? FlightAlertSeverity.caution
              : FlightAlertSeverity.info,
          title: 'Follow Me: ${entry.kind.label}',
          detail: entry.message,
          emittedAt: entry.at,
        ),
        // Só notificação do sistema nos eventos de segurança (ré/freio); os
        // demais ficam no banner e no log para não virar festival de beeps.
        systemNotification: critical,
      ),
    );
    _safeNotify();
  }

  void updateStickInput(ControlInput input) {
    _rawStickInput = input;
    if (input.throttle.abs() > 0.02 ||
        input.yaw.abs() > 0.02 ||
        input.pitch.abs() > 0.02 ||
        input.roll.abs() > 0.02) {
      _lastStickTouchAt = DateTime.now();
    }
  }

  Future<void> recordTelemetrySnapshotForTest(DroneTelemetry t) async {
    await (_storageInitFuture ?? Future.value());
    if (_activeFlightId == null) {
      _startFlightRecordSession();
      _flightSampleTimer?.cancel();
    }
    _flightHasRealData = true;
    _onTelemetry(t);
    _captureFlightSample();
    await _flushActiveFlightRecord(endReason: 'recording_active');
  }

  void _onTelemetry(DroneTelemetry t) {
    _telemetry = t;
    _lastKnownDroneLatLng = LatLng(t.latitude, t.longitude);

    if (t.isConnected &&
        (_connectionMode == DroneConnectionMode.simulator ||
            _diagnostics.rawTelemetryPackets > 0 ||
            _diagnostics.decodedFrames > 0 ||
            t.isMotorsArmed ||
            t.satellites > 0 ||
            t.altitudeMeters.abs() > 0.05 ||
            t.telemetryProtocolName.isNotEmpty)) {
      _flightHasRealData = true;
    }

    if (t.isMotorsArmed) {
      _flightStartTime ??= DateTime.now();
      if (t.altitudeMeters > _flightMaxAlt) _flightMaxAlt = t.altitudeMeters;
      if (t.distanceToHomeMeters > _flightMaxDist) {
        _flightMaxDist = t.distanceToHomeMeters;
      }
    } else if (_flightStartTime != null) {
      _saveFlightLogIfNeeded();
      if (_activeFlightId != null && _activeFlightSamples.isNotEmpty) {
        unawaited(_flushActiveFlightRecord(endReason: 'recording_active'));
      }
      _autoRthTriggeredThisFlight = false;
      _rthCancelledByPilot = false;
    }

    _batterySnapshot = _batteryManager.evaluate(
      telemetry: t,
      settings: _settings,
    );

    unawaited(_runSafetyMonitor(t));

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

  /// Roda o monitor de zonas GEO/vento/bateria e emite avisos sonoros.
  /// Nunca aciona RTH automaticamente: apenas pede confirmação ao piloto.
  Future<void> _runSafetyMonitor(DroneTelemetry t) async {
    try {
      final zones = GeoZoneService.instance;
      await zones.ensureLoaded();
      final hasCoords = t.latitude.abs() > 0.0001 || t.longitude.abs() > 0.0001;
      GeoZone? containing;
      GeoZone? nearest;
      double? signedNearest;
      if (hasCoords) {
        containing = zones.zoneContaining(t.latitude, t.longitude);
        nearest = zones.nearestRestrictedZone(t.latitude, t.longitude);
        signedNearest = zones.signedDistanceToNearestZone(t.latitude, t.longitude);
      }
      if (_disposed) return;
      final eval = _safetyMonitor.evaluate(
        telemetry: t,
        settings: _settings,
        battery: _batterySnapshot,
        zoneContaining: containing,
        signedDistanceToZone: signedNearest,
        nearestZone: nearest,
        signedDistanceToNearest: signedNearest,
        isBraking: _visualGuidance.isBraking,
      );
      _lastEstimatedWindMs = eval.estimatedWindMs;
      if (eval.activeZone?.id != _activeAlertZoneId) {
        _activeAlertZoneId = eval.activeZone?.id;
      }
      for (final alert in eval.newAlerts) {
        _lastAlert = alert;
        unawaited(_alertManager.emit(alert));
        if (!_eventController.isClosed) {
          _eventController.add(
            DroneEventMessage(
              code: 'alert_${alert.kind.name}',
              title: alert.title,
              detail: alert.detail,
              severity: alert.severity == FlightAlertSeverity.critical
                  ? DroneEventSeverity.error
                  : (alert.severity == FlightAlertSeverity.info
                      ? DroneEventSeverity.info
                      : DroneEventSeverity.warning),
            ),
          );
        }
      }
      if (eval.newAlerts.isNotEmpty) _safeNotify();
    } catch (_) {}
  }

  String? _activeAlertZoneId;

  /// Piloto confirmou o aviso: agora sim o RTH é disparado por ação humana.
  void confirmRthFromAlert() {
    _safetyMonitor.clearRthPrompt();
    _rthCancelledByPilot = false;
    _autoRthCountdownSec = 0;
    _rthCountdownTimer?.cancel();
    triggerRth();
    _safeNotify();
  }

  /// Piloto dispensou o aviso de retorno (continua voando por decisão dele).
  void dismissRthPrompt() {
    _safetyMonitor.dismissRthPrompt();
    _safeNotify();
  }

  void _startFlightRecordSession() {
    _flightSampleTimer?.cancel();
    final now = DateTime.now();
    _activeFlightId = now.millisecondsSinceEpoch.toString();
    _activeFlightStartedAt = now;
    _activeFlightSamples.clear();
    _flightHasRealData = _connectionMode == DroneConnectionMode.simulator;
    _recMaxAlt = 0;
    _recMaxDist = 0;
    _recMaxSpeed = 0;
    _recMinBat = 100;
    _recMaxSats = 0;
    _recMinSats = 999;
    _recMaxWind = 0;
    _recWindSum = 0;
    _recGpsSamples = 0;
    _recHomeLat = _telemetry.homeLatitude;
    _recHomeLng = _telemetry.homeLongitude;
    _activeFlightPath = null;
    _isFinalizingFlightRecord = false;
    _flushCounter = 0;

    // Captura contínua em 4 Hz (a cada 250 ms) gravada em um único JSON por voo
    _flightSampleTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _captureFlightSample(),
    );
  }

  void _captureFlightSample() {
    if (_disposed || _activeFlightId == null || _activeFlightStartedAt == null) {
      return;
    }
    final t = _telemetry;
    if (!t.isConnected) return;
    if (!_flightHasRealData &&
        _connectionMode != DroneConnectionMode.simulator &&
        _diagnostics.rawTelemetryPackets == 0 &&
        _diagnostics.decodedFrames == 0 &&
        !t.isMotorsArmed &&
        t.satellites == 0 &&
        t.altitudeMeters.abs() <= 0.05) {
      return;
    }
    _flightHasRealData = true;
    if (_activeFlightSamples.length >= 28800) return;

    final elapsedMs = DateTime.now()
        .difference(_activeFlightStartedAt!)
        .inMilliseconds;
    final sample = FlightSample.fromTelemetry(t, elapsedMs);
    _activeFlightSamples.add(sample);

    if (sample.altitudeMeters > _recMaxAlt) _recMaxAlt = sample.altitudeMeters;
    if (sample.distanceToHomeMeters > _recMaxDist) {
      _recMaxDist = sample.distanceToHomeMeters;
    }
    if (sample.horizontalSpeedMs > _recMaxSpeed) {
      _recMaxSpeed = sample.horizontalSpeedMs;
    }
    if (sample.batteryPercent > 0 && sample.batteryPercent < _recMinBat) {
      _recMinBat = sample.batteryPercent;
    }
    if (sample.satellites > _recMaxSats) _recMaxSats = sample.satellites;
    if (sample.satellites > 0 && sample.satellites < _recMinSats) {
      _recMinSats = sample.satellites;
    }
    if (sample.windSpeedMs > _recMaxWind) _recMaxWind = sample.windSpeedMs;
    _recWindSum += sample.windSpeedMs;
    if (sample.gpsModeEnabled ||
        (sample.gpsLocationOk && sample.satellites >= 5)) {
      _recGpsSamples++;
    }
    if (t.homeLatitude != 0.0 || t.homeLongitude != 0.0) {
      _recHomeLat = t.homeLatitude;
      _recHomeLng = t.homeLongitude;
    }

    _flushCounter++;
    // Flush inicial rápido (~1s) e depois a cada ~3s (12 amostras @ 4 Hz)
    if (_flushCounter == 4 ||
        (_flushCounter % 12 == 0 && _activeFlightSamples.length >= 4)) {
      unawaited(_flushActiveFlightRecord(endReason: 'recording_active'));
    }
  }

  FlightRecord _buildCurrentFlightRecord(String endReason) {
    final startedAt = _activeFlightStartedAt ?? DateTime.now();
    final endedAt = DateTime.now();
    final durSec = endedAt.difference(startedAt).inSeconds.clamp(1, 86400);
    final last = _activeFlightSamples.isNotEmpty
        ? _activeFlightSamples.last
        : FlightSample.fromTelemetry(_telemetry, durSec * 1000);
    final hh = startedAt.hour.toString().padLeft(2, '0');
    final mm = startedAt.minute.toString().padLeft(2, '0');
    final dd = startedAt.day.toString().padLeft(2, '0');
    final mo = startedAt.month.toString().padLeft(2, '0');
    final modeLabel = _connectionMode == DroneConnectionMode.simulator
        ? 'Simulador L900'
        : 'LYZRC L900 5G';
    final count = _activeFlightSamples.length;
    final avgWind = count > 0 ? _recWindSum / count : 0.0;
    final minSats = _recMinSats == 999 ? 0 : _recMinSats;
    final envMode = (_recGpsSamples > 0 || _recMaxSats >= 6) ? 'GPS' : 'Indoor';
    final summary = FlightRecordSummary(
      id: _activeFlightId ?? startedAt.millisecondsSinceEpoch.toString(),
      title: 'Voo $dd/$mo $hh:$mm',
      startedAt: startedAt,
      endedAt: endedAt,
      durationSeconds: durSec,
      modeName: modeLabel,
      protocolName: _telemetry.telemetryProtocolName.isNotEmpty
          ? _telemetry.telemetryProtocolName
          : _diagnostics.telemetryProtocol,
      endReason: endReason,
      maxAltitudeMeters: _recMaxAlt,
      maxDistanceMeters: _recMaxDist,
      maxSpeedMs: _recMaxSpeed,
      minBatteryPercent: _recMinBat,
      sampleCount: count,
      homeLatitude: _recHomeLat,
      homeLongitude: _recHomeLng,
      lastLatitude: last.latitude,
      lastLongitude: last.longitude,
      maxSatellites: _recMaxSats,
      minSatellites: minSats,
      maxWindMs: double.parse(_recMaxWind.toStringAsFixed(1)),
      avgWindMs: double.parse(avgWind.toStringAsFixed(1)),
      gpsActiveSamples: _recGpsSamples,
      flightEnvironmentMode: envMode,
      filePath: _activeFlightPath,
    );
    return FlightRecord(
      summary: summary,
      samples: List<FlightSample>.from(_activeFlightSamples),
    );
  }

  Future<void> _flushActiveFlightRecord({required String endReason}) async {
    if (_activeFlightId == null || _activeFlightSamples.isEmpty) return;
    final rec = _buildCurrentFlightRecord(endReason);
    final saved = await _storage.saveFlightRecord(rec);
    _activeFlightPath = saved.filePath;
    _flightRecords = await _storage.loadFlightRecords();
    _safeNotify();
  }

  Future<void> _finalizeFlightRecord({required String endReason}) async {
    if (_isFinalizingFlightRecord || _activeFlightId == null) return;
    _isFinalizingFlightRecord = true;
    _flightSampleTimer?.cancel();
    _flightSampleTimer = null;
    try {
      if (_flightHasRealData && _activeFlightSamples.isNotEmpty) {
        // Captura amostra final exata no instante do término
        if (_activeFlightStartedAt != null) {
          final elapsedMs = DateTime.now()
              .difference(_activeFlightStartedAt!)
              .inMilliseconds;
          _activeFlightSamples.add(
            FlightSample.fromTelemetry(_telemetry, elapsedMs),
          );
        }
        await _flushActiveFlightRecord(endReason: endReason);
      }
    } finally {
      _activeFlightId = null;
      _activeFlightStartedAt = null;
      _activeFlightSamples.clear();
      _flightHasRealData = false;
      _activeFlightPath = null;
      _isFinalizingFlightRecord = false;
    }
  }

  Future<FlightRecord?> loadFullFlightRecord(FlightRecordSummary summary) {
    return _storage.loadFlightRecordFull(summary.id, filePath: summary.filePath);
  }

  /// Gera o **vídeo do voo** (mapa com o caminho do drone sendo desenhado) e
  /// salva em Fotos/Galeria. Retorna a mensagem para a tela.
  Future<String> exportFlightVideo(
    FlightRecordSummary summary, {
    void Function(double progress, String stage)? onProgress,
  }) async {
    final record =
        await _storage.loadFlightRecordFull(summary.id, filePath: summary.filePath);
    if (record == null || record.samples.length < 2) {
      return 'Não foi possível abrir a telemetria deste voo para gerar o vídeo.';
    }
    final result = await FlightReplayVideoExporter.render(
      record,
      onProgress: onProgress,
    );
    if (!result.ok || result.bytes == null) {
      return result.message;
    }
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final saved = await _storage.exportVideoBytesToGallery(
      result.bytes!,
      fileName: 'skyfly_voo_${summary.id}_$stamp.gif',
    );
    return saved.message;
  }

  Future<void> deleteFlightRecord(String id) async {
    final idx = _flightRecords.indexWhere((r) => r.id == id);
    if (idx == -1) return;
    await _storage.deleteFlightRecord(_flightRecords[idx]);
    _flightRecords = await _storage.loadFlightRecords();
    _safeNotify();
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
  Future<void> land() async {
    _haltAutonomousTrackingForSafety();
    await _adapter.land();
  }

  Future<void> triggerRth() async {
    _haltAutonomousTrackingForSafety();
    await _adapter.triggerRth();
  }

  Future<void> cancelRth() => _adapter.cancelRth();

  Future<void> emergencyStop() async {
    _haltAutonomousTrackingForSafety();
    await _adapter.emergencyStop();
  }

  void _haltAutonomousTrackingForSafety() {
    _followMeTimer?.cancel();
    if (_visualTrackingRunning || _visualFollowActive) {
      _visualTrackingRunning = false;
      _visualFollowActive = false;
      _visualGuidance = const VisualTrackGuidance();
      _rawStickInput = const ControlInput();
      _adapter.sendControl(const ControlInput());
      _safeNotify();
    }
  }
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
    if (!active && _visualTrackingRunning) {
      unawaited(stopVisualTracking());
    }
    notifyListeners();
  }

  void setBodyDetectionEnabled(bool enabled) {
    _bodyDetectionEnabled = enabled;
    if (!enabled) {
      _visualSimTimer?.cancel();
      if (_visualTrackingRunning) {
        unawaited(stopVisualTracking());
      }
      _bodyTracker.resetAll();
    } else {
      _syncSimulatorBodyLoop();
    }
    unawaited(_storage.saveBodyDetectionEnabled(enabled));
    notifyListeners();
  }

  DetectedBody? lockBodyAtNormalizedPoint(Offset normPos) {
    final locked = _bodyTracker.lockTargetAtNormalizedPoint(normPos);
    notifyListeners();
    return locked;
  }

  void lockBodyById(int id) {
    _bodyTracker.lockTargetById(id);
    notifyListeners();
  }

  void unlockBody() {
    _bodyTracker.unlockTarget();
    if (_visualTrackingRunning) {
      unawaited(stopVisualTracking());
    } else {
      notifyListeners();
    }
  }

  void setVisualTrackMode(VisualTrackMode mode) {
    _visualTrackMode = mode;
    notifyListeners();
  }

  void setVisualFollowDistance(double meters) {
    _visualFollowDistanceMeters = meters.clamp(2.0, 15.0);
    notifyListeners();
  }

  void setVisualOrbitDistance(double meters) {
    _visualOrbitDistanceMeters = meters.clamp(3.0, 15.0);
    notifyListeners();
  }

  void setVisualOrbitSpeed(double ms) {
    _visualOrbitSpeedMs = ms.clamp(1.5, 6.0);
    notifyListeners();
  }

  void setVisualOrbitClockwise(bool cw) {
    _visualOrbitClockwise = cw;
    notifyListeners();
  }

  Future<bool> startVisualTracking() async {
    final target = _bodyTracker.lockedTarget;
    if (target == null) {
      // Em Órbita sem alvo visual selecionado, permite órbita GPS se o drone estiver armado com GPS
      if (_visualTrackMode == VisualTrackMode.orbit &&
          _telemetry.gpsModeEnabled &&
          _telemetry.satellites >= 7) {
        await startOrbit(OrbitConfig(
          centerLat: _telemetry.latitude,
          centerLng: _telemetry.longitude,
          radiusMeters: _visualOrbitDistanceMeters,
          speedMs: _visualOrbitSpeedMs,
          clockwise: _visualOrbitClockwise,
        ));
        _visualTrackingRunning = true;
        _visualFollowActive = true;
        _visualGuidance = VisualTrackGuidance(
          targetVisible: false,
          statusLabel:
              'Órbita GPS ${_visualOrbitDistanceMeters.round()}m ativa',
        );
        notifyListeners();
        return true;
      }
      return false;
    }

    _visualTrackingRunning = true;
    _visualFollowActive = true;
    _visualGuidance = _bodyTracker.computeGuidance(
      mode: _visualTrackMode,
      targetDistanceMeters: _visualTrackMode == VisualTrackMode.orbit
          ? _visualOrbitDistanceMeters
          : _visualFollowDistanceMeters,
      orbitSpeedMs: _visualOrbitSpeedMs,
      orbitClockwise: _visualOrbitClockwise,
      now: DateTime.now(),
    );
    notifyListeners();
    return true;
  }

  Future<void> stopVisualTracking() async {
    _visualTrackingRunning = false;
    _visualFollowActive = false;
    _visualGuidance = const VisualTrackGuidance();
    _rawStickInput = const ControlInput();
    _adapter.sendControl(const ControlInput());
    await _adapter.stopFollowMe();
    await _adapter.stopOrbit();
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

  // Câmera & Álbum (gravação real de quadros da câmera em disco com persistência dupla)
  Future<void> capturePhoto() => _capturePhotoLocal(sendToDrone: true);

  Future<void> _capturePhotoLocal({required bool sendToDrone}) async {
    await (_storageInitFuture ?? Future.value());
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
    _safeNotify();
  }

  void _syncActiveRecordingEntry() {
    final id = _activeRecordingId;
    if (id == null) return;
    final dur = _recordingStartedAt != null
        ? DateTime.now().difference(_recordingStartedAt!).inSeconds.clamp(1, 36000)
        : 1;
    final idx = _mediaItems.indexWhere((m) => m.id == id);
    if (idx >= 0) {
      _mediaItems[idx] = _mediaItems[idx].copyWith(
        durationSeconds: dur,
        filePath: _activeRecordingDir ?? _mediaItems[idx].filePath,
        frameCount: _recordedFrameCount,
      );
    } else {
      _mediaItems.insert(
        0,
        CapturedMediaItem(
          id: id,
          title: 'L900_VID_${_mediaItems.length + 1}.CLIP',
          type: MediaType.video,
          createdAt: _recordingStartedAt ?? DateTime.now(),
          durationSeconds: dur,
          resolution: _settings.hdVideoDefinition ? '1080p 60' : '720p 30',
          filePath: _activeRecordingDir,
          frameCount: _recordedFrameCount,
        ),
      );
    }
  }

  Future<void> toggleRecording({bool sendToDrone = true}) async {
    await (_storageInitFuture ?? Future.value());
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
        final dirPath = _activeRecordingDir!;
        final firstBytes = _latestVideoFrame!;
        _frameWriteChain = _frameWriteChain.then(
          (_) => _storage.saveRecordingFrame(dirPath, 1, firstBytes),
        );
      } else if (_connectionMode == DroneConnectionMode.simulator &&
          _activeRecordingDir != null) {
        try {
          final data =
              await rootBundle.load('assets/images/sim_aerial_scene.jpg');
          _recordedFrameCount = 1;
          final dirPath = _activeRecordingDir!;
          await _storage.saveRecordingFrame(
            dirPath,
            1,
            data.buffer.asUint8List(),
          );
        } catch (_) {}
      }

      // Registra imediatamente no álbum e persiste para proteger contra encerramento brusco
      _syncActiveRecordingEntry();
      await _storage.saveMedia(_mediaItems);

      _recordingTimer?.cancel();
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_isRecordingLocal || _recordingStartedAt == null) return;
        _activeRecordingSeconds =
            DateTime.now().difference(_recordingStartedAt!).inSeconds;
        if (_activeRecordingSeconds % 3 == 0) {
          _syncActiveRecordingEntry();
          unawaited(_storage.saveMedia(_mediaItems));
        }
        _safeNotify();
      });
    } else {
      await _finalizeRecording();
    }
    _safeNotify();
  }

  Future<void> _finalizeRecording() async {
    _recordingTimer?.cancel();
    _recordingTimer = null;
    try {
      await _frameWriteChain;
    } catch (_) {}
    _syncActiveRecordingEntry();
    _isRecordingLocal = false;
    _recordingStartedAt = null;
    _activeRecordingSeconds = 0;
    _activeRecordingDir = null;
    _activeRecordingId = null;
    _recordedFrameCount = 0;
    await _storage.saveMedia(_mediaItems);
  }

  Future<void> toggleMediaFavorite(String id) async {
    await (_storageInitFuture ?? Future.value());
    _mediaItems = _mediaItems
        .map((m) => m.id == id ? m.copyWith(isFavorite: !m.isFavorite) : m)
        .toList();
    await _storage.saveMedia(_mediaItems);
    _safeNotify();
  }

  /// Exporta a mídia para o app Fotos (iOS) / Galeria (Android).
  Future<GalleryExportResult> saveMediaToGallery(String id) async {
    await (_storageInitFuture ?? Future.value());
    final item = _mediaItems.where((m) => m.id == id).firstOrNull;
    if (item == null) {
      return const GalleryExportResult(
        ok: false,
        message: 'Mídia não encontrada no álbum.',
      );
    }
    return _storage.exportMediaToGallery(item);
  }

  Future<void> deleteMedia(String id) async {
    await (_storageInitFuture ?? Future.value());
    final idx = _mediaItems.indexWhere((m) => m.id == id);
    if (idx != -1) {
      await _storage.deleteMediaFiles(_mediaItems[idx]);
      _mediaItems.removeAt(idx);
      await _storage.saveMedia(_mediaItems);
      _safeNotify();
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
    unawaited(_storage.saveSettings(next));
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
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _controlLoopTimer?.cancel();
    _rthCountdownTimer?.cancel();
    _followMeTimer?.cancel();
    _recordingTimer?.cancel();
    _flightSampleTimer?.cancel();
    _visualSimTimer?.cancel();
    _telemetrySub?.cancel();
    _videoSub?.cancel();
    _eventSub?.cancel();
    _diagSub?.cancel();
    _eventController.close();
    _adapter.dispose();
    super.dispose();
  }
}

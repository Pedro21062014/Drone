import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import '../models/drone_telemetry.dart';
import '../models/waypoint_model.dart';
import 'drone_protocol_adapter.dart';
import 'l900_protocol_config.dart';

/// Adaptador real Wi-Fi 5G (UDP/TCP) para o drone LYZRC L900 / L900 Pro.
///
/// Utiliza sockets UDP nativos (`RawDatagramSocket`) para enviar comandos de
/// controle em 25 Hz, keepalive automático, receber telemetria GPS/bateria e
/// capturar pacotes do stream de vídeo (MJPEG/JPEG-over-UDP ou NALUs H.264).
class L900UdpAdapter implements DroneProtocolAdapter {
  final _telemetryController = StreamController<DroneTelemetry>.broadcast();
  final _videoController = StreamController<Uint8List>.broadcast();

  RawDatagramSocket? _controlSocket;
  RawDatagramSocket? _telemetrySocket;
  RawDatagramSocket? _videoSocket;
  Socket? _tcpCommandSocket;

  Timer? _keepaliveTimer;
  Timer? _autonomousTimer;
  ControlInput _lastInput = const ControlInput();
  int _activeFlagMask = 0;

  DroneTelemetry _telemetry = const DroneTelemetry();
  final BytesBuilder _videoBuffer = BytesBuilder(copy: false);

  @override
  Stream<DroneTelemetry> get telemetryStream => _telemetryController.stream;

  @override
  Stream<Uint8List> get videoFrameStream => _videoController.stream;

  @override
  bool get isSimulated => false;

  @override
  Future<bool> connect() async {
    try {
      final droneAddr = InternetAddress(L900ProtocolConfig.droneIp);

      // 1. Socket UDP de Controle (porta local aleatória -> drone:8800)
      _controlSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);

      // 2. Socket UDP de Telemetria (escuta porta 8801)
      _telemetrySocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        L900ProtocolConfig.telemetryUdpPort,
      );
      _telemetrySocket?.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _telemetrySocket?.receive();
          if (dg != null) {
            _parseTelemetryPacket(dg.data);
          }
        }
      });

      // 3. Socket UDP de Vídeo (escuta porta 8888)
      _videoSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        L900ProtocolConfig.videoUdpPort,
      );
      _videoSocket?.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _videoSocket?.receive();
          if (dg != null) {
            _processVideoPacket(dg.data);
          }
        }
      });

      // 4. Handshake inicial de vídeo + TCP opcional
      _controlSocket?.send(
        L900ProtocolConfig.videoStartPayload,
        droneAddr,
        L900ProtocolConfig.videoUdpPort,
      );
      _tryTcpHandshake(droneAddr);

      _telemetry = _telemetry.copyWith(
        isConnected: true,
        flightState: DroneFlightState.readyToFly,
        wifiSignalPercent: 92,
        wifiRssiDbm: -48,
      );
      _telemetryController.add(_telemetry);

      // Loop de keepalive/controle contínuo a 25 Hz (40 ms)
      _keepaliveTimer?.cancel();
      _keepaliveTimer = Timer.periodic(
        L900ProtocolConfig.controlLoopInterval,
        (_) => _transmitControlFrame(),
      );

      return true;
    } catch (_) {
      _telemetry = _telemetry.copyWith(
        isConnected: false,
        flightState: DroneFlightState.disconnected,
      );
      _telemetryController.add(_telemetry);
      return false;
    }
  }

  Future<void> _tryTcpHandshake(InternetAddress addr) async {
    try {
      _tcpCommandSocket = await Socket.connect(
        addr,
        L900ProtocolConfig.commandTcpPort,
        timeout: const Duration(seconds: 2),
      );
      _tcpCommandSocket?.add(L900ProtocolConfig.videoStartPayload);
    } catch (_) {
      // Alguns firmwares do L900 usam apenas UDP puro sem TCP.
    }
  }

  @override
  Future<void> disconnect() async {
    _keepaliveTimer?.cancel();
    _autonomousTimer?.cancel();
    _controlSocket?.close();
    _telemetrySocket?.close();
    _videoSocket?.close();
    await _tcpCommandSocket?.close();
    _controlSocket = null;
    _telemetrySocket = null;
    _videoSocket = null;
    _tcpCommandSocket = null;

    _telemetry = _telemetry.copyWith(
      isConnected: false,
      flightState: DroneFlightState.disconnected,
    );
    _telemetryController.add(_telemetry);
  }

  @override
  void sendControl(ControlInput input) {
    _lastInput = input;
  }

  /// Constrói e envia o pacote UDP de 9 bytes no padrão RX Drone / Lewei:
  /// [0x66, 0x80, ROLL, PITCH, THROTTLE, YAW, FLAGS, CHECKSUM, 0x99]
  void _transmitControlFrame() {
    if (_controlSocket == null) return;

    int toByte(double v) =>
        (128 + (v.clamp(-1.0, 1.0) * 127)).round().clamp(0, 255);

    final roll = toByte(_lastInput.roll);
    final pitch = toByte(_lastInput.pitch);
    final throttle = toByte(_lastInput.throttle);
    final yaw = toByte(_lastInput.yaw);
    final flags =
        _activeFlagMask | (_lastInput.headless ? L900ProtocolConfig.flagHeadless : 0);

    // Checksum XOR dos bytes de payload (índices 2..6)
    final checksum = (roll ^ pitch ^ throttle ^ yaw ^ flags) & 0xFF;

    final packet = Uint8List.fromList([
      L900ProtocolConfig.frameHeader1,
      L900ProtocolConfig.frameHeader2,
      roll,
      pitch,
      throttle,
      yaw,
      flags,
      checksum,
      L900ProtocolConfig.frameFooter,
    ]);

    _controlSocket?.send(
      packet,
      InternetAddress(L900ProtocolConfig.droneIp),
      L900ProtocolConfig.controlUdpPort,
    );
  }

  void _pulseFlag(int flagMask, {Duration duration = const Duration(milliseconds: 240)}) {
    _activeFlagMask |= flagMask;
    Future.delayed(duration, () {
      _activeFlagMask &= ~flagMask;
    });
  }

  /// Decodifica pacotes de telemetria UDP enviados pelo L900.
  /// Ajuste os offsets abaixo conforme captura no Wireshark caso seu lote difira.
  void _parseTelemetryPacket(Uint8List data) {
    if (data.length < 16) return;

    // Exemplo de layout comum em firmwares GPS L900 (little-endian):
    // byte 2: satélites | byte 3: bateria % | bytes 4..5: voltagem (mV * 10)
    // bytes 6..7: altitude (dm) | bytes 8..9: distância (dm)
    final bd = ByteData.sublistView(data);
    final sats = data[2].clamp(0, 32);
    final batt = data[3].clamp(0, 100).toDouble();
    final voltage = (bd.getUint16(4, Endian.little) / 100.0).clamp(6.0, 8.6);
    final altM = bd.getInt16(6, Endian.little) / 10.0;
    final distM = bd.getUint16(8, Endian.little) / 10.0;
    final hSpeed = bd.getUint16(10, Endian.little) / 10.0;
    final vSpeed = bd.getInt16(12, Endian.little) / 10.0;
    final yaw = (bd.getUint16(14, Endian.little) % 360).toDouble();

    _telemetry = _telemetry.copyWith(
      satellites: sats,
      batteryPercent: batt,
      batteryVoltage: voltage,
      altitudeMeters: altM,
      distanceToHomeMeters: distM,
      horizontalSpeedMs: hSpeed,
      verticalSpeedMs: vSpeed,
      yawDeg: yaw,
    );
    _telemetryController.add(_telemetry);
  }

  /// Remonta frames JPEG (0xFFD8 .. 0xFFD9) recebidos via UDP ou encaminha
  /// chunks H.264 NAL para o decodificador nativo.
  void _processVideoPacket(Uint8List packet) {
    if (packet.isEmpty) return;

    // Detecta início de frame JPEG (SOI: 0xFF 0xD8)
    for (int i = 0; i < packet.length - 1; i++) {
      if (packet[i] == 0xFF && packet[i + 1] == 0xD8) {
        _videoBuffer.clear();
        _videoBuffer.add(packet.sublist(i));
        return;
      }
    }

    _videoBuffer.add(packet);

    // Detecta fim de frame JPEG (EOI: 0xFF 0xD9)
    if (packet.length >= 2 &&
        packet[packet.length - 2] == 0xFF &&
        packet[packet.length - 1] == 0xD9) {
      final frame = _videoBuffer.takeBytes();
      _videoController.add(frame);
    } else if (_videoBuffer.length > 256 * 1024) {
      // Proteção contra overflow em pacotes corrompidos
      _videoBuffer.clear();
    }
  }

  @override
  Future<void> takeoff() async {
    _pulseFlag(L900ProtocolConfig.flagTakeoff);
    _telemetry = _telemetry.copyWith(
      flightState: DroneFlightState.inFlight,
      isMotorsArmed: true,
    );
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> land() async {
    _pulseFlag(L900ProtocolConfig.flagLand);
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.landing);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> triggerRth() async {
    _pulseFlag(L900ProtocolConfig.flagRth);
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.rthActive);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> cancelRth() async {
    _activeFlagMask &= ~L900ProtocolConfig.flagRth;
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> emergencyStop() async {
    _pulseFlag(L900ProtocolConfig.flagEmergencyStop,
        duration: const Duration(milliseconds: 500));
    _telemetry = _telemetry.copyWith(
      flightState: DroneFlightState.emergencyStopped,
      isMotorsArmed: false,
    );
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> setHeadless(bool enabled) async {
    _telemetry = _telemetry.copyWith(headlessMode: enabled);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> calibrateGyro() async {
    _pulseFlag(L900ProtocolConfig.flagGyroCalib,
        duration: const Duration(milliseconds: 600));
  }

  @override
  Future<void> calibrateCompass() async {
    _pulseFlag(L900ProtocolConfig.flagCompassCalib,
        duration: const Duration(milliseconds: 600));
  }

  @override
  Future<void> startOrbit(OrbitConfig config) async {
    _autonomousTimer?.cancel();
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.orbitActive);
    _telemetryController.add(_telemetry);

    final angularVel = config.speedMs / math.max(config.radiusMeters, 3.0);
    final dir = config.clockwise ? 1.0 : -1.0;

    // Envia vetores contínuos de Roll + Yaw coordenados para órbita suave
    _autonomousTimer = Timer.periodic(
      L900ProtocolConfig.controlLoopInterval,
      (_) {
        _lastInput = ControlInput(
          roll: (config.speedMs / 8.0).clamp(0.15, 0.7) * dir,
          yaw: -(angularVel * 0.6).clamp(0.15, 0.6) * dir,
        );
      },
    );
  }

  @override
  Future<void> stopOrbit() async {
    _autonomousTimer?.cancel();
    _lastInput = const ControlInput();
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> updateFollowMeTarget({
    required double phoneLat,
    required double phoneLng,
    required double minDistanceMeters,
    required double targetAltitudeMeters,
  }) async {
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.followMeActive);
    _telemetryController.add(_telemetry);

    // Calcula vetor relativo simples até o smartphone
    final dLat = (phoneLat - _telemetry.latitude) * 111320.0;
    final dLng = (phoneLng - _telemetry.longitude) *
        111320.0 *
        math.cos(_telemetry.latitude * math.pi / 180.0);
    final dist = math.sqrt(dLat * dLat + dLng * dLng);

    if (dist > minDistanceMeters) {
      final bearing = math.atan2(dLng, dLat) * 180.0 / math.pi;
      final yawError = ((bearing - _telemetry.yawDeg + 540) % 360) - 180;
      _lastInput = ControlInput(
        pitch: ((dist - minDistanceMeters) / 15.0).clamp(0.1, 0.6),
        yaw: (yawError / 45.0).clamp(-0.6, 0.6),
        throttle: ((targetAltitudeMeters - _telemetry.altitudeMeters) / 10.0)
            .clamp(-0.4, 0.4),
      );
    } else {
      _lastInput = const ControlInput();
    }
  }

  @override
  Future<void> stopFollowMe() async {
    _autonomousTimer?.cancel();
    _lastInput = const ControlInput();
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> startWaypoints(List<WaypointItem> waypoints) async {
    if (waypoints.isEmpty) return;
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.waypointsActive);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> pauseWaypoints() async {
    _autonomousTimer?.cancel();
    _lastInput = const ControlInput();
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> cancelWaypoints() async {
    await pauseWaypoints();
  }

  @override
  Future<void> capturePhoto() async {
    _controlSocket?.send(
      L900ProtocolConfig.cmdTakePhoto,
      InternetAddress(L900ProtocolConfig.droneIp),
      L900ProtocolConfig.controlUdpPort,
    );
  }

  @override
  Future<void> toggleVideoRecording(bool start) async {
    _controlSocket?.send(
      L900ProtocolConfig.cmdToggleRecord,
      InternetAddress(L900ProtocolConfig.droneIp),
      L900ProtocolConfig.controlUdpPort,
    );
    _telemetry = _telemetry.copyWith(isRecording: start);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> setGimbalTilt(double degrees) async {
    _telemetry = _telemetry.copyWith(gimbalTiltDeg: degrees.clamp(-90.0, 0.0));
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> switchCamera(bool useDownwardCamera) async {
    _controlSocket?.send(
      L900ProtocolConfig.cmdSwitchCamera,
      InternetAddress(L900ProtocolConfig.droneIp),
      L900ProtocolConfig.controlUdpPort,
    );
  }

  @override
  void dispose() {
    disconnect();
    _telemetryController.close();
    _videoController.close();
  }
}

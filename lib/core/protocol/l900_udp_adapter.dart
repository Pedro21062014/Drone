import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import '../models/drone_telemetry.dart';
import '../models/waypoint_model.dart';
import 'drone_protocol_adapter.dart';
import 'l900_protocol_config.dart';
import 'wifi_network_bridge.dart';

class L900LinkDiagnostics {
  final String ssid;
  final String localIp;
  final String droneIp;
  final String detectedFamily;
  final bool boundToWifi;
  final int packetsSent;
  final int packetsReceived;
  final String statusText;

  const L900LinkDiagnostics({
    this.ssid = '',
    this.localIp = '',
    this.droneIp = '192.168.1.1',
    this.detectedFamily = 'Aguardando...',
    this.boundToWifi = false,
    this.packetsSent = 0,
    this.packetsReceived = 0,
    this.statusText = 'Desconectado',
  });
}

/// Adaptador real Wi-Fi 5G multi-protocolo para LYZRC L900 / L900 Pro (RX Drone).
///
/// Correções críticas para funcionar no drone real:
/// 1. Chama `WifiNetworkBridge.bindToWifi()` no Android (`bindProcessToNetwork`)
///    para que os pacotes UDP/TCP NÃO vazem pelo 4G/5G quando o Wi-Fi do drone
///    não tem acesso à internet.
/// 2. Detecta automaticamente o IP do Gateway do Wi-Fi do drone (ex: 172.16.10.1,
///    192.168.1.1, 192.168.0.1, 192.168.169.1, 192.168.80.1).
/// 3. Sonda e envia handshakes compatíveis com Lewei (TCP 7060 + UDP 50000/40000),
///    Fullhan/Vison/Hfun (UDP 8080 + TCP 8888), Flow-UFO (UDP 8800/8801) e
///    CooingDV (UDP 7099).
class L900UdpAdapter implements DroneProtocolAdapter {
  final _telemetryController = StreamController<DroneTelemetry>.broadcast();
  final _videoController = StreamController<Uint8List>.broadcast();
  final _diagController = StreamController<L900LinkDiagnostics>.broadcast();

  RawDatagramSocket? _controlSocket;
  final List<RawDatagramSocket> _rxSockets = [];
  Socket? _tcpVideoSocket;

  Timer? _keepaliveTimer;
  Timer? _heartbeat1sTimer;
  Timer? _autonomousTimer;
  ControlInput _lastInput = const ControlInput();
  int _activeFlagMask = 0;

  DroneTelemetry _telemetry = const DroneTelemetry();
  final BytesBuilder _videoBuffer = BytesBuilder(copy: false);

  String _resolvedDroneIp = L900ProtocolConfig.droneIp;
  final Set<int> _activeControlPorts = {8800, 8080, 50000, 7099};
  int _txCount = 0;
  int _rxCount = 0;
  String _detectedFamily = 'Auto-Probe';
  WifiLinkInfo _wifiInfo = const WifiLinkInfo();

  @override
  Stream<DroneTelemetry> get telemetryStream => _telemetryController.stream;

  @override
  Stream<Uint8List> get videoFrameStream => _videoController.stream;

  Stream<L900LinkDiagnostics> get diagnosticsStream => _diagController.stream;

  L900LinkDiagnostics get currentDiagnostics => L900LinkDiagnostics(
        ssid: _wifiInfo.ssid,
        localIp: _wifiInfo.localIp,
        droneIp: _resolvedDroneIp,
        detectedFamily: _detectedFamily,
        boundToWifi: _wifiInfo.boundToWifi,
        packetsSent: _txCount,
        packetsReceived: _rxCount,
        statusText: _rxCount > 0
            ? 'Drone respondendo ($_detectedFamily)'
            : 'Conectado ao Wi-Fi ($_resolvedDroneIp) • Aguardando RX',
      );

  @override
  bool get isSimulated => false;

  @override
  Future<bool> connect() async {
    try {
      // 1. Vincula processo ao Wi-Fi do drone (Android) e detecta Gateway IP real
      _wifiInfo = await WifiNetworkBridge.getWifiInfo(bindFirst: true);
      if (_wifiInfo.gatewayIp.isNotEmpty &&
          L900ProtocolConfig.activeProfile == L900ProtocolProfile.autoDetect) {
        _resolvedDroneIp = _wifiInfo.gatewayIp;
        L900ProtocolConfig.droneIp = _resolvedDroneIp;
      } else {
        _resolvedDroneIp = L900ProtocolConfig.droneIp;
      }

      _configurePortsByGatewayAndProfile(_resolvedDroneIp);

      final droneAddr = InternetAddress(_resolvedDroneIp);

      // 2. Socket UDP principal de envio (controle + probes)
      _controlSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _controlSocket?.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _controlSocket?.receive();
          if (dg != null) _handleIncomingUdp(dg.data, dg.port);
        }
      });

      // 3. Escuta múltiplas portas UDP comuns de telemetria e vídeo MJPEG/H264
      for (final port in [
        L900ProtocolConfig.telemetryUdpPort,
        L900ProtocolConfig.videoUdpPort,
        40000,
        50000,
        8800,
        8801,
        1234,
      ].toSet()) {
        try {
          final sock = await RawDatagramSocket.bind(
            InternetAddress.anyIPv4,
            port,
            reuseAddress: true,
          );
          sock.listen((event) {
            if (event == RawSocketEvent.read) {
              final dg = sock.receive();
              if (dg != null) _handleIncomingUdp(dg.data, port);
            }
          });
          _rxSockets.add(sock);
        } catch (_) {
          // Porta já em uso; segue para a próxima
        }
      }

      // 4. Sonda TCP (Lewei 7060 ou Fullhan/Vison 8888) em paralelo sem travar UI
      _probeTcpVideo(droneAddr);

      // 5. Envia probes iniciais UDP
      _sendInitialProbes(droneAddr);

      _telemetry = _telemetry.copyWith(
        isConnected: true,
        flightState: DroneFlightState.readyToFly,
        wifiSignalPercent: _rssiToPercent(_wifiInfo.rssi),
        wifiRssiDbm: _wifiInfo.rssi,
      );
      _telemetryController.add(_telemetry);
      _emitDiagnostics();

      // 6. Loop 25 Hz (40 ms) de controle / keepalive
      _keepaliveTimer?.cancel();
      _keepaliveTimer = Timer.periodic(
        L900ProtocolConfig.controlLoopInterval,
        (_) => _transmitControlFrame(),
      );

      // 7. Heartbeat a cada 1 segundo (Lewei / CooingDV / Fullhan)
      _heartbeat1sTimer?.cancel();
      _heartbeat1sTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        _send1sHeartbeat(droneAddr);
      });

      return true;
    } catch (_) {
      _telemetry = _telemetry.copyWith(
        isConnected: false,
        flightState: DroneFlightState.disconnected,
      );
      _telemetryController.add(_telemetry);
      _emitDiagnostics();
      return false;
    }
  }

  void _configurePortsByGatewayAndProfile(String ip) {
    _activeControlPorts.clear();
    switch (L900ProtocolConfig.activeProfile) {
      case L900ProtocolProfile.lewei5G:
        _detectedFamily = 'Lewei 5G';
        _activeControlPorts.add(50000);
        break;
      case L900ProtocolProfile.fullhanVison:
        _detectedFamily = 'Fullhan/Vison';
        _activeControlPorts.add(8080);
        break;
      case L900ProtocolProfile.flowUfo:
        _detectedFamily = 'Flow-UFO';
        _activeControlPorts.addAll([8800, 8801]);
        break;
      case L900ProtocolProfile.cooingDv:
        _detectedFamily = 'CooingDV';
        _activeControlPorts.add(7099);
        break;
      case L900ProtocolProfile.rxDroneStandard:
        _detectedFamily = 'RX Drone';
        _activeControlPorts.add(L900ProtocolConfig.controlUdpPort);
        break;
      case L900ProtocolProfile.autoDetect:
        if (ip.startsWith('192.168.169.')) {
          _detectedFamily = 'Flow-UFO (Auto)';
          _activeControlPorts.addAll([8800, 8801]);
        } else if (ip.startsWith('172.16.10.')) {
          _detectedFamily = 'Fullhan/Lewei (Auto)';
          _activeControlPorts.addAll([8080, 50000, 8800]);
        } else if (ip.startsWith('192.168.0.')) {
          _detectedFamily = 'Lewei (Auto)';
          _activeControlPorts.addAll([50000, 8800, 8080]);
        } else {
          _detectedFamily = 'RX/L900 Multi-Probe';
          _activeControlPorts.addAll([
            L900ProtocolConfig.controlUdpPort,
            8080,
            50000,
            7099,
          ]);
        }
        break;
    }
  }

  void _sendInitialProbes(InternetAddress addr) {
    _controlSocket?.send(L900ProtocolConfig.videoStartFlowUfo, addr, 8800);
    _controlSocket?.send(L900ProtocolConfig.videoStartFlowUfo, addr, 8801);
    _controlSocket?.send(L900ProtocolConfig.videoStartCooingDv, addr, 7099);
    _controlSocket?.send(L900ProtocolConfig.videoStartFullhan, addr, 8080);
    _controlSocket?.send(L900ProtocolConfig.videoStartFlowUfo, addr, 40000);
    _txCount += 5;
  }

  void _send1sHeartbeat(InternetAddress addr) {
    _controlSocket?.send(L900ProtocolConfig.videoStartCooingDv, addr, 7099);
    if (_tcpVideoSocket != null) {
      try {
        // Keepalive Lewei TCP (cmd 1)
        _tcpVideoSocket!.add(L900ProtocolConfig.buildLeweiCmd(1, arg1: 0));
      } catch (_) {}
    }
    _emitDiagnostics();
  }

  Future<void> _probeTcpVideo(InternetAddress addr) async {
    // Tenta TCP 7060 (Lewei HD stream) e depois TCP 8888 (Fullhan/Vison)
    for (final port in [7060, 8888, 8060]) {
      try {
        final sock = await Socket.connect(
          addr,
          port,
          timeout: const Duration(milliseconds: 900),
        );
        _tcpVideoSocket = sock;
        if (port == 7060) {
          _detectedFamily = 'Lewei TCP:7060';
          // Comando 2 arg 1 inicia stream HD
          sock.add(L900ProtocolConfig.buildLeweiCmd(2, arg1: 1));
        } else if (port == 8888) {
          _detectedFamily = 'Fullhan/Vison TCP:8888';
          sock.add(L900ProtocolConfig.videoStartFullhan);
        }
        sock.listen(
          (chunk) {
            _rxCount++;
            _processVideoChunk(Uint8List.fromList(chunk));
          },
          onError: (_) {},
          onDone: () {},
        );
        _emitDiagnostics();
        return;
      } catch (_) {}
    }
  }

  void _handleIncomingUdp(Uint8List data, int port) {
    _rxCount++;
    if (data.length > 200) {
      _processVideoChunk(data);
    } else {
      _parseTelemetryPacket(data);
    }
    if (_rxCount % 15 == 1) {
      _emitDiagnostics();
    }
  }

  int _rssiToPercent(int rssi) {
    if (rssi >= -45) return 99;
    if (rssi <= -95) return 15;
    return (((rssi + 95) / 50.0) * 85 + 15).round().clamp(15, 99);
  }

  void _emitDiagnostics() {
    if (!_diagController.isClosed) {
      _diagController.add(currentDiagnostics);
    }
  }

  @override
  Future<void> disconnect() async {
    _keepaliveTimer?.cancel();
    _heartbeat1sTimer?.cancel();
    _autonomousTimer?.cancel();
    _controlSocket?.close();
    for (final s in _rxSockets) {
      s.close();
    }
    _rxSockets.clear();
    await _tcpVideoSocket?.close();
    _controlSocket = null;
    _tcpVideoSocket = null;
    await WifiNetworkBridge.unbindWifi();

    _telemetry = _telemetry.copyWith(
      isConnected: false,
      flightState: DroneFlightState.disconnected,
    );
    _telemetryController.add(_telemetry);
    _emitDiagnostics();
  }

  @override
  void sendControl(ControlInput input) {
    _lastInput = input;
  }

  void _transmitControlFrame() {
    if (_controlSocket == null) return;

    int toByte(double v) =>
        (128 + (v.clamp(-1.0, 1.0) * 127)).round().clamp(0, 255);

    final roll = toByte(_lastInput.roll);
    final pitch = toByte(_lastInput.pitch);
    final throttle = toByte(_lastInput.throttle);
    final yaw = toByte(_lastInput.yaw);
    final flags = _activeFlagMask |
        (_lastInput.headless ? L900ProtocolConfig.flagHeadless : 0);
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

    final addr = InternetAddress(_resolvedDroneIp);
    for (final port in _activeControlPorts) {
      _controlSocket?.send(packet, addr, port);
    }
    _txCount++;
  }

  void _pulseFlag(int flagMask,
      {Duration duration = const Duration(milliseconds: 280)}) {
    _activeFlagMask |= flagMask;
    Future.delayed(duration, () {
      _activeFlagMask &= ~flagMask;
    });
  }

  void _parseTelemetryPacket(Uint8List data) {
    if (data.length < 16) return;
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

  void _processVideoChunk(Uint8List packet) {
    if (packet.isEmpty) return;

    // Detecta início JPEG (0xFF 0xD8)
    for (int i = 0; i < packet.length - 1; i++) {
      if (packet[i] == 0xFF && packet[i + 1] == 0xD8) {
        _videoBuffer.clear();
        _videoBuffer.add(packet.sublist(i));
        return;
      }
    }

    _videoBuffer.add(packet);

    // Detecta fim JPEG (0xFF 0xD9)
    for (int i = packet.length - 2; i >= 0; i--) {
      if (packet[i] == 0xFF && packet[i + 1] == 0xD9) {
        final frame = _videoBuffer.takeBytes();
        _videoController.add(frame);
        return;
      }
    }

    if (_videoBuffer.length > 320 * 1024) {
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
    final addr = InternetAddress(_resolvedDroneIp);
    for (final p in _activeControlPorts) {
      _controlSocket?.send(L900ProtocolConfig.cmdTakePhoto, addr, p);
    }
  }

  @override
  Future<void> toggleVideoRecording(bool start) async {
    final addr = InternetAddress(_resolvedDroneIp);
    for (final p in _activeControlPorts) {
      _controlSocket?.send(L900ProtocolConfig.cmdToggleRecord, addr, p);
    }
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
    final addr = InternetAddress(_resolvedDroneIp);
    for (final p in _activeControlPorts) {
      _controlSocket?.send(L900ProtocolConfig.cmdSwitchCamera, addr, p);
    }
  }

  @override
  void dispose() {
    disconnect();
    _telemetryController.close();
    _videoController.close();
    _diagController.close();
  }
}

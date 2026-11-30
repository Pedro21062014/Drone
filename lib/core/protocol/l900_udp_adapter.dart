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
    this.detectedFamily = 'RxDrone FH< + JieLi CTP',
    this.boundToWifi = false,
    this.packetsSent = 0,
    this.packetsReceived = 0,
    this.statusText = 'Desconectado',
  });
}

/// Adaptador real Wi-Fi 5G baseado na engenharia reversa do APK `RxDrone_1.0.34`:
/// - Controle & Telemetria GPS (`com.fh.util.ProtocolOfGPS` + `com.task.UDPClientGPS`):
///   UDP porta `3456` em 20 Hz (50 ms) com frames binários `FH<` (11 bytes rocker / 8 bytes cmd).
/// - Vídeo ao vivo (`com.jieli.lib.dv.control.DeviceClient`):
///   Handshake TCP na porta `3333` (`APP_ACCESS` + `OPEN_RT_STREAM` + `CTP_KEEP_ALIVE`)
///   e recepção de vídeo RTP/JPEG nas portas UDP `6666` e `2224`.
class L900UdpAdapter implements DroneProtocolAdapter {
  final _telemetryController = StreamController<DroneTelemetry>.broadcast();
  final _videoController = StreamController<Uint8List>.broadcast();
  final _diagController = StreamController<L900LinkDiagnostics>.broadcast();

  RawDatagramSocket? _controlSocket;
  final List<RawDatagramSocket> _rxSockets = [];
  Socket? _ctpSocket;

  Timer? _controlTimer;
  Timer? _ctpKeepaliveTimer;
  Timer? _autonomousTimer;
  ControlInput _lastInput = const ControlInput();

  DroneTelemetry _telemetry = const DroneTelemetry();
  final BytesBuilder _videoBuffer = BytesBuilder(copy: false);

  String _resolvedDroneIp = L900ProtocolConfig.droneIp;
  int _txCount = 0;
  int _rxCount = 0;
  String _detectedFamily = 'RxDrone FH< (UDP:3456)';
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
            ? 'Drone conectado ($_detectedFamily)'
            : 'Wi-Fi conectado ($_resolvedDroneIp) • Aguardando resposta',
      );

  @override
  bool get isSimulated => false;

  @override
  Future<bool> connect() async {
    try {
      // 1. Vincula tráfego ao Wi-Fi do drone no Android e descobre IP do Gateway
      _wifiInfo = await WifiNetworkBridge.getWifiInfo(bindFirst: true);
      if (_wifiInfo.gatewayIp.isNotEmpty) {
        _resolvedDroneIp = _wifiInfo.gatewayIp;
        L900ProtocolConfig.droneIp = _resolvedDroneIp;
      } else {
        _resolvedDroneIp = L900ProtocolConfig.droneIp;
      }

      final droneAddr = InternetAddress(_resolvedDroneIp);

      // 2. Socket UDP de Controle/Telemetria na porta 3456 (RxDrone UDPClientGPS)
      _controlSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _controlSocket?.broadcastEnabled = true;
      _controlSocket?.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _controlSocket?.receive();
          if (dg != null) {
            _rxCount++;
            _parseFhTelemetryPacket(dg.data);
          }
        }
      });

      // 3. Sockets UDP de recepção de vídeo RTP/JPEG nas portas 6666 e 2224 (JieLi)
      for (final port in [
        L900ProtocolConfig.videoUdpPortPrimary,
        L900ProtocolConfig.videoUdpPortSecondary,
        8800,
        8801,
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
              if (dg != null) {
                _rxCount++;
                _processVideoUdpPacket(dg.data);
              }
            }
          });
          _rxSockets.add(sock);
        } catch (_) {}
      }

      // 4. Inicia sessão TCP JieLi CTP na porta 3333 para abrir a câmera real
      _connectJieliCtpVideo(droneAddr);

      _telemetry = _telemetry.copyWith(
        isConnected: true,
        flightState: DroneFlightState.readyToFly,
        wifiSignalPercent: _rssiToPercent(_wifiInfo.rssi),
        wifiRssiDbm: _wifiInfo.rssi,
      );
      _telemetryController.add(_telemetry);
      _emitDiagnostics();

      // 5. Loop de envio contínuo 20 Hz (50 ms) idêntico a `startGpsUdp(50)`
      _controlTimer?.cancel();
      _controlTimer = Timer.periodic(
        L900ProtocolConfig.controlLoopInterval,
        (_) => _transmitRockerFrame(),
      );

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

  /// Handshake real do SDK JieLi (`com.jieli.lib.dv.control.DeviceClient`):
  /// TCP porta 3333 -> APP_ACCESS -> OPEN_RT_STREAM (MJPEG/JPEG) -> CTP_KEEP_ALIVE
  Future<void> _connectJieliCtpVideo(InternetAddress droneAddr) async {
    try {
      _ctpSocket = await Socket.connect(
        droneAddr,
        L900ProtocolConfig.ctpTcpPort,
        timeout: const Duration(seconds: 3),
      );
      _detectedFamily = 'RxDrone FH< + JieLi CTP:3333';
      _emitDiagnostics();

      _ctpSocket!.listen(
        (data) {
          _rxCount++;
          _emitDiagnostics();
        },
        onError: (_) {},
        onDone: () {},
      );

      // 1. APP_ACCESS
      _ctpSocket!.add(
        L900ProtocolConfig.buildJieliCtpFrame(
          'APP_ACCESS',
          '{"op":"PUT","param":{"type":"0","ver":"20100"}}',
        ),
      );
      await Future.delayed(const Duration(milliseconds: 250));

      // 2. OPEN_RT_STREAM (format "0" = JPEG stream compatível com baixa latência)
      _ctpSocket?.add(
        L900ProtocolConfig.buildJieliCtpFrame(
          'OPEN_RT_STREAM',
          '{"op":"PUT","param":{"w":"1280","h":"720","format":"0","fps":"25"}}',
        ),
      );

      // 3. CTP_KEEP_ALIVE a cada 5s para o drone não encerrar o vídeo
      _ctpKeepaliveTimer?.cancel();
      _ctpKeepaliveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        try {
          _ctpSocket?.add(
            L900ProtocolConfig.buildJieliCtpFrame(
              'CTP_KEEP_ALIVE',
              '{"op":"PUT"}',
            ),
          );
        } catch (_) {}
      });
    } catch (_) {
      // Fallback: se o lote não abrir 3333, tenta probe UDP direto
      _controlSocket?.send([0xEF, 0x00, 0x04, 0x00], droneAddr, 8800);
    }
  }

  void _transmitRockerFrame() {
    if (_controlSocket == null) return;

    int toByte(double v) =>
        (128 + (v.clamp(-1.0, 1.0) * 127)).round().clamp(0, 255);

    final pkt = L900ProtocolConfig.buildFhRockerPacket(
      roll: toByte(_lastInput.roll),
      pitch: toByte(_lastInput.pitch),
      throttle: toByte(_lastInput.throttle),
      yaw: toByte(_lastInput.yaw),
    );

    final addr = InternetAddress(_resolvedDroneIp);
    _controlSocket?.send(pkt, addr, L900ProtocolConfig.controlUdpPort);
    _txCount++;
    if (_txCount % 25 == 1) _emitDiagnostics();
  }

  /// Envia um comando GPS `FH<` de 8 bytes repetido 6 vezes (~240ms) como no RxDrone
  Future<void> _sendFhCommandBurst(int funcPosi, int funcData) async {
    if (_controlSocket == null) return;
    final pkt = L900ProtocolConfig.buildFhCommandPacket(funcPosi, funcData);
    final addr = InternetAddress(_resolvedDroneIp);
    for (int i = 0; i < 6; i++) {
      _controlSocket?.send(pkt, addr, L900ProtocolConfig.controlUdpPort);
      _txCount++;
      await Future.delayed(const Duration(milliseconds: 40));
    }
    _emitDiagnostics();
  }

  /// Parser de telemetria real de `ProtocolOfGPS.setPlaneData([B)` (>= 30 bytes)
  void _parseFhTelemetryPacket(Uint8List data) {
    if (data.length < 20) return;

    // Frame de resposta do drone geralmente começa com "FH>" (0x46 0x48 0x3E)
    // ou payload direto >= 30 bytes
    if (data.length >= 30 &&
        data[0] == 0x46 &&
        data[1] == 0x48) {
      final bd = ByteData.sublistView(data);
      final altDm = bd.getInt16(6, Endian.little);
      final distDm = bd.getUint16(8, Endian.little);
      final sats = data[12] & 0x1F;
      final battRaw = data.length > 26 ? data[26].clamp(0, 100).toDouble() : _telemetry.batteryPercent;
      final volt = (6.80 + (battRaw / 100.0) * 1.60).clamp(6.4, 8.4);

      _telemetry = _telemetry.copyWith(
        altitudeMeters: (altDm / 10.0).clamp(-50.0, 500.0),
        distanceToHomeMeters: (distDm / 10.0).clamp(0.0, 2000.0),
        satellites: sats,
        batteryPercent: battRaw,
        batteryVoltage: volt,
      );
      _telemetryController.add(_telemetry);
    }
    if (_rxCount % 10 == 1) _emitDiagnostics();
  }

  /// Remonta frames JPEG enviados via UDP (suporta tanto MJPEG puro quanto
  /// RTP/JPEG na porta 6666/2224 do JieLi SDK).
  void _processVideoUdpPacket(Uint8List packet) {
    if (packet.length < 4) return;

    Uint8List payload = packet;
    // Detecta cabeçalho RTP (Version 2 = 0x80..0x8F) de 12 bytes
    if ((packet[0] & 0xC0) == 0x80 && packet.length > 12) {
      payload = packet.sublist(12);
    }

    // Procura marcador SOI JPEG (0xFF 0xD8)
    for (int i = 0; i < payload.length - 1; i++) {
      if (payload[i] == 0xFF && payload[i + 1] == 0xD8) {
        _videoBuffer.clear();
        _videoBuffer.add(payload.sublist(i));
        _checkJpegEndAndEmit();
        return;
      }
    }

    if (_videoBuffer.isNotEmpty) {
      _videoBuffer.add(payload);
      _checkJpegEndAndEmit();
    }

    if (_videoBuffer.length > 350 * 1024) {
      _videoBuffer.clear();
    }
  }

  void _checkJpegEndAndEmit() {
    final bytes = _videoBuffer.toBytes();
    if (bytes.length < 4) return;
    for (int i = bytes.length - 2; i >= math.max(0, bytes.length - 16); i--) {
      if (bytes[i] == 0xFF && bytes[i + 1] == 0xD9) {
        _videoController.add(bytes.sublist(0, i + 2));
        _videoBuffer.clear();
        return;
      }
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
    _controlTimer?.cancel();
    _ctpKeepaliveTimer?.cancel();
    _autonomousTimer?.cancel();
    try {
      _ctpSocket?.add(
        L900ProtocolConfig.buildJieliCtpFrame(
          'CLOSE_RT_STREAM',
          '{"op":"PUT","param":{"status":"1"}}',
        ),
      );
    } catch (_) {}
    await _ctpSocket?.close();
    _ctpSocket = null;
    _controlSocket?.close();
    _controlSocket = null;
    for (final s in _rxSockets) {
      s.close();
    }
    _rxSockets.clear();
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

  @override
  Future<void> takeoff() async {
    // Primeiro envia Unlock (0x67, 0x00) e em seguida Takeoff (0x68, 0x01)
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiUnlock,
      L900ProtocolConfig.funcDataUnlock,
    );
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataTakeoff,
    );
    _telemetry = _telemetry.copyWith(
      flightState: DroneFlightState.inFlight,
      isMotorsArmed: true,
    );
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> land() async {
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataLand,
    );
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.landing);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> triggerRth() async {
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataRth,
    );
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.rthActive);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> cancelRth() async {
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.inFlight);
    _telemetryController.add(_telemetry);
  }

  @override
  Future<void> emergencyStop() async {
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataStop,
    );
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
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiCalib,
      L900ProtocolConfig.funcDataCalibGyro,
    );
  }

  @override
  Future<void> calibrateCompass() async {
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiCalib,
      L900ProtocolConfig.funcDataCalibCompass,
    );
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
    try {
      _ctpSocket?.add(
        L900ProtocolConfig.buildJieliCtpFrame(
          'PHOTO_CTRL',
          '{"op":"PUT"}',
        ),
      );
    } catch (_) {}
  }

  @override
  Future<void> toggleVideoRecording(bool start) async {
    try {
      _ctpSocket?.add(
        L900ProtocolConfig.buildJieliCtpFrame(
          'VIDEO_CTRL',
          '{"op":"PUT","param":{"status":"${start ? 1 : 0}"}}',
        ),
      );
    } catch (_) {}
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
    try {
      _ctpSocket?.add(
        L900ProtocolConfig.buildJieliCtpFrame(
          'OPEN_RT_STREAM',
          '{"op":"PUT","param":{"w":"1280","h":"720","format":"0","fps":"25","cam":"${useDownwardCamera ? 1 : 0}"}}',
        ),
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    disconnect();
    _telemetryController.close();
    _videoController.close();
    _diagController.close();
  }
}

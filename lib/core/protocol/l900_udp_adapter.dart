import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import '../models/drone_telemetry.dart';
import '../models/waypoint_model.dart';
import 'drone_protocol_adapter.dart';
import 'h264_native_decoder.dart';
import 'l900_protocol_config.dart';
import 'l900_video_transports.dart';
import 'wifi_network_bridge.dart';

class L900LinkDiagnostics {
  final String ssid;
  final String localIp;
  final String droneIp;
  final String detectedFamily;
  final bool boundToWifi;
  final int packetsSent;
  final int packetsReceived;
  final int videoPacketsReceived;
  final int decodedFrames;
  final String activeVideoTransport;
  final String statusText;
  final String cameraStatusText;

  const L900LinkDiagnostics({
    this.ssid = '',
    this.localIp = '',
    this.droneIp = '192.168.1.1',
    this.detectedFamily = 'RxDrone FH< + JieLi CTP',
    this.boundToWifi = false,
    this.packetsSent = 0,
    this.packetsReceived = 0,
    this.videoPacketsReceived = 0,
    this.decodedFrames = 0,
    this.activeVideoTransport = 'Sondando câmera...',
    this.statusText = 'Desconectado',
    this.cameraStatusText = 'Aguardando vídeo',
  });
}

/// Adaptador real Wi-Fi 5G para LYZRC L900 / L900 Pro:
/// - Telemetria e controle contínuos (FH< / FH> UDP:3456, S2X, CooingDV, CTP: BAT_STATUS)
/// - Watchdog periódico de Wi-Fi RSSI, gateway DHCP e re-sincronização automática
/// - Descoberta multi-transporte da câmera:
///   1) JieLi CTP (TCP:3333 -> UDP:2224 fragmentos 20B / UDP:6666 RFC2435 RTP-JPEG & H.264)
///   2) FLOW-UFO / BL60x (UDP:8800/8801 0x93 + ACK 0xEF 0x02)
///   3) KY UFO / CooingDV RTSP (TCP:7070/554 + UDP:7099 heartbeat 01 01)
///   4) HTTP MJPEG (TCP:8080) & Lewei (TCP:7060 H.264)
///   5) Decodificador H.264/H.265 nativo (MediaCodec Android / VideoToolbox iOS)
class L900UdpAdapter implements DroneProtocolAdapter {
  final _telemetryController = StreamController<DroneTelemetry>.broadcast();
  final _videoController = StreamController<Uint8List>.broadcast();
  final _diagController = StreamController<L900LinkDiagnostics>.broadcast();

  RawDatagramSocket? _controlSocket;
  final Map<int, RawDatagramSocket> _udpListeners = {};
  Socket? _ctpSocket;

  final JieLiCtpStreamParser _ctpParser = JieLiCtpStreamParser();
  final JieLi2224FragmentReassembler _jieli2224 = JieLi2224FragmentReassembler();
  final RtpVideoReassembler _rtpReassembler = RtpVideoReassembler();
  final Bl60xFlowVideoReassembler _bl60xReassembler = Bl60xFlowVideoReassembler();
  final H264NativeDecoder _h264Decoder = H264NativeDecoder();

  final List<RtspStreamClient> _rtspClients = [];
  final List<HttpMjpegClient> _httpClients = [];
  LeweiTcpClient? _leweiClient;

  Timer? _controlTimer;
  Timer? _ctpKeepaliveTimer;
  Timer? _refreshTimer;
  Timer? _cameraEscalationTimer;
  Timer? _flowProbeTimer;
  Timer? _autonomousTimer;

  ControlInput _lastInput = const ControlInput();
  DroneTelemetry _telemetry = const DroneTelemetry();

  String _resolvedDroneIp = L900ProtocolConfig.droneIp;
  WifiLinkInfo _wifiInfo = const WifiLinkInfo();

  int _txCount = 0;
  int _rxCount = 0;
  int _telemetryRxCount = 0;
  int _videoRxCount = 0;
  int _decodedFramesCount = 0;
  bool _disposed = false;
  bool _connecting = false;
  bool _hdMode = true;
  bool _useDownwardCam = false;

  DateTime? _lastTelemetryRxAt;
  DateTime? _lastVideoFrameAt;
  DateTime? _lastVideoPktAt;

  String _detectedFamily = 'RxDrone FH< + JieLi CTP';
  String _activeVideoTransport = 'Iniciando...';
  String _cameraStatusText = 'Buscando stream de vídeo...';

  // Estado JieLi CTP
  int _jieliWidth = 640;
  int _jieliHeight = 480;
  int _jieliFps = 25;
  int _jieliKeepaliveSec = 5;
  String _jieliAccessVer = '25';
  int _jieliFormat = 0;
  bool _jieliVideoParamSeen = false;
  bool _jieliStreamRequested = false;
  int _ctpAttemptIndex = 0;

  // Estado FLOW-UFO / BL60x
  int? _bl60xLockedPort;
  int _bl60xLastFrameId = 0;
  int _bl60xLastFragMask = 0;
  int _bl60xCamIdx = 0;
  DateTime? _lastBl60xAckAt;

  // Controle de escalonamento de probes
  bool _fallbackProbesStarted = false;
  int _lastSentSatsHint = 0;

  @override
  Stream<DroneTelemetry> get telemetryStream => _telemetryController.stream;

  @override
  Stream<Uint8List> get videoFrameStream => _videoController.stream;

  Stream<L900LinkDiagnostics> get diagnosticsStream => _diagController.stream;

  L900LinkDiagnostics get currentDiagnostics {
    final telemetryFresh = _lastTelemetryRxAt != null &&
        DateTime.now().difference(_lastTelemetryRxAt!).inSeconds <= 6;
    final videoFresh = _lastVideoFrameAt != null &&
        DateTime.now().difference(_lastVideoFrameAt!).inSeconds <= 5;

    String status;
    if (_rxCount == 0) {
      status = 'Wi-Fi conectado ($_resolvedDroneIp) • Aguardando resposta do drone';
    } else if (videoFresh && telemetryFresh) {
      status = 'Conectado ($_detectedFamily) • Telemetria e Vídeo ativos';
    } else if (videoFresh) {
      status = 'Câmera ativa ($_activeVideoTransport) • Aguardando telemetria GPS';
    } else if (telemetryFresh) {
      status = 'Telemetria ativa ($_detectedFamily) • $_cameraStatusText';
    } else {
      status = 'Pacotes RX: $_rxCount • Reconectando telemetria/vídeo...';
    }

    return L900LinkDiagnostics(
      ssid: _wifiInfo.ssid,
      localIp: _wifiInfo.localIp,
      droneIp: _resolvedDroneIp,
      detectedFamily: _detectedFamily,
      boundToWifi: _wifiInfo.boundToWifi,
      packetsSent: _txCount,
      packetsReceived: _rxCount,
      videoPacketsReceived: _videoRxCount,
      decodedFrames: _decodedFramesCount,
      activeVideoTransport: _activeVideoTransport,
      statusText: status,
      cameraStatusText: _cameraStatusText,
    );
  }

  @override
  bool get isSimulated => false;

  void updateHdPreference(bool hd) {
    if (_hdMode == hd) return;
    _hdMode = hd;
    if (_ctpSocket != null && _jieliStreamRequested) {
      _sendOpenRtStream();
    }
  }

  @override
  Future<bool> connect() async {
    if (_disposed || _connecting) return _telemetry.isConnected;
    _connecting = true;
    try {
      await _cleanupTransport(keepControllers: true);

      // 1. Vincula tráfego ao Wi-Fi do drone no Android e descobre IP do Gateway
      _wifiInfo = await WifiNetworkBridge.getWifiInfo(bindFirst: true);
      _resolvedDroneIp = _resolveTargetDroneIp(_wifiInfo);
      if (!L900ProtocolConfig.manualEndpointOverride &&
          _resolvedDroneIp.isNotEmpty) {
        L900ProtocolConfig.droneIp = _resolvedDroneIp;
      }

      // 2. Abre sockets UDP ANTES de enviar handshakes (regra JieLi/BL60x/FH)
      _controlSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _controlSocket?.broadcastEnabled = true;
      _attachUdpDrainListener(_controlSocket!, isControlPort: true);

      final portsToBind = <int>{
        L900ProtocolConfig.controlUdpPort,
        3456,
        3457,
        L900ProtocolConfig.videoUdpPortPrimary, // 6666
        L900ProtocolConfig.videoUdpPortSecondary, // 2224
        8800,
        8801,
        7099,
        2228,
        1234,
      };
      for (final port in portsToBind) {
        await _bindFixedUdpPort(port);
      }

      // 3. Emite estado inicial imediatamente com RSSI real do Wi-Fi
      _telemetry = _telemetry.copyWith(
        isConnected: true,
        flightState: DroneFlightState.readyToFly,
        wifiSignalPercent: _rssiToPercent(_wifiInfo.rssi),
        wifiRssiDbm: _wifiInfo.rssi,
      );
      _emitTelemetry();

      // 4. Loop de envio 20 Hz (50 ms) para controle & keepalive UDP
      _controlTimer?.cancel();
      _controlTimer = Timer.periodic(
        L900ProtocolConfig.controlLoopInterval,
        (_) => _transmitControlTick(),
      );
      _transmitControlTick();

      // 5. Loop periódico de atualização contínua de telemetria, RSSI Wi-Fi e watchdog
      _refreshTimer?.cancel();
      _refreshTimer = Timer.periodic(
        const Duration(milliseconds: 1500),
        (_) => _periodicLiveRefresh(),
      );

      // 6. Inicia descoberta da câmera + telemetria CTP
      _startCameraDiscovery();
      _emitDiagnostics();
      return true;
    } catch (_) {
      _telemetry = _telemetry.copyWith(
        isConnected: false,
        flightState: DroneFlightState.disconnected,
      );
      _emitTelemetry();
      _emitDiagnostics();
      return false;
    } finally {
      _connecting = false;
    }
  }

  String _resolveTargetDroneIp(WifiLinkInfo info) {
    if (L900ProtocolConfig.manualEndpointOverride &&
        L900ProtocolConfig.droneIp.trim().isNotEmpty) {
      return L900ProtocolConfig.droneIp.trim();
    }
    if (info.gatewayIp.isNotEmpty && info.gatewayIp != '0.0.0.0') {
      return info.gatewayIp;
    }
    return L900ProtocolConfig.droneIp;
  }

  Future<void> _bindFixedUdpPort(int port) async {
    if (_udpListeners.containsKey(port)) return;
    try {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
      );
      sock.broadcastEnabled = true;
      _udpListeners[port] = sock;
      _attachUdpDrainListener(sock, boundPort: port);
    } catch (_) {
      // Alguns dispositivos/SOs bloqueiam bind em porta já usada; outros sockets continuam ativos.
    }
  }

  /// Drena TODOS os datagramas pendentes a cada evento de leitura para nunca perder fragmentos em rajada.
  void _attachUdpDrainListener(
    RawDatagramSocket sock, {
    int? boundPort,
    bool isControlPort = false,
  }) {
    sock.listen((event) {
      if (_disposed || event != RawSocketEvent.read) return;
      while (true) {
        final dg = sock.receive();
        if (dg == null) break;
        _rxCount++;
        _handleIncomingUdpDatagram(
          dg.data,
          sourceAddress: dg.address.address,
          sourcePort: dg.port,
          localPort: boundPort ?? sock.port,
          isControlSocket: isControlPort,
        );
      }
    });
  }

  void _handleIncomingUdpDatagram(
    Uint8List data, {
    required String sourceAddress,
    required int sourcePort,
    required int localPort,
    required bool isControlSocket,
  }) {
    if (data.isEmpty) return;

    // 1. Porta JieLi 2224: fragmentos de 20 bytes (<BxHIII4x) ou JPEG completo
    if (localPort == L900ProtocolConfig.videoUdpPortSecondary ||
        localPort == 2224) {
      _videoRxCount++;
      _lastVideoPktAt = DateTime.now();
      final units = _jieli2224.feedDatagram(data);
      if (units.isNotEmpty) {
        for (final u in units) {
          _deliverVideoUnit(u);
        }
        return;
      }
      // Fallback caso o pacote na 2224 seja RTP/JPEG ou Annex-B direto
      final rtpUnits =
          _rtpReassembler.feedPacket(data, sourceTag: 'JieLi UDP:$localPort');
      if (rtpUnits.isNotEmpty) {
        for (final u in rtpUnits) {
          _deliverVideoUnit(u);
        }
        return;
      }
    }

    // 2. Porta JieLi 6666: RTP/JPEG (PT=26), RTP/H.264 (PT=96) ou JPEG completo
    if (localPort == L900ProtocolConfig.videoUdpPortPrimary ||
        localPort == 6666) {
      _videoRxCount++;
      _lastVideoPktAt = DateTime.now();
      final units =
          _rtpReassembler.feedPacket(data, sourceTag: 'JieLi UDP:$localPort');
      for (final u in units) {
        _deliverVideoUnit(u);
      }
      if (units.isNotEmpty) return;
    }

    // 3. Portas 8800/8801 (FLOW-UFO / BL60x 0x93 ou telemetria)
    if ((localPort == 8800 || localPort == 8801 || sourcePort == 1234) &&
        data[0] == 0x93) {
      final res = _bl60xReassembler.feedPacket(data);
      if (res.recognized) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        final targetPort = (localPort == 8801) ? 8801 : 8800;
        _bl60xLockedPort ??= targetPort;
        _bl60xLastFrameId = res.frameId;
        _bl60xLastFragMask = res.fragMask;
        _sendBl60xAckIfDue(targetPort);
        if (res.completedJpeg != null) {
          _deliverVideoUnit(DecodedVideoUnit(
            kind: VideoPayloadKind.jpeg,
            data: res.completedJpeg!,
            transportTag: 'FLOW-UFO BL60x UDP:$targetPort',
          ));
        }
        return;
      }
    }

    // 4. Porta diagnóstica 1234: pode carregar fluxo JPEG/RTP alternativo em alguns L900
    if (localPort == 1234 && data.length > 20) {
      final units = _jieli2224.feedDatagram(data);
      if (units.isNotEmpty) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        for (final u in units) {
          _deliverVideoUnit(u);
        }
        return;
      }
      final rtpUnits = _rtpReassembler.feedPacket(data, sourceTag: 'UDP:1234');
      if (rtpUnits.isNotEmpty) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        for (final u in rtpUnits) {
          _deliverVideoUnit(u);
        }
        return;
      }
    }

    // 5. Telemetria UDP (FH>, 0x66..0x99, CooingDV 7099, CooingDV JieLi 2228)
    final parsed = L900TelemetryParser.parseUdp(data);
    if (parsed.hasUpdate) {
      _applyParsedTelemetry(parsed);
      return;
    }

    // 6. Último recurso: verifica se algum pacote na porta de controle/escuta contém JPEG bruto
    if (data.length > 64) {
      final rtpUnits = _rtpReassembler.feedPacket(data, sourceTag: 'UDP:$localPort');
      if (rtpUnits.isNotEmpty) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        for (final u in rtpUnits) {
          _deliverVideoUnit(u);
        }
        return;
      }
    }

    if (isControlSocket || localPort == 3456 || localPort == 3457) {
      _lastTelemetryRxAt = DateTime.now();
      _telemetryRxCount++;
      if (_telemetryRxCount % 5 == 1) _emitDiagnostics();
    }
  }

  void _applyParsedTelemetry(ParsedDroneTelemetry p) {
    _telemetryRxCount++;
    _lastTelemetryRxAt = DateTime.now();

    if (p.sourceTag != null && p.sourceTag!.isNotEmpty) {
      if (!_detectedFamily.contains('JieLi') && p.sourceTag!.contains('FH')) {
        _detectedFamily = p.sourceTag!;
      }
    }

    final nextAlt = p.altitudeMeters ?? _telemetry.altitudeMeters;
    final nextBatt = p.batteryPercent ?? _telemetry.batteryPercent;
    final nextVolt = p.batteryVoltage ?? _telemetry.batteryVoltage;
    final nextSats = p.satellites ?? _telemetry.satellites;
    final nextArmed = p.isMotorsArmed ??
        (nextAlt >= 0.4 ? true : _telemetry.isMotorsArmed);

    DroneFlightState nextState = _telemetry.flightState;
    if (p.isRthActive == true) {
      nextState = DroneFlightState.rthActive;
    } else if (p.isLanding == true) {
      nextState = DroneFlightState.landing;
    } else if (nextArmed) {
      if (nextState == DroneFlightState.disconnected ||
          nextState == DroneFlightState.readyToFly) {
        nextState = DroneFlightState.inFlight;
      }
    } else if (nextState == DroneFlightState.disconnected) {
      nextState = DroneFlightState.readyToFly;
    }

    final drainRate = nextArmed ? 0.085 : 0.005;
    final estSec = nextArmed
        ? ((nextBatt / 0.085).round().clamp(0, 1500))
        : ((nextBatt * 12).round().clamp(0, 1500));

    _telemetry = _telemetry.copyWith(
      isConnected: true,
      flightState: nextState,
      altitudeMeters: nextAlt,
      distanceToHomeMeters:
          p.distanceToHomeMeters ?? _telemetry.distanceToHomeMeters,
      horizontalSpeedMs: p.horizontalSpeedMs ?? _telemetry.horizontalSpeedMs,
      verticalSpeedMs: p.verticalSpeedMs ?? _telemetry.verticalSpeedMs,
      latitude: p.latitude ?? _telemetry.latitude,
      longitude: p.longitude ?? _telemetry.longitude,
      yawDeg: p.yawDeg ?? _telemetry.yawDeg,
      satellites: nextSats,
      batteryPercent: nextBatt,
      batteryVoltage: nextVolt,
      estimatedRemainingFlightSec: estSec,
      drainRatePercentPerSec: drainRate,
      isMotorsArmed: nextArmed,
      headlessMode: p.headlessMode ?? _telemetry.headlessMode,
      wifiSignalPercent: _rssiToPercent(_wifiInfo.rssi),
      wifiRssiDbm: _wifiInfo.rssi,
    );
    _lastSentSatsHint = nextSats;
    _emitTelemetry();
    if (_telemetryRxCount % 4 == 1) _emitDiagnostics();
  }

  /// Entrega quadro JPEG direto ou decodifica H.264/H.265 via decodificador nativo.
  Future<void> _deliverVideoUnit(DecodedVideoUnit unit) async {
    if (_disposed) return;

    if (unit.kind == VideoPayloadKind.jpeg) {
      _onDecodedJpegFrame(unit.data, unit.transportTag);
      return;
    }

    final decoded = await _h264Decoder.decodeAnnexB(
      unit.data,
      isHevc: unit.kind == VideoPayloadKind.h265AnnexB,
    );
    if (decoded != null && decoded.length > 100 && !_disposed) {
      _onDecodedJpegFrame(decoded, unit.transportTag);
    }
  }

  void _onDecodedJpegFrame(Uint8List jpeg, String transportTag) {
    if (_disposed || jpeg.length < 100) return;
    final isFirstFrame = _decodedFramesCount == 0;
    _decodedFramesCount++;
    _lastVideoFrameAt = DateTime.now();
    _activeVideoTransport = transportTag;
    _cameraStatusText = 'Vídeo ativo ($transportTag)';

    if (!_videoController.isClosed) {
      _videoController.add(jpeg);
    }

    if (isFirstFrame) {
      // Encerra probes paralelos de outras famílias assim que o stream real estabilizar
      _stopSecondaryVideoClients(exceptTag: transportTag);
      _emitDiagnostics();
    } else if (_decodedFramesCount % 30 == 0) {
      _emitDiagnostics();
    }
  }

  // ==================== DESCOBERTA MULTI-TRANSPORTE DA CÂMERA ====================

  void _startCameraDiscovery() {
    _cameraEscalationTimer?.cancel();
    _fallbackProbesStarted = false;
    _ctpAttemptIndex = 0;
    _jieliStreamRequested = false;
    _jieliVideoParamSeen = false;

    final prof = L900ProtocolConfig.activeProfile;
    if (prof == L900ProtocolProfile.flowUfo) {
      _activeVideoTransport = 'FLOW-UFO UDP:8800/8801';
      _cameraStatusText = 'Sondando câmera FLOW-UFO (8800/8801)...';
      _startFlowBl60xProbe();
      return;
    }
    if (prof == L900ProtocolProfile.lewei5G) {
      _activeVideoTransport = 'Lewei TCP:7060';
      _cameraStatusText = 'Conectando câmera Lewei TCP:7060...';
      _startLeweiClient();
      return;
    }
    if (prof == L900ProtocolProfile.cooingDv) {
      _activeVideoTransport = 'CooingDV RTSP :7070 / UDP:2228';
      _cameraStatusText = 'Conectando câmera CooingDV / KY-UFO...';
      _startRtspProbes();
      _startCooingDvJieliUdpHandshake();
      return;
    }

    // Padrão RxDrone / Fullhan / AutoDetect: inicia JieLi CTP TCP:3333 primeiro!
    _activeVideoTransport = 'JieLi CTP TCP:3333';
    _cameraStatusText = 'Conectando câmera JieLi (TCP:3333 -> UDP:2224/6666)...';
    _connectJieliCtpVideo();

    // Escalonamento inteligente se nenhum frame chegar nos primeiros segundos
    _cameraEscalationTimer = Timer.periodic(
      const Duration(milliseconds: 2500),
      (_) => _checkAndEscalateCameraDiscovery(),
    );
  }

  Future<void> _connectJieliCtpVideo({
    String accessVer = '25',
    int format = 0,
  }) async {
    if (_disposed) return;
    _jieliAccessVer = accessVer;
    _jieliFormat = format;
    _jieliStreamRequested = false;
    _jieliVideoParamSeen = false;

    try {
      await _ctpSocket?.close();
    } catch (_) {}
    _ctpSocket = null;
    _ctpParser.clear();

    try {
      final addr = InternetAddress(_resolvedDroneIp);
      final sock = await Socket.connect(
        addr,
        L900ProtocolConfig.ctpTcpPort,
        timeout: const Duration(seconds: 2),
      );
      if (_disposed) {
        await sock.close();
        return;
      }
      _ctpSocket = sock;
      _detectedFamily = 'RxDrone FH< + JieLi CTP:3333';
      _cameraStatusText = 'Negociando stream JieLi (ver:$accessVer fmt:$format)...';
      _emitDiagnostics();

      sock.listen(
        _onJieliCtpBytes,
        onError: (_) => _scheduleJieliReconnect(),
        onDone: () => _scheduleJieliReconnect(),
      );

      // 1. APP_ACCESS (type:"0" padrão JieLi DVRunning/SkyCam)
      _sendJieliCtp(
        'APP_ACCESS',
        '{"op":"PUT","param":{"type":"0","ver":"$accessVer"}}',
      );

      // 2. Aguarda até 750ms pela resposta VIDEO_PARAM / KEEP_ALIVE_INTERVAL antes do OPEN_RT_STREAM
      await Future.delayed(const Duration(milliseconds: 750));
      if (_disposed || _ctpSocket != sock) return;

      // 3. DATE_TIME obrigatório em vários firmwares AC79 antes de abrir vídeo
      _sendJieliCtp(
        'DATE_TIME',
        '{"op":"PUT","param":{"date":"${L900ProtocolConfig.formatJieliDate()}"}}',
      );

      // 4. Keep-alive inicial + OPEN_RT_STREAM
      _sendJieliCtpKeepalive();
      _sendOpenRtStream();

      _ctpKeepaliveTimer?.cancel();
      _ctpKeepaliveTimer = Timer.periodic(
        Duration(seconds: _jieliKeepaliveSec),
        (_) => _sendJieliCtpKeepalive(),
      );
    } catch (_) {
      // TCP:3333 indisponível neste modelo de drone -> ativa probes alternativos imediatamente!
      if (!_disposed && !_fallbackProbesStarted) {
        _startFallbackCameraProbes();
      }
    }
  }

  void _onJieliCtpBytes(Uint8List chunk) {
    _rxCount++;
    _lastTelemetryRxAt = DateTime.now();
    final msgs = _ctpParser.feed(chunk);
    for (final msg in msgs) {
      if (msg.topic == 'VIDEO_PARAM') {
        final w = int.tryParse('${msg.params['w'] ?? ''}');
        final h = int.tryParse('${msg.params['h'] ?? ''}');
        final fps = int.tryParse('${msg.params['fps'] ?? ''}');
        final fmt = int.tryParse('${msg.params['format'] ?? ''}');
        if (w != null && w >= 160 && w <= 4096) _jieliWidth = w;
        if (h != null && h >= 120 && h <= 2160) _jieliHeight = h;
        if (fps != null && fps >= 5 && fps <= 120) _jieliFps = fps;
        if (fmt != null && (fmt == 0 || fmt == 1)) _jieliFormat = fmt;
        _jieliVideoParamSeen = true;
        if (_jieliStreamRequested && _lastVideoPktAt == null) {
          _sendOpenRtStream();
        }
      } else if (msg.topic == 'KEEP_ALIVE_INTERVAL') {
        var ms = int.tryParse('${msg.params['timeout'] ?? ''}') ?? 20000;
        if (ms < 1000) ms *= 1000;
        _jieliKeepaliveSec = (ms ~/ 4000).clamp(2, 7);
        _ctpKeepaliveTimer?.cancel();
        _ctpKeepaliveTimer = Timer.periodic(
          Duration(seconds: _jieliKeepaliveSec),
          (_) => _sendJieliCtpKeepalive(),
        );
      } else if (msg.topic == 'APP_ACCESS') {
        _cameraStatusText = 'JieLi APP_ACCESS aceito • Abrindo vídeo...';
      }

      final tel = L900TelemetryParser.parseCtpMessage(msg);
      if (tel.hasUpdate) {
        _applyParsedTelemetry(tel);
      }
    }
    _emitDiagnostics();
  }

  void _sendJieliCtp(String topic, String json) {
    try {
      _ctpSocket?.add(L900ProtocolConfig.buildJieliCtpFrame(topic, json));
      _txCount++;
    } catch (_) {}
  }

  void _sendJieliCtpKeepalive() {
    _sendJieliCtp(
      'CTP_KEEP_ALIVE',
      _jieliAccessVer == '2' ? '{"op":"PUT","param":{}}' : '{"op":"PUT"}',
    );
  }

  void _sendOpenRtStream() {
    final w = _jieliVideoParamSeen
        ? _jieliWidth
        : (_hdMode && _ctpAttemptIndex == 2 ? 1280 : 640);
    final h = _jieliVideoParamSeen
        ? _jieliHeight
        : (_hdMode && _ctpAttemptIndex == 2 ? 720 : 480);
    final camSuffix = _useDownwardCam ? ',"cam":"1"' : '';
    _sendJieliCtp(
      'OPEN_RT_STREAM',
      '{"op":"PUT","param":{"w":"$w","h":"$h","fps":"$_jieliFps","format":"$_jieliFormat"$camSuffix}}',
    );
    _jieliStreamRequested = true;
    _cameraStatusText =
        'OPEN_RT_STREAM enviado (${w}x$h@${_jieliFps}fps fmt:$_jieliFormat)';
    _emitDiagnostics();
  }

  void _scheduleJieliReconnect() {
    _ctpKeepaliveTimer?.cancel();
    _ctpSocket = null;
  }

  void _checkAndEscalateCameraDiscovery() {
    if (_disposed) return;

    // Se já estamos recebendo frames recentemente, nada a escalar
    final hasFreshVideo = _lastVideoFrameAt != null &&
        DateTime.now().difference(_lastVideoFrameAt!).inSeconds < 4;
    if (hasFreshVideo) return;

    // Se já recebeu vídeo antes mas caiu > 5s, reenvia OPEN_RT_STREAM / probe
    if (_decodedFramesCount > 0 &&
        _lastVideoFrameAt != null &&
        DateTime.now().difference(_lastVideoFrameAt!).inSeconds >= 5) {
      _cameraStatusText = 'Sinal da câmera interrompido • Reabrindo stream...';
      if (_ctpSocket != null) {
        _sendOpenRtStream();
      } else {
        _connectJieliCtpVideo(accessVer: _jieliAccessVer, format: _jieliFormat);
      }
      _emitDiagnostics();
      return;
    }

    // Ainda sem nenhum frame decodificado -> percorre variantes reais JieLi + fallbacks
    _ctpAttemptIndex++;
    if (_ctpAttemptIndex == 1) {
      // Sky Cam / com.rcfpv.rxdrone variante confirmada: ver="2" com 640x480
      _connectJieliCtpVideo(accessVer: '2', format: 0);
      if (!_fallbackProbesStarted) {
        _startFallbackCameraProbes();
      }
    } else if (_ctpAttemptIndex == 2) {
      // Tenta 1280x720 JPEG ou ver="20100"
      _connectJieliCtpVideo(accessVer: '20100', format: 0);
    } else if (_ctpAttemptIndex == 3) {
      // Alguns lotes JieLi AC79 só entregam vídeo com format="1" (H.264)
      _connectJieliCtpVideo(accessVer: '25', format: 1);
    } else {
      // Cicla periodicamente caso o usuário tenha conectado ao Wi-Fi depois de abrir a tela
      _ctpAttemptIndex = 0;
      _connectJieliCtpVideo(accessVer: '25', format: 0);
    }
  }

  void _startFallbackCameraProbes() {
    if (_fallbackProbesStarted || _disposed) return;
    _fallbackProbesStarted = true;
    _cameraStatusText =
        'Sondando protocolos alternativos (FLOW 8800, RTSP 7070/554, HTTP 8080, Lewei 7060)...';
    _emitDiagnostics();

    _startFlowBl60xProbe();
    _startCooingDvJieliUdpHandshake();
    _startRtspProbes();
    _startHttpMjpegProbes();
    _startLeweiClient();
  }

  void _startFlowBl60xProbe() {
    _flowProbeTimer?.cancel();
    _flowProbeTimer = Timer.periodic(
      const Duration(milliseconds: 220),
      (_) {
        if (_disposed) return;
        final hasFreshJieli = _decodedFramesCount > 0 &&
            _activeVideoTransport.contains('JieLi');
        if (hasFreshJieli) return;

        final addr = InternetAddress(_resolvedDroneIp);
        if (_bl60xLockedPort == null) {
          _controlSocket?.send(const [0xEF, 0x00, 0x04, 0x00], addr, 8800);
          _udpListeners[8801]?.send(const [0xEF, 0x00, 0x04, 0x00], addr, 8801);
          _txCount += 2;
        } else {
          _sendBl60xAckIfDue(_bl60xLockedPort!);
        }
      },
    );
  }

  void _sendBl60xAckIfDue(int port) {
    final now = DateTime.now();
    final intervalMs = (port == 8801) ? 50 : 25;
    if (_lastBl60xAckAt != null &&
        now.difference(_lastBl60xAckAt!).inMilliseconds < intervalMs) {
      return;
    }
    _lastBl60xAckAt = now;
    final ack = L900ProtocolConfig.buildFlowBl60xAck(
      _bl60xLastFrameId,
      _bl60xLastFragMask,
      cameraIndex: _bl60xCamIdx,
    );
    final sock = _udpListeners[port] ?? _controlSocket;
    sock?.send(ack, InternetAddress(_resolvedDroneIp), port);
    _txCount++;
  }

  void _startCooingDvJieliUdpHandshake() {
    final addr = InternetAddress(_resolvedDroneIp);
    final sock = _udpListeners[2228] ?? _controlSocket;
    if (sock == null) return;

    sock.send(
      L900ProtocolConfig.buildJieliCtpFrame(
          'CONTROL_MODE', '{"op":"PUT","param":{"state":"1"}}'),
      addr,
      2228,
    );
    sock.send(
      L900ProtocolConfig.buildJieliCtpFrame(
          'APP_ACCESS', '{"op":"PUT","param":{"type":"1","ver":"1.0"}}'),
      addr,
      2228,
    );
    sock.send(
      L900ProtocolConfig.buildJieliCtpFrame(
        'DATE_TIME',
        '{"op":"PUT","param":{"date":"${L900ProtocolConfig.formatJieliDate()}"}}',
      ),
      addr,
      2228,
    );
    sock.send(
      L900ProtocolConfig.buildJieliCtpFrame(
        'OPEN_RT_STREAM',
        '{"op":"PUT","param":{"w":"640","h":"480","fps":"25","format":"0"}}',
      ),
      addr,
      2228,
    );
    _txCount += 4;
  }

  void _startRtspProbes() {
    for (final c in _rtspClients) {
      c.close();
    }
    _rtspClients.clear();

    final endpoints = <(int, String, bool)>[
      (7070, '/webcam', true), // KY UFO / CooingDV + 7099 heartbeat
      (554, '/live', false),
      (554, '/ch00', false),
      (8554, '/live', false),
    ];

    for (final ep in endpoints) {
      final client = RtspStreamClient(
        host: _resolvedDroneIp,
        port: ep.$1,
        path: ep.$2,
        send7099Heartbeat: ep.$3,
        onUnit: (u) => _deliverVideoUnit(u),
        onConnected: (tag) {
          _detectedFamily = tag;
          _emitDiagnostics();
        },
      );
      _rtspClients.add(client);
      client.start();
    }
  }

  void _startHttpMjpegProbes() {
    for (final c in _httpClients) {
      c.close();
    }
    _httpClients.clear();

    final endpoints = <(int, String)>[
      (8080, '/?action=stream'),
      (8080, '/video'),
      (8080, '/mjpeg'),
    ];
    for (final ep in endpoints) {
      final client = HttpMjpegClient(
        host: _resolvedDroneIp,
        port: ep.$1,
        path: ep.$2,
        onUnit: (u) => _deliverVideoUnit(u),
        onConnected: (tag) {
          _detectedFamily = tag;
          _emitDiagnostics();
        },
      );
      _httpClients.add(client);
      client.start();
    }
  }

  void _startLeweiClient() {
    _leweiClient?.close();
    _leweiClient = LeweiTcpClient(
      host: _resolvedDroneIp,
      port: 7060,
      onUnit: (u) => _deliverVideoUnit(u),
      onConnected: (tag) {
        _detectedFamily = tag;
        _emitDiagnostics();
      },
    )..start();
  }

  void _stopSecondaryVideoClients({required String exceptTag}) {
    if (!exceptTag.contains('FLOW-UFO')) {
      _flowProbeTimer?.cancel();
      _flowProbeTimer = null;
    }
    if (!exceptTag.contains('RTSP')) {
      for (final c in _rtspClients) {
        c.close();
      }
      _rtspClients.clear();
    }
    if (!exceptTag.contains('HTTP')) {
      for (final c in _httpClients) {
        c.close();
      }
      _httpClients.clear();
    }
    if (!exceptTag.contains('Lewei')) {
      _leweiClient?.close();
      _leweiClient = null;
    }
  }

  // ==================== TELEMETRIA CONTÍNUA & WI-FI WATCHDOG ====================

  Future<void> _periodicLiveRefresh() async {
    if (_disposed) return;

    final info = await WifiNetworkBridge.getWifiInfo(
      bindFirst: !_wifiInfo.boundToWifi,
    );
    _wifiInfo = info;

    final newTargetIp = _resolveTargetDroneIp(info);
    if (newTargetIp.isNotEmpty && newTargetIp != _resolvedDroneIp) {
      _resolvedDroneIp = newTargetIp;
      if (!L900ProtocolConfig.manualEndpointOverride) {
        L900ProtocolConfig.droneIp = newTargetIp;
      }
      // Gateway mudou (ex: usuário conectou ao Wi-Fi do drone depois de entrar no app) -> re-negocia câmera!
      _decodedFramesCount = 0;
      _startCameraDiscovery();
    }

    // Recalcula tempo estimado de voo e mantém RSSI / sinais atualizados continuamente na UI
    if (_fallbackProbesStarted ||
        L900ProtocolConfig.activeProfile == L900ProtocolProfile.cooingDv) {
      _udpListeners[2228]?.send(
        L900ProtocolConfig.buildJieliCtpFrame(
            'CTP_KEEP_ALIVE', '{"op":"PUT"}'),
        InternetAddress(_resolvedDroneIp),
        2228,
      );
      _txCount++;
    }

    final estSec = _telemetry.isMotorsArmed
        ? ((_telemetry.batteryPercent / 0.085).round().clamp(0, 1500))
        : ((_telemetry.batteryPercent * 12).round().clamp(0, 1500));

    _telemetry = _telemetry.copyWith(
      isConnected: true,
      wifiSignalPercent: _rssiToPercent(info.rssi),
      wifiRssiDbm: info.rssi,
      estimatedRemainingFlightSec: estSec,
      satellites: _lastSentSatsHint > 0
          ? _lastSentSatsHint
          : _telemetry.satellites,
    );
    _emitTelemetry();
    _emitDiagnostics();
  }

  void _transmitControlTick() {
    if (_controlSocket == null || _disposed) return;

    int toByte(double v) =>
        (128 + (v.clamp(-1.0, 1.0) * 127)).round().clamp(0, 255);

    final addr = InternetAddress(_resolvedDroneIp);
    final prof = L900ProtocolConfig.activeProfile;

    if (prof == L900ProtocolProfile.rxDroneFhGps ||
        prof == L900ProtocolProfile.fullhanVison ||
        prof == L900ProtocolProfile.autoDetect) {
      final pkt = L900ProtocolConfig.buildFhRockerPacket(
        roll: toByte(_lastInput.roll),
        pitch: toByte(_lastInput.pitch),
        throttle: toByte(_lastInput.throttle),
        yaw: toByte(_lastInput.yaw),
      );
      _controlSocket?.send(pkt, addr, L900ProtocolConfig.controlUdpPort);
      _txCount++;
    } else if (prof == L900ProtocolProfile.lewei5G) {
      final pkt = L900ProtocolConfig.buildS2xControlPacket(
        roll: toByte(_lastInput.roll),
        pitch: toByte(_lastInput.pitch),
        throttle: toByte(_lastInput.throttle),
        yaw: toByte(_lastInput.yaw),
        flags: _lastInput.headless ? 0x10 : 0x00,
      );
      _controlSocket?.send(pkt, addr, 40000);
      _txCount++;
    } else if (prof == L900ProtocolProfile.cooingDv) {
      final pkt = L900ProtocolConfig.buildCooingDvControlPacket(
        roll: toByte(_lastInput.roll),
        pitch: toByte(_lastInput.pitch),
        throttle: toByte(_lastInput.throttle),
        yaw: toByte(_lastInput.yaw),
        flags: _lastInput.headless ? 0x10 : 0x00,
      );
      _controlSocket?.send(pkt, addr, 7099);
      _txCount++;
    }

    if (_txCount % 30 == 1) _emitDiagnostics();
  }

  /// Envia um comando GPS `FH<` de 8 bytes repetido 6 vezes (~240ms) como no RxDrone
  Future<void> _sendFhCommandBurst(int funcPosi, int funcData) async {
    if (_controlSocket == null || _disposed) return;
    final pkt = L900ProtocolConfig.buildFhCommandPacket(funcPosi, funcData);
    final addr = InternetAddress(_resolvedDroneIp);
    for (int i = 0; i < 6; i++) {
      _controlSocket?.send(pkt, addr, L900ProtocolConfig.controlUdpPort);
      _txCount++;
      await Future.delayed(const Duration(milliseconds: 40));
    }
    _emitDiagnostics();
  }

  int _rssiToPercent(int rssi) {
    if (rssi >= -45) return 99;
    if (rssi <= -95) return 15;
    return (((rssi + 95) / 50.0) * 85 + 15).round().clamp(15, 99);
  }

  void _emitTelemetry() {
    if (!_telemetryController.isClosed && !_disposed) {
      _telemetryController.add(_telemetry);
    }
  }

  void _emitDiagnostics() {
    if (!_diagController.isClosed && !_disposed) {
      _diagController.add(currentDiagnostics);
    }
  }

  Future<void> _cleanupTransport({bool keepControllers = false}) async {
    _controlTimer?.cancel();
    _controlTimer = null;
    _ctpKeepaliveTimer?.cancel();
    _ctpKeepaliveTimer = null;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _cameraEscalationTimer?.cancel();
    _cameraEscalationTimer = null;
    _flowProbeTimer?.cancel();
    _flowProbeTimer = null;
    _autonomousTimer?.cancel();
    _autonomousTimer = null;

    if (_ctpSocket != null) {
      try {
        _ctpSocket?.add(
          L900ProtocolConfig.buildJieliCtpFrame(
            'CLOSE_RT_STREAM',
            '{"op":"PUT","param":{"status":"1"}}',
          ),
        );
      } catch (_) {}
      try {
        await _ctpSocket?.close();
      } catch (_) {}
      _ctpSocket = null;
    }

    for (final c in _rtspClients) {
      await c.close();
    }
    _rtspClients.clear();

    for (final c in _httpClients) {
      await c.close();
    }
    _httpClients.clear();

    await _leweiClient?.close();
    _leweiClient = null;

    _controlSocket?.close();
    _controlSocket = null;
    for (final s in _udpListeners.values) {
      s.close();
    }
    _udpListeners.clear();

    _jieli2224.reset();
    _rtpReassembler.reset();
    _bl60xReassembler.reset();
    _ctpParser.clear();
    await _h264Decoder.reset();

    if (!keepControllers) {
      await WifiNetworkBridge.unbindWifi();
    }
  }

  @override
  Future<void> disconnect() async {
    await _cleanupTransport(keepControllers: false);
    _telemetry = _telemetry.copyWith(
      isConnected: false,
      flightState: DroneFlightState.disconnected,
    );
    _emitTelemetry();
    _emitDiagnostics();
  }

  @override
  void sendControl(ControlInput input) {
    _lastInput = input;
  }

  @override
  Future<void> takeoff() async {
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
    _emitTelemetry();
  }

  @override
  Future<void> land() async {
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataLand,
    );
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.landing);
    _emitTelemetry();
  }

  @override
  Future<void> triggerRth() async {
    await _sendFhCommandBurst(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataRth,
    );
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.rthActive);
    _emitTelemetry();
  }

  @override
  Future<void> cancelRth() async {
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.inFlight);
    _emitTelemetry();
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
    _emitTelemetry();
  }

  @override
  Future<void> setHeadless(bool enabled) async {
    _telemetry = _telemetry.copyWith(headlessMode: enabled);
    _emitTelemetry();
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
    _emitTelemetry();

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
    _emitTelemetry();
  }

  @override
  Future<void> updateFollowMeTarget({
    required double phoneLat,
    required double phoneLng,
    required double minDistanceMeters,
    required double targetAltitudeMeters,
  }) async {
    _telemetry =
        _telemetry.copyWith(flightState: DroneFlightState.followMeActive);
    _emitTelemetry();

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
    _emitTelemetry();
  }

  @override
  Future<void> startWaypoints(List<WaypointItem> waypoints) async {
    if (waypoints.isEmpty) return;
    _telemetry =
        _telemetry.copyWith(flightState: DroneFlightState.waypointsActive);
    _emitTelemetry();
  }

  @override
  Future<void> pauseWaypoints() async {
    _autonomousTimer?.cancel();
    _lastInput = const ControlInput();
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.inFlight);
    _emitTelemetry();
  }

  @override
  Future<void> cancelWaypoints() async {
    await pauseWaypoints();
  }

  @override
  Future<void> capturePhoto() async {
    _sendJieliCtp('PHOTO_CTRL', '{"op":"PUT"}');
  }

  @override
  Future<void> toggleVideoRecording(bool start) async {
    _sendJieliCtp(
      'VIDEO_CTRL',
      '{"op":"PUT","param":{"status":"${start ? 1 : 0}"}}',
    );
    _telemetry = _telemetry.copyWith(isRecording: start);
    _emitTelemetry();
  }

  @override
  Future<void> setGimbalTilt(double degrees) async {
    _telemetry = _telemetry.copyWith(gimbalTiltDeg: degrees.clamp(-90.0, 0.0));
    _emitTelemetry();
  }

  @override
  Future<void> switchCamera(bool useDownwardCamera) async {
    _useDownwardCam = useDownwardCamera;
    _bl60xCamIdx = useDownwardCamera ? 1 : 0;

    if (_ctpSocket != null) {
      _sendOpenRtStream();
    }

    // CooingDV / KY-UFO switch camera (0x06 0x01 / 0x02)
    final camByte = useDownwardCamera ? 0x02 : 0x01;
    final addr = InternetAddress(_resolvedDroneIp);
    _controlSocket?.send([0x06, camByte], addr, 7099);
    _udpListeners[2228]?.send(
      L900ProtocolConfig.buildJieliCtpFrame(
        'SWITCH_CAMERA',
        '{"op":"PUT","param":{"cam":"$camByte"}}',
      ),
      addr,
      2228,
    );
    _txCount += 2;
  }

  @override
  void dispose() {
    _disposed = true;
    _h264Decoder.dispose();
    _cleanupTransport(keepControllers: false);
    _telemetryController.close();
    _videoController.close();
    _diagController.close();
  }
}

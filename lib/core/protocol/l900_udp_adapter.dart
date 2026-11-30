import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import '../managers/storage_manager.dart';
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
  final String telemetryProtocol;
  final bool boundToWifi;
  final int packetsSent;
  final int packetsReceived;
  final int rawTelemetryPackets;
  final int videoPacketsReceived;
  final int decodedFrames;
  final String activeVideoTransport;
  final String savedDefaultLabel;
  final String statusText;
  final String cameraStatusText;
  final List<String> recentRxHex;
  final bool wifiDisconnected;

  const L900LinkDiagnostics({
    this.ssid = '',
    this.localIp = '',
    this.droneIp = '192.168.80.1',
    this.detectedFamily = 'AutoDetect Multi-Porta',
    this.telemetryProtocol = 'Sondando (HY 0x58 / FH> / WS / CTP)',
    this.boundToWifi = false,
    this.packetsSent = 0,
    this.packetsReceived = 0,
    this.rawTelemetryPackets = 0,
    this.videoPacketsReceived = 0,
    this.decodedFrames = 0,
    this.activeVideoTransport = 'Sondando câmera...',
    this.savedDefaultLabel = '',
    this.statusText = 'Desconectado',
    this.cameraStatusText = 'Aguardando vídeo',
    this.recentRxHex = const [],
    this.wifiDisconnected = false,
  });
}

/// Adaptador Wi-Fi 5G para LYZRC L900 / L900 Pro / HFun Pro / RX Drone:
/// - AutoDetect inteligente em múltiplas portas UDP/TCP/RTSP/HTTP com pacotes de ativação (wakeup)
/// - Salva automaticamente a porta/transporte que respondeu como padrão para conexões futuras
/// - Telemetria e controle contínuos (HY 0x68/0x58, FH< / FH>, WS 0xFFFD/0xFFFE, DA 0xA5, S2X, CooingDV, CTP)
/// - Decodificação nativa H.264/H.265 (MediaCodec Android / VideoToolbox iOS) + MJPEG/RTP
class L900UdpAdapter implements DroneProtocolAdapter {
  static const Set<int> _protectedVideoPorts = {
    80,
    554,
    2224,
    2225,
    2229,
    6666,
    7060,
    7070,
    8080,
    8554,
    8800,
    8801,
    8888,
    10900,
    50000,
  };

  static const Set<int> _telemetryControlPorts = {
    3456,
    3457,
    7080,
    7081,
    7099,
    40000,
  };

  final StorageManager _storage = StorageManager();

  final _telemetryController = StreamController<DroneTelemetry>.broadcast();
  final _videoController = StreamController<Uint8List>.broadcast();
  final _eventController = StreamController<DroneEventMessage>.broadcast();
  final _diagController = StreamController<L900LinkDiagnostics>.broadcast();

  RawDatagramSocket? _controlSocket;
  final Map<int, RawDatagramSocket> _udpListeners = {};
  final Map<int, RtpVideoReassembler> _portRtpReassemblers = {};
  Socket? _ctpSocket;
  Socket? _tcp6080Socket;

  final JieLiCtpStreamParser _ctpParser = JieLiCtpStreamParser();
  final JieLi2224FragmentReassembler _jieli2224 = JieLi2224FragmentReassembler();
  final JieLi2224FragmentReassembler _jieli2229 = JieLi2224FragmentReassembler();
  final Map<int, JieLi2224FragmentReassembler> _genericJieliReassemblers = {};
  final Bl60xFlowVideoReassembler _bl60xReassembler = Bl60xFlowVideoReassembler();
  final H264NativeDecoder _h264Decoder = H264NativeDecoder();

  final Map<int, JieLiTcpVideoClient> _jieliTcpClients = {};
  JieLiLegacyControlClient? _legacyJieliClient;
  final List<RtspStreamClient> _rtspClients = [];
  final List<HttpMjpegClient> _httpClients = [];
  LeweiTcpClient? _leweiClient;

  Timer? _controlTimer;
  Timer? _ctpKeepaliveTimer;
  Timer? _refreshTimer;
  Timer? _cameraEscalationTimer;
  Timer? _flowProbeTimer;
  Timer? _genericWakeupTimer;
  Timer? _autonomousTimer;
  Timer? _hyPulseTimer;

  ControlInput _lastInput = const ControlInput();
  DroneTelemetry _telemetry = const DroneTelemetry();

  String _resolvedDroneIp = L900ProtocolConfig.droneIp;
  WifiLinkInfo _wifiInfo = const WifiLinkInfo();
  String _initialConnectedSsid = '';
  int _activeControlPort = L900ProtocolConfig.controlUdpPort;
  // 'hy0x58' | 'fh' | 'ws' | 'da' | 's2x' | 'cooing' | 'ctp'
  String _activeControlProtocol = 'hy0x58';
  bool _protocolLocked = false;
  String _detectedTelemetryProtocol = 'Sondando (HY 0x58 / FH> / WS / CTP)';

  // Estado de flags do protocolo HY (`0x68 0x01 0x0D` + `0x68 0x0B 0x08`)
  int _hyFlag0 = 0;
  int _hyFlag1 = 0;
  int _hyFlag3 = 0;
  int _hyModeR = 0;
  bool _hyFlipModeByte = false;

  final List<String> _recentRxHex = [];

  int _txCount = 0;
  int _rxCount = 0;
  int _telemetryRxCount = 0;
  int _videoRxCount = 0;
  int _decodedFramesCount = 0;
  bool _disposed = false;
  bool _connecting = false;
  bool _hdMode = true;
  bool _useDownwardCam = false;
  bool _wifiDisconnected = false;
  bool _hadLiveDroneTraffic = false;

  DateTime? _lastTelemetryRxAt;
  DateTime? _lastVideoFrameAt;
  DateTime? _lastVideoPktAt;
  DateTime? _lastAnyDroneTrafficAt;

  String _detectedFamily = 'AutoDetect Multi-Porta';
  String _activeVideoTransport = 'Iniciando...';
  String _cameraStatusText = 'Buscando stream de vídeo...';
  LearnedDroneEndpoint? _learnedDefault;
  bool _savedCurrentSessionWinner = false;
  int? _lockedGenericUdpPort;

  // Estado JieLi CTP (`RxDrone 1.0.34`: ver="34", format=1 H.264 ou dev_desc.txt)
  int _jieliWidth = 1280;
  int _jieliHeight = 720;
  int _jieliFps = 30;
  int _jieliKeepaliveSec = 4;
  String _jieliAccessVer = '34';
  int _jieliFormat = 1;
  int _jieliNetMode = 0; // 0 = TCP (2229/2224/2225), 1 = UDP (2229)
  bool _jieliUseFixStream = false;
  bool _jieliAccessAcked = false;
  bool _jieliVideoParamSeen = false;
  bool _jieliStreamRequested = false;
  Completer<void>? _jieliAccessCompleter;
  int _ctpAttemptIndex = 0;

  // Estado FLOW-UFO / BL60x
  int? _bl60xLockedPort;
  int _bl60xLastFrameId = 0;
  int _bl60xLastFragMask = 0;
  int _bl60xCamIdx = 0;
  DateTime? _lastBl60xAckAt;

  // Controle de escalonamento de probes e estado de eventos RxDrone
  bool _fallbackProbesStarted = false;
  bool _rawVideoHoldoffUsed = false;
  int _lastSentSatsHint = 0;
  int _wakeupTick = 0;
  List<int>? _rxIdBytes;
  bool _hasRealHomeCoords = false;
  bool _hasAppliedFhTelemetry = false;
  bool _prevGpsModeEnabled = false;
  bool _prevGpsLocationOk = false;
  bool? _gpsModeCandidate;
  int _gpsModeStreak = 0;
  bool _manualIndoorOverride = false;
  DateTime? _connectedAt;
  int _prevLowVoltageLevel = 0;
  bool _prevArmed = false;
  int _prevFlagBit1 = 0;
  bool _prevImuFailed = false;
  bool _prevMagFailed = false;
  bool _prevBaroFailed = false;
  bool _prevGpsFailed = false;
  bool _prevMagCalNeeded = false;
  final Map<String, DateTime> _recentEventTimes = {};

  @override
  Stream<DroneTelemetry> get telemetryStream => _telemetryController.stream;

  @override
  Stream<Uint8List> get videoFrameStream => _videoController.stream;

  @override
  Stream<DroneEventMessage> get eventStream => _eventController.stream;

  Stream<L900LinkDiagnostics> get diagnosticsStream => _diagController.stream;

  L900LinkDiagnostics get currentDiagnostics {
    final telemetryFresh = _lastTelemetryRxAt != null &&
        DateTime.now().difference(_lastTelemetryRxAt!).inSeconds <= 6;
    final videoFresh = _lastVideoFrameAt != null &&
        DateTime.now().difference(_lastVideoFrameAt!).inSeconds <= 5;

    String status;
    if (_wifiDisconnected) {
      status = 'Wi-Fi do drone desconectado';
    } else if (_rxCount == 0) {
      status = 'Wi-Fi conectado ($_resolvedDroneIp) • Sondando portas do drone...';
    } else if (videoFresh && telemetryFresh) {
      status = 'Conectado ($_detectedTelemetryProtocol) • Telemetria e Vídeo ativos';
    } else if (videoFresh) {
      status = 'Câmera ativa ($_activeVideoTransport) • Aguardando telemetria GPS';
    } else if (telemetryFresh) {
      status = 'Telemetria ativa ($_detectedTelemetryProtocol) • $_cameraStatusText';
    } else {
      status = 'Pacotes RX: $_rxCount • Reconectando telemetria/vídeo...';
    }

    final savedLabel = _learnedDefault != null &&
            _learnedDefault!.videoLabel.isNotEmpty
        ? '${_learnedDefault!.videoLabel} (${_learnedDefault!.droneIp})'
        : '';

    return L900LinkDiagnostics(
      ssid: _wifiInfo.ssid,
      localIp: _wifiInfo.localIp,
      droneIp: _resolvedDroneIp,
      detectedFamily: _detectedFamily,
      telemetryProtocol: _detectedTelemetryProtocol,
      boundToWifi: _wifiInfo.boundToWifi,
      packetsSent: _txCount,
      packetsReceived: _rxCount,
      rawTelemetryPackets: _telemetryRxCount,
      videoPacketsReceived: _videoRxCount,
      decodedFrames: _decodedFramesCount,
      activeVideoTransport: _activeVideoTransport,
      savedDefaultLabel: savedLabel,
      statusText: status,
      cameraStatusText: _cameraStatusText,
      recentRxHex: List<String>.unmodifiable(_recentRxHex),
      wifiDisconnected: _wifiDisconnected,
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

  Future<void> clearLearnedDefault() async {
    _learnedDefault = null;
    await _storage.clearLearnedEndpoint();
    _emitDiagnostics();
  }

  @override
  Future<bool> connect() async {
    if (_disposed || _connecting) return _telemetry.isConnected;
    _connecting = true;
    try {
      await _cleanupTransport(keepControllers: true);

      // 1. Carrega padrão aprendido automaticamente em conexões anteriores
      _learnedDefault = await _storage.loadLearnedEndpoint();
      _savedCurrentSessionWinner = false;
      _lockedGenericUdpPort = null;
      _rawVideoHoldoffUsed = false;
      _rxIdBytes = null;
      _hasRealHomeCoords = false;
      _hasAppliedFhTelemetry = false;
      _prevGpsModeEnabled = false;
      _prevGpsLocationOk = false;
      _gpsModeCandidate = null;
      _gpsModeStreak = 0;
      _manualIndoorOverride = false;
      _connectedAt = DateTime.now();
      _prevLowVoltageLevel = 0;
      _prevArmed = false;
      _prevFlagBit1 = 0;
      _prevImuFailed = false;
      _prevMagFailed = false;
      _prevBaroFailed = false;
      _prevGpsFailed = false;
      _prevMagCalNeeded = false;
      _protocolLocked = false;
      _detectedTelemetryProtocol = 'Sondando (HY 0x58 / FH> / WS / CTP)';
      _hyFlag0 = 0;
      _hyFlag1 = 0;
      _hyFlag3 = 0;
      _hyModeR = 0;
      _hyFlipModeByte = false;
      _txCount = 0;
      _rxCount = 0;
      _telemetryRxCount = 0;
      _videoRxCount = 0;
      _decodedFramesCount = 0;
      _lastTelemetryRxAt = null;
      _lastVideoFrameAt = null;
      _lastVideoPktAt = null;
      _lastAnyDroneTrafficAt = null;
      _jieliAccessAcked = false;
      _jieliVideoParamSeen = false;
      _jieliStreamRequested = false;
      _jieliAccessCompleter = null;
      _ctpAttemptIndex = 0;
      _bl60xLockedPort = null;
      _bl60xLastFrameId = 0;
      _bl60xLastFragMask = 0;
      _fallbackProbesStarted = false;
      _lastSentSatsHint = 0;
      _wakeupTick = 0;
      _wifiDisconnected = false;
      _hadLiveDroneTraffic = false;
      _recentRxHex.clear();
      _recentEventTimes.clear();
      _telemetry = const DroneTelemetry();

      // 2. Vincula tráfego ao Wi-Fi do drone no Android e descobre IP do Gateway
      _wifiInfo = await WifiNetworkBridge.getWifiInfo(bindFirst: true);
      _initialConnectedSsid = _wifiInfo.ssid;
      _resolvedDroneIp = _resolveTargetDroneIp(_wifiInfo);
      if (!L900ProtocolConfig.manualEndpointOverride &&
          _resolvedDroneIp.isNotEmpty) {
        L900ProtocolConfig.droneIp = _resolvedDroneIp;
      }

      _activeControlPort = _resolveInitialControlPort();
      _activeControlProtocol = _resolveInitialControlProtocol();

      // 3. Abre TODOS os sockets UDP ANTES de enviar handshakes/wakeups
      _controlSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _controlSocket?.broadcastEnabled = true;
      _attachUdpDrainListener(_controlSocket!, isControlPort: true);

      final portsToBind = <int>{
        L900ProtocolConfig.controlUdpPort,
        _activeControlPort,
        3456,
        3457,
        7080,
        7081,
        ...L900ProtocolConfig.autoDetectVideoUdpPorts,
        40000,
      };
      for (final port in portsToBind) {
        await _bindFixedUdpPort(port);
      }

      // 3b. Conecta TCP 6080 em background para modelos com telemetria TCP (`protocol.t0`)
      unawaited(_connectTcp6080());

      // 4. Emite estado inicial com RSSI real do Wi-Fi
      _telemetry = _telemetry.copyWith(
        isConnected: true,
        flightState: DroneFlightState.readyToFly,
        wifiSignalPercent: _rssiToPercent(_wifiInfo.rssi),
        wifiRssiDbm: _wifiInfo.rssi,
      );
      _emitTelemetry();

      // 5. Inicializa GPS/telemetria FH< (`initGpsInfo` 0x64 + `requestGpsInfo` 0x65) + HY (`0x68`)
      unawaited(_sendFhInitHandshake());

      // 6. Loop de envio 20 Hz (50 ms) para controle & keepalive UDP
      _controlTimer?.cancel();
      _controlTimer = Timer.periodic(
        L900ProtocolConfig.controlLoopInterval,
        (_) => _transmitControlTick(),
      );
      _transmitControlTick();

      // 6. Loop periódico de atualização contínua de telemetria, RSSI Wi-Fi e watchdog
      _refreshTimer?.cancel();
      _refreshTimer = Timer.periodic(
        const Duration(milliseconds: 1500),
        (_) => _periodicLiveRefresh(),
      );

      // 7. Inicia descoberta da câmera (priorizando o padrão aprendido se existir!)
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

  bool _learnedMatchesCurrentWifi() {
    final learned = _learnedDefault;
    if (learned == null) return false;
    if (L900ProtocolConfig.manualEndpointOverride) return false;
    if (learned.ssid.isEmpty || _wifiInfo.ssid.isEmpty) return true;
    return learned.ssid == _wifiInfo.ssid;
  }

  String _resolveTargetDroneIp(WifiLinkInfo info) {
    if (L900ProtocolConfig.manualEndpointOverride &&
        L900ProtocolConfig.droneIp.trim().isNotEmpty) {
      return L900ProtocolConfig.droneIp.trim();
    }
    if (info.gatewayIp.isNotEmpty && info.gatewayIp != '0.0.0.0') {
      return info.gatewayIp;
    }
    if (_learnedDefault != null && _learnedDefault!.droneIp.isNotEmpty) {
      return _learnedDefault!.droneIp;
    }
    return L900ProtocolConfig.droneIp;
  }

  int _resolveInitialControlPort() {
    if (L900ProtocolConfig.manualEndpointOverride) {
      return L900ProtocolConfig.controlUdpPort;
    }
    if (L900ProtocolConfig.activeProfile == L900ProtocolProfile.autoDetect &&
        _learnedMatchesCurrentWifi() &&
        _learnedDefault!.controlPort > 0) {
      return _learnedDefault!.controlPort;
    }
    switch (L900ProtocolConfig.activeProfile) {
      case L900ProtocolProfile.flowUfo:
        return 8800;
      case L900ProtocolProfile.lewei5G:
        return 40000;
      case L900ProtocolProfile.cooingDv:
        return 7099;
      case L900ProtocolProfile.rxDroneFhGps:
      case L900ProtocolProfile.fullhanVison:
      case L900ProtocolProfile.autoDetect:
        return L900ProtocolConfig.controlUdpPort;
    }
  }

  String _resolveInitialControlProtocol() {
    switch (L900ProtocolConfig.activeProfile) {
      case L900ProtocolProfile.lewei5G:
        return 's2x';
      case L900ProtocolProfile.cooingDv:
        return 'cooing';
      case L900ProtocolProfile.rxDroneFhGps:
        return 'fh';
      case L900ProtocolProfile.flowUfo:
      case L900ProtocolProfile.fullhanVison:
      case L900ProtocolProfile.autoDetect:
        return 'hy0x58';
    }
  }

  Future<void> _connectTcp6080() async {
    if (_disposed) return;
    try {
      await _tcp6080Socket?.close();
    } catch (_) {}
    _tcp6080Socket = null;
    try {
      final sock = await Socket.connect(
        InternetAddress(_resolvedDroneIp),
        L900ProtocolConfig.hyTcpControlPort,
        timeout: const Duration(seconds: 2),
      );
      if (_disposed) {
        await sock.close();
        return;
      }
      _tcp6080Socket = sock;
      sock.listen(
        (chunk) {
          if (_disposed || chunk.isEmpty) return;
          _rxCount++;
          _lastAnyDroneTrafficAt = DateTime.now();
          _hadLiveDroneTraffic = true;
          final parsed = L900TelemetryParser.parseUdp(chunk);
          _recordRawRxHex(
            'TCP:6080',
            chunk,
            proto: parsed.hasUpdate ? parsed.telemetryProtocolName : null,
          );
          if (parsed.hasUpdate) {
            _lockProtocolFromParsed(parsed, sourcePort: 6080, isTcp: true);
            _applyParsedTelemetry(parsed);
          }
        },
        onError: (_) {
          _tcp6080Socket = null;
        },
        onDone: () {
          _tcp6080Socket = null;
        },
      );
    } catch (_) {
      // Nem todo drone escuta TCP 6080; UDP 3456/7080/7081 continua ativo.
    }
  }

  void _recordRawRxHex(String channel, Uint8List data, {String? proto}) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    final hex = L900ProtocolConfig.encodeHex(data, maxBytes: 24);
    final tag = proto != null ? ' [$proto]' : ' [RAW]';
    final line = '$hh:$mm:$ss $channel$tag (${data.length}B): $hex';
    _recentRxHex.insert(0, line);
    if (_recentRxHex.length > 12) {
      _recentRxHex.removeRange(12, _recentRxHex.length);
    }
  }

  void _lockProtocolFromParsed(
    ParsedDroneTelemetry p, {
    required int sourcePort,
    bool isTcp = false,
  }) {
    final name = p.telemetryProtocolName ?? p.sourceTag ?? '';
    if (name.isNotEmpty) {
      _detectedTelemetryProtocol = name;
    }
    if (L900ProtocolConfig.activeProfile != L900ProtocolProfile.autoDetect &&
        _protocolLocked) {
      return;
    }

    if (name.contains('HY 0x58') || name.contains('0x58')) {
      _activeControlProtocol = 'hy0x58';
      _protocolLocked = true;
    } else if (name.contains('FH>') || name.contains('FH')) {
      _activeControlProtocol = 'fh';
      _protocolLocked = true;
    } else if (name.contains('WS')) {
      _activeControlProtocol = 'ws';
      _protocolLocked = true;
    } else if (name.contains('DA')) {
      _activeControlProtocol = 'da';
      _protocolLocked = true;
    } else if (name.contains('S2X') || name.contains('0x66')) {
      _activeControlProtocol = 's2x';
      _protocolLocked = true;
    } else if (name.contains('CTP')) {
      if (!_protocolLocked) {
        _activeControlProtocol = 'ctp';
      }
    }

    // Protege `_activeControlPort` contra sobrescrita por portas de vídeo/streaming!
    if (!isTcp &&
        sourcePort > 0 &&
        sourcePort < 65536 &&
        !_protectedVideoPorts.contains(sourcePort)) {
      if (_telemetryControlPorts.contains(sourcePort) || _protocolLocked) {
        _activeControlPort = sourcePort;
      }
    }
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
      // Se o SO impedir bind em porta específica, demais sockets continuam operacionais.
    }
  }

  RtpVideoReassembler _rtpForPort(int port) {
    return _portRtpReassemblers.putIfAbsent(port, () => RtpVideoReassembler());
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

    // Atualiza IP real do drone se o pacote veio de um IP de rede local diferente durante AutoDetect
    if (!L900ProtocolConfig.manualEndpointOverride &&
        _decodedFramesCount == 0 &&
        sourceAddress.isNotEmpty &&
        sourceAddress != '0.0.0.0' &&
        sourceAddress != _wifiInfo.localIp &&
        !sourceAddress.startsWith('127.')) {
      if (_wifiInfo.gatewayIp.isEmpty || sourceAddress == _wifiInfo.gatewayIp) {
        _resolvedDroneIp = sourceAddress;
      }
    }

    // 1. Porta JieLi 2229 (HD UDP_MODE `HDGPSManualCtrlActivity`) ou 2224 (20B `libjl_player` / 17B/13B `libav_stream`)
    if (localPort == L900ProtocolConfig.videoUdpPortTertiary ||
        localPort == 2229 ||
        localPort == L900ProtocolConfig.videoUdpPortSecondary ||
        localPort == 2224) {
      final is2229 = localPort == 2229;
      final tag = is2229 ? 'JieLi UDP:2229' : 'JieLi UDP:2224';
      final reassembler = is2229 ? _jieli2229 : _jieli2224;
      final units = reassembler.feedDatagram(data, sourceTagPrefix: tag);
      if (units.isNotEmpty) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        for (final u in units) {
          _deliverVideoUnit(
            u,
            transportKey: 'jieli_ctp_3333',
            port: localPort,
          );
        }
        return;
      }
      if (reassembler.hasBufferedData) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
      }
      final rtpUnits = _rtpForPort(localPort).feedPacket(data, sourceTag: tag);
      if (rtpUnits.isNotEmpty) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        for (final u in rtpUnits) {
          _deliverVideoUnit(u, transportKey: 'jieli_ctp_3333', port: localPort);
        }
        return;
      }
    }

    // 2. Porta JieLi 6666: RTP/JPEG (PT=26), RTP/H.264 (PT=96) ou JPEG completo
    if (localPort == L900ProtocolConfig.videoUdpPortPrimary ||
        localPort == 6666) {
      final units = _rtpForPort(6666)
          .feedPacket(data, sourceTag: 'JieLi UDP:6666');
      if (units.isNotEmpty) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        for (final u in units) {
          _deliverVideoUnit(u, transportKey: 'jieli_ctp_3333', port: 6666);
        }
        return;
      }
    }

    // 3. Portas 8800/8801 (FLOW-UFO / BL60x 0x93)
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
          _deliverVideoUnit(
            DecodedVideoUnit(
              kind: VideoPayloadKind.jpeg,
              data: res.completedJpeg!,
              transportTag: 'FLOW-UFO BL60x UDP:$targetPort',
            ),
            transportKey: 'flow_$targetPort',
            port: targetPort,
          );
        }
        return;
      }
    }

    // 4. Portas UDP genéricas sondadas no AutoDetect (8888, 8080, 50000, 1234, 7070, 8000, 9000, 8800, 8801)
    if (localPort == 8888 ||
        localPort == 8080 ||
        localPort == 50000 ||
        localPort == 1234 ||
        localPort == 7070 ||
        localPort == 8000 ||
        localPort == 9000 ||
        localPort == 8800 ||
        localPort == 8801) {
      if (data.length >= 20) {
        final genericJieli = _genericJieliReassemblers.putIfAbsent(
          localPort,
          () => JieLi2224FragmentReassembler(),
        );
        final jUnits = genericJieli.feedDatagram(
          data,
          sourceTagPrefix: 'UDP:$localPort',
        );
        if (jUnits.isNotEmpty) {
          _videoRxCount++;
          _lastVideoPktAt = DateTime.now();
          _lockedGenericUdpPort ??= localPort;
          for (final u in jUnits) {
            _deliverVideoUnit(
              u,
              transportKey: 'udp_raw_$localPort',
              port: localPort,
            );
          }
          return;
        }
        if (genericJieli.hasBufferedData) {
          _videoRxCount++;
          _lastVideoPktAt = DateTime.now();
        }
        final rUnits = _rtpForPort(localPort).feedPacket(
          data,
          sourceTag: 'UDP:$localPort',
        );
        if (rUnits.isNotEmpty) {
          _videoRxCount++;
          _lastVideoPktAt = DateTime.now();
          _lockedGenericUdpPort ??= localPort;
          for (final u in rUnits) {
            _deliverVideoUnit(
              u,
              transportKey: 'udp_raw_$localPort',
              port: localPort,
            );
          }
          return;
        }
      }
    }

    // 5. Telemetria UDP (HY 0x58, FH>, WS 0xFFFE, DA 0xA5, S2X 0x66..0x99, CooingDV 7099/2228)
    final parsed = L900TelemetryParser.parseUdp(data);
    if (isControlSocket ||
        _telemetryControlPorts.contains(localPort) ||
        parsed.hasUpdate) {
      _recordRawRxHex(
        'UDP:$localPort<-$sourcePort',
        data,
        proto: parsed.hasUpdate ? parsed.telemetryProtocolName : null,
      );
    }

    if (parsed.hasUpdate) {
      _lockProtocolFromParsed(parsed, sourcePort: sourcePort);
      _applyParsedTelemetry(parsed);
      return;
    }

    // 6. Último recurso: verifica se pacote no socket efêmero de controle trouxe vídeo JPEG/RTP/Annex-B
    if (isControlSocket && data.length > 64) {
      final rUnits = _rtpForPort(0).feedPacket(data, sourceTag: 'UDP:$sourcePort');
      if (rUnits.isNotEmpty) {
        _videoRxCount++;
        _lastVideoPktAt = DateTime.now();
        _lastAnyDroneTrafficAt = DateTime.now();
        _hadLiveDroneTraffic = true;
        for (final u in rUnits) {
          _deliverVideoUnit(
            u,
            transportKey: 'udp_raw_$sourcePort',
            port: sourcePort,
          );
        }
        return;
      }
    }

    if (isControlSocket ||
        localPort == 3456 ||
        localPort == 3457 ||
        localPort == 7080 ||
        localPort == 7081) {
      _lastTelemetryRxAt = DateTime.now();
      _lastAnyDroneTrafficAt = DateTime.now();
      _telemetryRxCount++;
      if (_telemetryRxCount % 5 == 1) _emitDiagnostics();
    }
  }

  void _emitEvent(DroneEventMessage evt, {Duration cooldown = const Duration(milliseconds: 2200)}) {
    if (_disposed || _eventController.isClosed) return;
    final now = DateTime.now();
    final prev = _recentEventTimes[evt.code];
    if (prev != null && now.difference(prev) < cooldown) return;
    _recentEventTimes[evt.code] = now;
    _eventController.add(evt);
  }

  /// Permite alimentar pacotes brutos de telemetria em testes automatizados.
  DroneTelemetry ingestRawTelemetryForTest(Uint8List data) {
    final parsed = L900TelemetryParser.parseUdp(data);
    if (parsed.hasUpdate) {
      _applyParsedTelemetry(parsed);
    }
    return _telemetry;
  }

  void _applyParsedTelemetry(ParsedDroneTelemetry p) {
    _telemetryRxCount++;
    _lastTelemetryRxAt = DateTime.now();
    _lastAnyDroneTrafficAt = DateTime.now();
    _hadLiveDroneTraffic = true;
    _wifiDisconnected = false;

    if (p.rxIdBytes != null && p.rxIdBytes!.length >= 4) {
      _rxIdBytes = p.rxIdBytes;
    }

    if (p.telemetryProtocolName != null && p.telemetryProtocolName!.isNotEmpty) {
      _detectedTelemetryProtocol = p.telemetryProtocolName!;
    }
    if (p.sourceTag != null && p.sourceTag!.isNotEmpty) {
      if (!_detectedFamily.contains('JieLi') &&
          (p.sourceTag!.contains('FH') || p.sourceTag!.contains('HY') || p.sourceTag!.contains('WS'))) {
        _detectedFamily = p.sourceTag!;
      }
    }

    for (final evt in p.events) {
      _emitEvent(evt);
    }
    if (p.rcPhotoTrigger) {
      _telemetry = _telemetry.copyWith(photoCount: _telemetry.photoCount + 1);
    }
    if (p.rcVideoRecordingState != null) {
      _telemetry = _telemetry.copyWith(isRecording: p.rcVideoRecordingState);
    }

    final nextAlt = p.altitudeMeters ?? _telemetry.altitudeMeters;
    final nextBatt = p.batteryPercent ?? _telemetry.batteryPercent;
    final nextVolt = p.batteryVoltage ?? _telemetry.batteryVoltage;
    final nextSats = p.satellites ?? _telemetry.satellites;
    final nextGpsLocOk = p.gpsLocationOk ?? _telemetry.gpsLocationOk;

    // Atualiza coordenadas e Home real antes de avaliar modo GPS vs Indoor
    final nextLat = p.latitude ?? _telemetry.latitude;
    final nextLng = p.longitude ?? _telemetry.longitude;
    double nextHomeLat = _telemetry.homeLatitude;
    double nextHomeLng = _telemetry.homeLongitude;
    if (p.latitude != null && p.longitude != null && !_hasRealHomeCoords) {
      _hasRealHomeCoords = true;
      nextHomeLat = p.latitude!;
      nextHomeLng = p.longitude!;
    }

    final hasRealGpsFix = (nextGpsLocOk && nextSats >= 5) ||
        (_hasRealHomeCoords && nextSats >= 7);

    // Filtro anti-oscilação + proteção contra falso "Indoor" durante voo GPS real
    bool nextGpsMode = _telemetry.gpsModeEnabled;
    bool stableGpsModeChanged = false;
    if (p.gpsModeEnabled != null) {
      if (_gpsModeCandidate == p.gpsModeEnabled) {
        _gpsModeStreak++;
      } else {
        _gpsModeCandidate = p.gpsModeEnabled;
        _gpsModeStreak = 1;
      }
      if (p.gpsModeEnabled == true) {
        if (_gpsModeStreak >= 2 || hasRealGpsFix) {
          _manualIndoorOverride = false;
          if (!nextGpsMode) {
            nextGpsMode = true;
            stableGpsModeChanged = true;
          }
        }
      } else {
        // Só muda para Indoor se não houver fix GPS ativo ou se o piloto forçou Indoor
        if (_gpsModeStreak >= 3 && (_manualIndoorOverride || !hasRealGpsFix)) {
          if (nextGpsMode) {
            nextGpsMode = false;
            stableGpsModeChanged = true;
          }
        }
      }
    }

    // Se o drone está em campo aberto com fix/coordenadas GPS reais e o piloto não forçou Indoor,
    // nunca deixa o modo travado no padrão inicial `false` (Indoor).
    if (!nextGpsMode &&
        !_manualIndoorOverride &&
        hasRealGpsFix &&
        p.gpsModeEnabled != false) {
      nextGpsMode = true;
      stableGpsModeChanged = true;
    }

    final nextLowVtg = p.lowVoltageLevel ?? _telemetry.lowVoltageLevel;
    final nextFlagBit0 = p.planeFlagBit0 ?? _telemetry.planeFlagBit0;
    final nextFlagBit1 = p.planeFlagBit1 ?? _telemetry.planeFlagBit1;
    final rawLabel = p.flightModeLabel;
    final String nextModeLabel;
    if (rawLabel != null &&
        rawLabel.isNotEmpty &&
        rawLabel != 'Indoor' &&
        rawLabel != 'GPS') {
      nextModeLabel = rawLabel;
    } else if (_telemetry.flightModeLabel.isNotEmpty &&
        _telemetry.flightModeLabel != 'Indoor' &&
        _telemetry.flightModeLabel != 'GPS' &&
        rawLabel == null) {
      nextModeLabel = _telemetry.flightModeLabel;
    } else {
      nextModeLabel = nextGpsMode ? 'GPS' : 'Indoor';
    }
    final nextArmed = p.isMotorsArmed ??
        (nextAlt >= 0.4 ? true : _telemetry.isMotorsArmed);

    final nextImuFailed = p.imuFailed ?? _telemetry.imuFailed;
    final nextMagFailed = p.magFailed ?? _telemetry.magFailed;
    final nextBaroFailed = p.baroFailed ?? _telemetry.baroFailed;
    final nextGpsFailed = p.gpsFailed ?? _telemetry.gpsFailed;
    final nextMagCalNeeded =
        p.magCalibrationNeeded ?? _telemetry.magCalibrationNeeded;

    // Alertas reais de sensores & calibração magnética
    if (nextImuFailed && !_prevImuFailed) {
      _emitEvent(
        DroneEventMessage(
          code: 'sensor_imu_fail',
          title: 'Falha no giroscópio / IMU — calibre o drone antes de voar',
          severity: DroneEventSeverity.error,
        ),
        cooldown: const Duration(seconds: 15),
      );
    }
    if (nextMagFailed && !_prevMagFailed) {
      _emitEvent(
        DroneEventMessage(
          code: 'sensor_mag_fail',
          title: 'Falha na bússola (magnetômetro) — evite decolar',
          severity: DroneEventSeverity.error,
        ),
        cooldown: const Duration(seconds: 15),
      );
    }
    if (nextBaroFailed && !_prevBaroFailed) {
      _emitEvent(
        DroneEventMessage(
          code: 'sensor_baro_fail',
          title: 'Alerta no barômetro de altitude',
          severity: DroneEventSeverity.warning,
        ),
        cooldown: const Duration(seconds: 15),
      );
    }
    if (nextGpsFailed && !_prevGpsFailed) {
      _emitEvent(
        DroneEventMessage(
          code: 'sensor_gps_fail',
          title: 'Módulo GPS sem comunicação',
          severity: DroneEventSeverity.error,
        ),
        cooldown: const Duration(seconds: 15),
      );
    }
    if (nextMagCalNeeded && !_prevMagCalNeeded) {
      _emitEvent(
        DroneEventMessage(
          code: 'sensor_mag_cal',
          title: 'Interferência magnética — recomenda-se calibrar a bússola',
          severity: DroneEventSeverity.warning,
        ),
        cooldown: const Duration(seconds: 12),
      );
    }
    _prevImuFailed = nextImuFailed;
    _prevMagFailed = nextMagFailed;
    _prevBaroFailed = nextBaroFailed;
    _prevGpsFailed = nextGpsFailed;
    _prevMagCalNeeded = nextMagCalNeeded;

    // Detecta transições reais de GPS ON/OFF, GPS Lock, Bateria Baixa e Estado de Voo
    final inStartupWindow = _connectedAt != null &&
        DateTime.now().difference(_connectedAt!).inMilliseconds < 1500;
    if (p.planeFlagBit1 != null || p.gpsModeEnabled != null || p.lowVoltageLevel != null || stableGpsModeChanged) {
      if (_hasAppliedFhTelemetry) {
        if (stableGpsModeChanged &&
            nextGpsMode != _prevGpsModeEnabled &&
            !inStartupWindow) {
          _emitEvent(
            DroneEventMessage(
              code: nextGpsMode ? 'gps_mode_on' : 'gps_mode_off',
              title: nextGpsMode
                  ? 'Modo GPS ativado!'
                  : 'GPS desativado — Modo Indoor (Óptico)',
              severity: nextGpsMode
                  ? DroneEventSeverity.success
                  : DroneEventSeverity.warning,
            ),
            cooldown: const Duration(milliseconds: 1200),
          );
        }
        if (p.gpsLocationOk != null && p.gpsLocationOk != _prevGpsLocationOk) {
          if (p.gpsLocationOk!) {
            _emitEvent(
              DroneEventMessage(
                code: 'gps_lock_ok',
                title: 'Posicionamento GPS travado ($nextSats sats)',
                severity: DroneEventSeverity.success,
              ),
            );
          } else if (nextGpsMode) {
            _emitEvent(
              DroneEventMessage(
                code: 'gps_lock_lost',
                title: 'Sinal GPS perdido ($nextSats sats)',
                severity: DroneEventSeverity.warning,
              ),
            );
          }
        }
        if (nextLowVtg != _prevLowVoltageLevel && nextLowVtg > 0) {
          _emitEvent(
            DroneEventMessage(
              code: 'low_voltage_$nextLowVtg',
              title: nextLowVtg >= 2
                  ? 'BATERIA CRÍTICA — pouso imediato!'
                  : 'Bateria baixa do drone — prepare o retorno',
              severity: nextLowVtg >= 2
                  ? DroneEventSeverity.error
                  : DroneEventSeverity.warning,
            ),
            cooldown: const Duration(seconds: 10),
          );
        }
        if (nextFlagBit1 != _prevFlagBit1 && nextFlagBit1 == 4) {
          _emitEvent(
            DroneEventMessage(
              code: 'drone_rth',
              title: 'Retorno ao Home (RTH) ativo',
              severity: DroneEventSeverity.warning,
            ),
          );
        }
        if (nextArmed != _prevArmed) {
          _emitEvent(
            DroneEventMessage(
              code: nextArmed ? 'motors_armed' : 'motors_disarmed',
              title: nextArmed
                  ? 'Motores desbloqueados (Armado)'
                  : 'Motores travados (Desarmado)',
              severity: DroneEventSeverity.info,
            ),
            cooldown: const Duration(milliseconds: 1200),
          );
        }
      } else {
        _hasAppliedFhTelemetry = true;
        _emitEvent(
          DroneEventMessage(
            code: nextGpsMode ? 'gps_init_on' : 'gps_init_off',
            title: nextGpsMode
                ? 'Telemetria conectada • Modo GPS (${nextBatt.round()}%)'
                : 'Telemetria conectada • Modo Indoor (${nextBatt.round()}%)',
            severity: DroneEventSeverity.info,
          ),
          cooldown: const Duration(seconds: 5),
        );
      }

      _prevGpsModeEnabled = nextGpsMode;
      _prevGpsLocationOk = nextGpsLocOk;
      _prevLowVoltageLevel = nextLowVtg;
      _prevArmed = nextArmed;
      _prevFlagBit1 = nextFlagBit1;
    }

    DroneFlightState nextState = _telemetry.flightState;
    if (p.isRthActive == true) {
      nextState = DroneFlightState.rthActive;
    } else if (p.isLanding == true) {
      nextState = DroneFlightState.landing;
    } else if (nextArmed) {
      if (nextState == DroneFlightState.disconnected ||
          nextState == DroneFlightState.readyToFly ||
          nextState == DroneFlightState.rthActive ||
          nextState == DroneFlightState.landing) {
        nextState = DroneFlightState.inFlight;
      }
    } else if (nextState == DroneFlightState.disconnected ||
        nextState == DroneFlightState.landing ||
        nextState == DroneFlightState.rthActive ||
        nextState == DroneFlightState.inFlight) {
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
      latitude: nextLat,
      longitude: nextLng,
      homeLatitude: nextHomeLat,
      homeLongitude: nextHomeLng,
      rollDeg: p.rollDeg ?? _telemetry.rollDeg,
      pitchDeg: p.pitchDeg ?? _telemetry.pitchDeg,
      yawDeg: p.yawDeg ?? _telemetry.yawDeg,
      satellites: nextSats,
      gpsModeEnabled: nextGpsMode,
      gpsLocationOk: nextGpsLocOk,
      planeFlagBit0: nextFlagBit0,
      planeFlagBit1: nextFlagBit1,
      flightModeLabel: nextModeLabel,
      lowVoltageLevel: nextLowVtg,
      batteryPercent: nextBatt,
      batteryVoltage: nextVolt,
      estimatedRemainingFlightSec: estSec,
      drainRatePercentPerSec: drainRate,
      isMotorsArmed: nextArmed,
      headlessMode: p.headlessMode ?? _telemetry.headlessMode,
      wifiSignalPercent: _rssiToPercent(_wifiInfo.rssi),
      wifiRssiDbm: _wifiInfo.rssi,
      rcBatteryPercent: p.rcBatteryPercent ?? _telemetry.rcBatteryPercent,
      gpsQuality: p.gpsQuality ?? _telemetry.gpsQuality,
      imuFailed: nextImuFailed,
      magFailed: nextMagFailed,
      baroFailed: nextBaroFailed,
      gpsFailed: nextGpsFailed,
      magCalibrationNeeded: nextMagCalNeeded,
      telemetryProtocolName:
          p.telemetryProtocolName ?? _telemetry.telemetryProtocolName,
    );
    _lastSentSatsHint = nextSats;
    _emitTelemetry();
    if (_telemetryRxCount % 4 == 1) _emitDiagnostics();
  }

  /// Entrega quadro JPEG direto ou decodifica H.264/H.265 via decodificador nativo.
  Future<void> _deliverVideoUnit(
    DecodedVideoUnit unit, {
    required String transportKey,
    required int port,
  }) async {
    if (_disposed) return;
    _lastVideoPktAt = DateTime.now();

    if (unit.kind == VideoPayloadKind.jpeg) {
      _onDecodedJpegFrame(
        unit.data,
        unit.transportTag,
        transportKey: transportKey,
        port: port,
      );
      return;
    }

    final decoded = await _h264Decoder.decodeAnnexB(
      unit.data,
      isHevc: unit.kind == VideoPayloadKind.h265AnnexB,
    );
    if (decoded != null && decoded.length > 100 && !_disposed) {
      _onDecodedJpegFrame(
        decoded,
        unit.transportTag,
        transportKey: transportKey,
        port: port,
      );
    }
  }

  void _onDecodedJpegFrame(
    Uint8List jpeg,
    String transportTag, {
    required String transportKey,
    required int port,
  }) {
    if (_disposed || jpeg.length < 100) return;
    final isFirstFrame = _decodedFramesCount == 0;
    _decodedFramesCount++;
    _lastVideoFrameAt = DateTime.now();
    _lastAnyDroneTrafficAt = _lastVideoFrameAt;
    _hadLiveDroneTraffic = true;
    _wifiDisconnected = false;
    _activeVideoTransport = transportTag;
    _cameraStatusText = 'Vídeo ativo ($transportTag)';

    if (!_videoController.isClosed) {
      _videoController.add(jpeg);
    }

    if (isFirstFrame) {
      _stopSecondaryVideoClients(exceptTag: transportTag);
      _persistWinningTransport(
        transportKey: transportKey,
        label: transportTag,
        port: port,
      );
      _emitDiagnostics();
    } else if (_decodedFramesCount % 30 == 0) {
      _emitDiagnostics();
    }
  }

  void _persistWinningTransport({
    required String transportKey,
    required String label,
    required int port,
  }) {
    if (_savedCurrentSessionWinner) return;
    _savedCurrentSessionWinner = true;

    final learned = LearnedDroneEndpoint(
      ssid: _wifiInfo.ssid,
      droneIp: _resolvedDroneIp,
      controlPort: _activeControlPort,
      videoTransportKey: transportKey,
      videoLabel: label,
      videoPort: port,
      ctpAccessVer: _jieliAccessVer,
      ctpFormat: _jieliFormat,
      updatedAt: DateTime.now(),
    );
    _learnedDefault = learned;
    unawaited(_storage.saveLearnedEndpoint(learned));
  }

  // ==================== DESCOBERTA MULTI-TRANSPORTE & AUTO-PADRÃO ====================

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

    // Se AutoDetect já tem padrão aprendido que funcionou anteriormente, testa ele PRIMEIRO!
    if (prof == L900ProtocolProfile.autoDetect && _learnedMatchesCurrentWifi()) {
      final learned = _learnedDefault!;
      _cameraStatusText =
          'Usando padrão salvo: ${learned.videoLabel} (${learned.droneIp})...';
      _activeVideoTransport = learned.videoLabel;
      _launchLearnedTransport(learned);
      _emitDiagnostics();

      _cameraEscalationTimer = Timer.periodic(
        const Duration(milliseconds: 2200),
        (_) => _checkAndEscalateCameraDiscovery(),
      );
      return;
    }

    // Padrão inicial: JieLi CTP TCP:3333 + escalonamento automático para todas as portas
    _activeVideoTransport = 'AutoDetect (JieLi 3333 + multi-porta)';
    _cameraStatusText = 'Conectando JieLi CTP:3333 e preparando sondagem...';
    _connectJieliCtpVideo();

    _cameraEscalationTimer = Timer.periodic(
      const Duration(milliseconds: 2200),
      (_) => _checkAndEscalateCameraDiscovery(),
    );
  }

  void _launchLearnedTransport(LearnedDroneEndpoint learned) {
    final k = learned.videoTransportKey;
    if (k.startsWith('flow_')) {
      _startFlowBl60xProbe();
    } else if (k.startsWith('lewei_')) {
      _startLeweiClient();
    } else if (k.startsWith('rtsp_')) {
      _startRtspProbes();
    } else if (k.startsWith('http_')) {
      _startHttpMjpegProbes();
    } else if (k.startsWith('cooing_')) {
      _startCooingDvJieliUdpHandshake();
    } else if (k.startsWith('jieli_legacy_')) {
      _startJieliLegacyClient();
    } else if (k.startsWith('udp_raw_')) {
      _startGenericUdpWakeupProbe(priorityPort: learned.videoPort);
    } else {
      _connectJieliCtpVideo(
        accessVer: learned.ctpAccessVer,
        format: learned.ctpFormat,
      );
    }
  }

  Future<void> _connectJieliCtpVideo({
    String accessVer = '34',
    int format = 1,
  }) async {
    if (_disposed) return;
    _jieliAccessVer = accessVer;
    _jieliFormat = format;
    _jieliStreamRequested = false;
    _jieliVideoParamSeen = false;
    _jieliAccessAcked = false;
    _jieliUseFixStream = false;

    _ctpKeepaliveTimer?.cancel();
    _ctpKeepaliveTimer = null;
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
      _cameraStatusText = 'Negociando JieLi CTP (ver:$accessVer fmt:$format)...';
      _emitDiagnostics();

      sock.listen(
        _onJieliCtpBytes,
        onError: (_) => _scheduleJieliReconnect(),
        onDone: () => _scheduleJieliReconnect(),
      );

      // 1. APP_ACCESS idêntico ao RxDrone 1.0.34 (`{"errno":0,"op":"PUT","param":{"type":"0","ver":"34"}}`)
      final accessWaiter = Completer<void>();
      _jieliAccessCompleter = accessWaiter;
      _sendJieliCtp(
        'APP_ACCESS',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'type': '0', 'ver': accessVer},
        ),
      );

      // 2. Inicia HeartbeatTask `{"errno":0}` a cada 4s imediatamente
      _ctpKeepaliveTimer = Timer.periodic(
        Duration(seconds: _jieliKeepaliveSec),
        (_) => _sendJieliCtpKeepalive(),
      );

      // Aguarda resposta APP_ACCESS (ou até 500 ms) + busca `dev_desc.txt` em paralelo
      final devDescFuture = fetchJieliDeviceDesc(_resolvedDroneIp);
      await Future.any([
        accessWaiter.future,
        Future.delayed(const Duration(milliseconds: 500)),
      ]);
      final devDesc = await devDescFuture;
      if (_disposed || _ctpSocket != sock) return;

      if (devDesc != null) {
        _jieliFormat = devDesc.videoFormat;
        _jieliNetMode = devDesc.netMode;
        if (!_protocolLocked &&
            L900ProtocolConfig.activeProfile == L900ProtocolProfile.autoDetect) {
          switch (devDesc.protocolVersion) {
            case '3':
              _activeControlProtocol = 'hy0x58';
              _detectedTelemetryProtocol = 'HY 0x58 (dev_desc)';
              break;
            case '1':
              _activeControlProtocol = 'fh';
              _detectedTelemetryProtocol = 'FH> (dev_desc)';
              break;
            case '4':
              _activeControlProtocol = 'ws';
              _detectedTelemetryProtocol = 'WS 0xFFFE (dev_desc)';
              break;
            case '6':
              _activeControlProtocol = 'da';
              _detectedTelemetryProtocol = 'DA 0xA5 (dev_desc)';
              break;
            case '0':
            case '2':
            case '5':
              _activeControlProtocol = 's2x';
              _detectedTelemetryProtocol = 'S2X 0x66 (dev_desc)';
              break;
          }
        }
      }

      // 3. DATE_TIME + VIDEO_DATE + CLOSE_FIX_RT_STREAM(GET status=0) exatamente como CommunicationService & HDGPSManualCtrlActivity
      _sendJieliCtp(
        'DATE_TIME',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'date': L900ProtocolConfig.formatJieliDate()},
        ),
      );
      _sendJieliCtp(
        'VIDEO_DATE',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'dat': '0'},
        ),
      );
      _sendJieliCtp(
        'CLOSE_FIX_RT_STREAM',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'GET',
          param: {'status': '0'},
        ),
      );

      _sendJieliCtpKeepalive();

      // 4. Abre canais de vídeo TCP (2229, 2224/2225) ANTES de `OPEN_RT_STREAM` (exato `openRTS -> createStream` do RxDrone!)
      if (_jieliNetMode == 0 || L900ProtocolConfig.activeProfile == L900ProtocolProfile.autoDetect) {
        _startJieliTcpVideoClients();
      }
      await Future.delayed(const Duration(milliseconds: 120));
      if (_disposed || _ctpSocket != sock) return;

      _sendOpenRtStream();
    } catch (_) {
      if (!_disposed && !_fallbackProbesStarted) {
        _startFallbackCameraProbes();
      }
    }
  }

  void _onJieliCtpBytes(Uint8List chunk) {
    _rxCount++;
    _lastTelemetryRxAt = DateTime.now();
    _lastAnyDroneTrafficAt = _lastTelemetryRxAt;
    _hadLiveDroneTraffic = true;
    _wifiDisconnected = false;
    final msgs = _ctpParser.feed(chunk);
    for (final msg in msgs) {
      if (msg.topic == 'DRONE_DATA' ||
          msg.topic == 'FLIGHT_CONTROL' ||
          msg.topic == 'GPS_INFO') {
        _recordRawRxHex('CTP:${msg.topic}', chunk, proto: 'CTP');
      }
      if (msg.topic == 'APP_ACCESS') {
        _jieliAccessAcked = true;
        if (_jieliAccessCompleter != null && !_jieliAccessCompleter!.isCompleted) {
          _jieliAccessCompleter!.complete();
        }
        _cameraStatusText = 'JieLi APP_ACCESS aceito • Abrindo vídeo...';
      } else if (msg.topic == 'CLOSE_FIX_RT_STREAM') {
        final st = '${msg.params['status'] ?? ''}';
        if (st == '1') {
          _jieliUseFixStream = true;
          if (_lastVideoPktAt == null) {
            _sendOpenFixRtStream();
          }
        }
      } else if (msg.topic == 'VIDEO_PARAM' ||
          msg.topic == 'OPEN_RT_STREAM' ||
          msg.topic == 'OPEN_FIX_RT_STREAM' ||
          msg.topic == 'OPEN_PULL_RT_STREAM') {
        final w = int.tryParse('${msg.params['w'] ?? ''}');
        final h = int.tryParse('${msg.params['h'] ?? ''}');
        final fps = int.tryParse('${msg.params['fps'] ?? ''}');
        final fmt = int.tryParse('${msg.params['format'] ?? ''}');
        if (w != null && w >= 160 && w <= 4096) _jieliWidth = w;
        if (h != null && h >= 120 && h <= 2160) _jieliHeight = h;
        if (fps != null && fps >= 5 && fps <= 120) _jieliFps = fps;
        if (fmt != null && (fmt == 0 || fmt == 1)) _jieliFormat = fmt;
        _jieliVideoParamSeen = true;
        if (msg.topic == 'VIDEO_PARAM' &&
            _jieliStreamRequested &&
            _lastVideoPktAt == null) {
          _sendOpenRtStream();
        } else if (msg.topic.startsWith('OPEN_')) {
          _startJieliTcpVideoClients();
        }
      } else if (msg.topic == 'KEEP_ALIVE_INTERVAL') {
        var ms = int.tryParse('${msg.params['timeout'] ?? ''}') ?? 16000;
        if (ms < 1000) ms *= 1000;
        _jieliKeepaliveSec = (ms ~/ 4000).clamp(2, 6);
        _ctpKeepaliveTimer?.cancel();
        _ctpKeepaliveTimer = Timer.periodic(
          Duration(seconds: _jieliKeepaliveSec),
          (_) => _sendJieliCtpKeepalive(),
        );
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
    if (_ctpSocket == null || _disposed) return;
    // RxDrone `HeartbeatTask` usa `SettingCmd` com `operation == null` -> `{"errno":0}`!
    _sendJieliCtp(
      'CTP_KEEP_ALIVE',
      _jieliAccessVer == '2'
          ? '{"errno":0,"op":"PUT","param":{}}'
          : L900ProtocolConfig.buildJieliCtpJson(),
    );
  }

  void _sendOpenRtStream() {
    if (_jieliUseFixStream) {
      _sendOpenFixRtStream();
      return;
    }
    final w = _jieliVideoParamSeen
        ? _jieliWidth
        : (_hdMode ? 1280 : 640);
    final h = _jieliVideoParamSeen
        ? _jieliHeight
        : (_hdMode ? 720 : 480);
    final topic = _useDownwardCam ? 'OPEN_PULL_RT_STREAM' : 'OPEN_RT_STREAM';
    final param = <String, dynamic>{
      'format': '$_jieliFormat',
      'w': '$w',
      'h': '$h',
      'fps': '$_jieliFps',
    };
    _sendJieliCtp(
      topic,
      L900ProtocolConfig.buildJieliCtpJson(op: 'PUT', param: param),
    );
    _jieliStreamRequested = true;
    _cameraStatusText =
        '$topic (${w}x$h@${_jieliFps}fps fmt:$_jieliFormat net:$_jieliNetMode)';
    _emitDiagnostics();
  }

  void _sendOpenFixRtStream() {
    final w = _jieliVideoParamSeen ? _jieliWidth : (_hdMode ? 1280 : 640);
    final h = _jieliVideoParamSeen ? _jieliHeight : (_hdMode ? 720 : 480);
    _sendJieliCtp(
      'OPEN_FIX_RT_STREAM',
      L900ProtocolConfig.buildJieliCtpJson(
        op: 'PUT',
        param: {
          'format': '$_jieliFormat',
          'w': '$w',
          'h': '$h',
          'fps': '$_jieliFps',
          'rate': '8000',
        },
      ),
    );
    _jieliStreamRequested = true;
    _cameraStatusText =
        'OPEN_FIX_RT_STREAM (${w}x$h@${_jieliFps}fps fmt:$_jieliFormat)';
    _emitDiagnostics();
  }

  void _scheduleJieliReconnect() {
    _ctpKeepaliveTimer?.cancel();
    _ctpSocket = null;
  }

  void _checkAndEscalateCameraDiscovery() {
    if (_disposed) return;

    final hasFreshVideo = _lastVideoFrameAt != null &&
        DateTime.now().difference(_lastVideoFrameAt!).inSeconds < 4;
    if (hasFreshVideo) {
      _rawVideoHoldoffUsed = false;
      return;
    }

    final hasRecentRawVideo = _decodedFramesCount == 0 &&
        _lastVideoPktAt != null &&
        DateTime.now().difference(_lastVideoPktAt!).inSeconds < 4;
    if (hasRecentRawVideo && !_rawVideoHoldoffUsed) {
      _rawVideoHoldoffUsed = true;
      return;
    }

    // Queda temporária de stream já descoberto -> reabre sem matar TCP:3333 ativo!
    if (_decodedFramesCount > 0 &&
        _lastVideoFrameAt != null &&
        DateTime.now().difference(_lastVideoFrameAt!).inSeconds >= 5) {
      _cameraStatusText = 'Sinal da câmera interrompido • Reabrindo stream...';
      if (_ctpSocket != null) {
        _startJieliTcpVideoClients();
        _sendOpenRtStream();
      } else if (_learnedDefault != null) {
        _launchLearnedTransport(_learnedDefault!);
      } else {
        _connectJieliCtpVideo(accessVer: _jieliAccessVer, format: _jieliFormat);
      }
      _emitDiagnostics();
      return;
    }

    _ctpAttemptIndex++;
    if (_ctpAttemptIndex == 1) {
      // Mantém TCP:3333 vivo! Tenta OPEN_FIX_RT_STREAM + ativa todas as sondas multi-porta (2222, 554, 8800...)
      if (_ctpSocket != null) {
        _startJieliTcpVideoClients();
        _sendOpenFixRtStream();
      }
      if (!_fallbackProbesStarted) {
        _startFallbackCameraProbes();
      }
    } else if (_ctpAttemptIndex == 2) {
      // Alterna formato H.264 <-> JPEG na mesma conexão CTP se já aceita
      if (_ctpSocket != null) {
        _jieliFormat = _jieliFormat == 1 ? 0 : 1;
        _sendJieliCtp(
          'CLOSE_FIX_RT_STREAM',
          L900ProtocolConfig.buildJieliCtpJson(
            op: 'PUT',
            param: {'status': '1'},
          ),
        );
        _startJieliTcpVideoClients();
        _sendOpenRtStream();
      } else {
        _connectJieliCtpVideo(accessVer: '34', format: 0);
      }
    } else if (_ctpAttemptIndex == 3) {
      if (_ctpSocket == null || !_jieliAccessAcked) {
        _connectJieliCtpVideo(accessVer: '25', format: 0);
      } else {
        _jieliWidth = 640;
        _jieliHeight = 480;
        _jieliFormat = 0;
        _sendOpenRtStream();
      }
    } else {
      _ctpAttemptIndex = 0;
      if (_ctpSocket == null) {
        _connectJieliCtpVideo(accessVer: '34', format: 1);
      } else {
        _jieliFormat = _jieliFormat == 1 ? 0 : 1;
        _sendOpenRtStream();
      }
    }
  }

  void _startJieliTcpVideoClients() {
    final ports = _useDownwardCam ? const [2229, 2225, 2224] : const [2229, 2224];
    for (final p in ports) {
      final existing = _jieliTcpClients[p];
      if (existing != null && existing.isConnected) continue;
      existing?.close();
      final client = JieLiTcpVideoClient(
        host: _resolvedDroneIp,
        port: p,
        onUnit: (u) {
          _videoRxCount++;
          _lastVideoPktAt = DateTime.now();
          _deliverVideoUnit(
            u,
            transportKey: 'jieli_ctp_3333',
            port: p,
          );
        },
        onConnected: (tag) {
          _detectedFamily = 'RxDrone FH< + $tag';
          _emitDiagnostics();
        },
      );
      _jieliTcpClients[p] = client;
      unawaited(client.start());
    }
  }

  void _startJieliLegacyClient() {
    if (_legacyJieliClient != null && _legacyJieliClient!.isConnected) return;
    _legacyJieliClient?.close();
    _legacyJieliClient = JieLiLegacyControlClient(
      host: _resolvedDroneIp,
      port: L900ProtocolConfig.legacyCtpTcpPort,
      onConnected: (tag) {
        _detectedFamily = 'RxDrone FH< + $tag';
        _emitDiagnostics();
      },
    )..start(useRearCamera: _useDownwardCam);
  }

  void _startFallbackCameraProbes() {
    if (_fallbackProbesStarted || _disposed) return;
    _fallbackProbesStarted = true;
    _cameraStatusText =
        'AutoDetect sondando portas (2222/2229/8800/8888/8080/554/7070/7060)...';
    _emitDiagnostics();

    _startJieliTcpVideoClients();
    _startJieliLegacyClient();
    _startFlowBl60xProbe();
    _startGenericUdpWakeupProbe();
    _startCooingDvJieliUdpHandshake();
    _startRtspProbes();
    _startHttpMjpegProbes();
    _startLeweiClient();
  }

  List<String> _candidateProbeIps() {
    final ips = <String>[_resolvedDroneIp];
    if (!L900ProtocolConfig.manualEndpointOverride && _wifiInfo.gatewayIp.isEmpty) {
      for (final fb in L900ProtocolConfig.fallbackGatewayIps) {
        if (!ips.contains(fb)) ips.add(fb);
      }
    }
    return ips;
  }

  /// Envia pacotes mágicos de ativação (wakeup/heartbeat) em todas as portas UDP
  /// usadas por placas L900 / HFun Pro / RX Drone / clones chineses para destravar a câmera.
  void _startGenericUdpWakeupProbe({int? priorityPort}) {
    _genericWakeupTimer?.cancel();
    _wakeupTick = 0;

    void sendWakeupBurst() {
      if (_disposed) return;
      final ports = priorityPort != null && _wakeupTick < 4
          ? <int>[priorityPort]
          : const <int>[8888, 50000, 8080, 1234, 7070, 7099, 8000, 9000];

      final wakePayloads = const <List<int>>[
        [0x01, 0x01], // KY-UFO / genérico
        [0xEF, 0x00, 0x04, 0x00], // BL60x / HFun Pro wakeup
        [0xEF, 0x01, 0x01], // Placas chinesas H.264/MJPEG
        [0x01], // Trigger curto 1-byte
        [0x42, 0x76], // "Bv" trigger alternativo
      ];

      final payload = wakePayloads[_wakeupTick % wakePayloads.length];
      _wakeupTick++;

      for (final ip in _candidateProbeIps()) {
        final addr = InternetAddress(ip);
        for (final port in ports) {
          // Envia a partir do próprio socket vinculado àquela porta (importante para NAT/reply!)
          final sock = _udpListeners[port] ?? _controlSocket;
          sock?.send(payload, addr, port);
          _txCount++;
        }
      }
    }

    sendWakeupBurst();
    _genericWakeupTimer = Timer.periodic(
      const Duration(milliseconds: 350),
      (_) {
        if (_disposed) return;
        // Se já recebemos vídeo via outra família (ex: JieLi / RTSP / Lewei), não precisa continuar
        if (_decodedFramesCount > 0 && _lockedGenericUdpPort == null) {
          _genericWakeupTimer?.cancel();
          return;
        }
        // Se já travou numa porta UDP genérica, mantém apenas o heartbeat leve nela!
        if (_lockedGenericUdpPort != null) {
          final p = _lockedGenericUdpPort!;
          final sock = _udpListeners[p] ?? _controlSocket;
          sock?.send(const [0x01, 0x01], InternetAddress(_resolvedDroneIp), p);
          _txCount++;
          return;
        }
        sendWakeupBurst();
      },
    );
  }

  void _startFlowBl60xProbe() {
    _flowProbeTimer?.cancel();
    _flowProbeTimer = Timer.periodic(
      const Duration(milliseconds: 220),
      (_) {
        if (_disposed) return;
        final hasOtherVideo = _decodedFramesCount > 0 &&
            !_activeVideoTransport.contains('FLOW-UFO');
        if (hasOtherVideo) return;

        final addr = InternetAddress(_resolvedDroneIp);
        if (_bl60xLockedPort == null) {
          (_udpListeners[8800] ?? _controlSocket)
              ?.send(const [0xEF, 0x00, 0x04, 0x00], addr, 8800);
          (_udpListeners[8801] ?? _controlSocket)
              ?.send(const [0xEF, 0x00, 0x04, 0x00], addr, 8801);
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
        'CONTROL_MODE',
        L900ProtocolConfig.buildJieliCtpJson(op: 'PUT', param: {'state': '1'}),
      ),
      addr,
      2228,
    );
    sock.send(
      L900ProtocolConfig.buildJieliCtpFrame(
        'APP_ACCESS',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'type': '1', 'ver': '34'},
        ),
      ),
      addr,
      2228,
    );
    sock.send(
      L900ProtocolConfig.buildJieliCtpFrame(
        'DATE_TIME',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'date': L900ProtocolConfig.formatJieliDate()},
        ),
      ),
      addr,
      2228,
    );
    sock.send(
      L900ProtocolConfig.buildJieliCtpFrame(
        'OPEN_RT_STREAM',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'w': '640', 'h': '480', 'fps': '25', 'format': '0'},
        ),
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
      (554, '/livestream/11', false), // RxDrone Hisilicon HD (192.168.100.1)
      (554, '/livestream/12', false), // RxDrone Hisilicon SD
      (554, '/264_rt/XXX.hd', false), // RxDrone H.264 RTSP
      (554, '/264_rt/XXX.sd', false),
      (554, '/avi_rt/front.hd', false), // RxDrone MJPEG RTSP
      (7070, '/webcam', true), // KY UFO / CooingDV + 7099 heartbeat
      (7070, '/live', true),
      (554, '/live', false),
      (554, '/stream', false),
      (554, '/ch00', false),
      (8554, '/stream', false),
      (8554, '/live', false),
    ];

    for (final ep in endpoints) {
      final client = RtspStreamClient(
        host: _resolvedDroneIp,
        port: ep.$1,
        path: ep.$2,
        send7099Heartbeat: ep.$3,
        onUnit: (u) => _deliverVideoUnit(
          u,
          transportKey: 'rtsp_${ep.$1}',
          port: ep.$1,
        ),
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
      (80, '/?action=stream'),
    ];
    for (final ep in endpoints) {
      final client = HttpMjpegClient(
        host: _resolvedDroneIp,
        port: ep.$1,
        path: ep.$2,
        onUnit: (u) => _deliverVideoUnit(
          u,
          transportKey: 'http_${ep.$1}',
          port: ep.$1,
        ),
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
      onUnit: (u) => _deliverVideoUnit(
        u,
        transportKey: 'lewei_7060',
        port: 7060,
      ),
      onConnected: (tag) {
        _detectedFamily = tag;
        _emitDiagnostics();
      },
    )..start();
  }

  void _stopSecondaryVideoClients({required String exceptTag}) {
    for (final entry in _jieliTcpClients.entries.toList()) {
      if (!exceptTag.contains('JieLi TCP:${entry.key}')) {
        entry.value.close();
        _jieliTcpClients.remove(entry.key);
      }
    }
    if (!exceptTag.contains('2224') && !exceptTag.contains('Legacy')) {
      _legacyJieliClient?.close();
      _legacyJieliClient = null;
    }
    if (!exceptTag.contains('FLOW-UFO')) {
      _flowProbeTimer?.cancel();
      _flowProbeTimer = null;
    }
    if (_lockedGenericUdpPort == null) {
      _genericWakeupTimer?.cancel();
      _genericWakeupTimer = null;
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

  void _markWifiDisconnected(String reason) {
    if (_disposed || _wifiDisconnected) return;
    _wifiDisconnected = true;
    _telemetry = _telemetry.copyWith(
      isConnected: false,
      flightState: DroneFlightState.disconnected,
    );
    _emitTelemetry();
    _emitEvent(
      DroneEventMessage(
        code: 'wifi_lost',
        title: reason,
        severity: DroneEventSeverity.warning,
      ),
      cooldown: const Duration(seconds: 5),
    );
    _emitDiagnostics();
  }

  bool _sameSubnet(String ipA, String ipB) {
    final a = ipA.split('.');
    final b = ipB.split('.');
    if (a.length != 4 || b.length != 4) return true;
    return a[0] == b[0] && a[1] == b[1] && a[2] == b[2];
  }

  Future<void> _periodicLiveRefresh() async {
    if (_disposed) return;

    final info = await WifiNetworkBridge.getWifiInfo(
      bindFirst: !_wifiInfo.boundToWifi,
    );
    _wifiInfo = info;

    if (_initialConnectedSsid.isEmpty && info.ssid.isNotEmpty) {
      _initialConnectedSsid = info.ssid;
    }

    // 1. Detecção imediata de troca/perda de Wi-Fi do drone (SSID, sub-rede ou silêncio >= 5s)
    if (_initialConnectedSsid.isNotEmpty &&
        info.ssid != _initialConnectedSsid &&
        _hadLiveDroneTraffic) {
      _markWifiDisconnected('Wi-Fi do drone desconectado (${info.ssid.isEmpty ? "sem rede" : info.ssid})');
      return;
    }
    if (_hadLiveDroneTraffic &&
        info.localIp.isNotEmpty &&
        !_sameSubnet(info.localIp, _resolvedDroneIp)) {
      _markWifiDisconnected('Rede alterada — Wi-Fi do drone desconectado');
      return;
    }
    if (_hadLiveDroneTraffic &&
        _lastAnyDroneTrafficAt != null &&
        DateTime.now().difference(_lastAnyDroneTrafficAt!).inSeconds >= 5) {
      _markWifiDisconnected('Conexão perdida com o drone (>5s sem resposta)');
      return;
    }

    final newTargetIp = _resolveTargetDroneIp(info);
    if (newTargetIp.isNotEmpty && newTargetIp != _resolvedDroneIp) {
      _resolvedDroneIp = newTargetIp;
      if (!L900ProtocolConfig.manualEndpointOverride) {
        L900ProtocolConfig.droneIp = newTargetIp;
      }
      _decodedFramesCount = 0;
      _savedCurrentSessionWinner = false;
      _startCameraDiscovery();
    }

    if (_fallbackProbesStarted ||
        L900ProtocolConfig.activeProfile == L900ProtocolProfile.cooingDv) {
      _udpListeners[2228]?.send(
        L900ProtocolConfig.buildJieliCtpFrame(
          'CTP_KEEP_ALIVE',
          L900ProtocolConfig.buildJieliCtpJson(),
        ),
        InternetAddress(_resolvedDroneIp),
        2228,
      );
      _txCount++;
    }

    // Garante que handshake FH 0x64/0x65 e HY 0x68 continuem se não estiver travado em outro protocolo
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      if (_rxIdBytes == null) {
        final initPkt = L900ProtocolConfig.buildFhCommandPacket(
          L900ProtocolConfig.funcPosiInitGps,
          L900ProtocolConfig.funcDataInitGps,
        );
        _fhControlSocket?.send(initPkt, InternetAddress(_resolvedDroneIp), 3456);
        _txCount++;
      }
      final reqPkt = L900ProtocolConfig.buildFhCommandPacket(
        L900ProtocolConfig.funcPosiRequestGps,
        L900ProtocolConfig.funcDataInitGps,
        rxId: _rxIdBytes,
      );
      _fhControlSocket?.send(reqPkt, InternetAddress(_resolvedDroneIp), 3456);
      _txCount++;
    }

    if (_tcp6080Socket == null &&
        (!_protocolLocked || _activeControlProtocol == 'hy0x58')) {
      unawaited(_connectTcp6080());
    }

    final estSec = _telemetry.isMotorsArmed
        ? ((_telemetry.batteryPercent / 0.085).round().clamp(0, 1500))
        : ((_telemetry.batteryPercent * 12).round().clamp(0, 1500));

    _telemetry = _telemetry.copyWith(
      isConnected: !_wifiDisconnected,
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

  RawDatagramSocket? get _fhControlSocket =>
      _udpListeners[L900ProtocolConfig.controlUdpPort] ??
      _udpListeners[3456] ??
      _controlSocket;

  void _sendHyFrameToPorts(List<int> pkt) {
    final addr = InternetAddress(_resolvedDroneIp);
    final targets = <int>{7080, 7081, 3456};
    if (!_protectedVideoPorts.contains(_activeControlPort)) {
      targets.add(_activeControlPort);
    }
    for (final port in targets) {
      (_udpListeners[port] ?? _controlSocket)?.send(pkt, addr, port);
      _txCount++;
    }
    if (_tcp6080Socket != null) {
      try {
        _tcp6080Socket?.add(pkt);
        _txCount++;
      } catch (_) {}
    }
  }

  Future<void> _sendFhInitHandshake() async {
    final sock = _fhControlSocket;
    if (sock == null || _disposed) return;
    final addr = InternetAddress(_resolvedDroneIp);
    final initPkt = L900ProtocolConfig.buildFhCommandPacket(
      L900ProtocolConfig.funcPosiInitGps,
      L900ProtocolConfig.funcDataInitGps,
    );
    final reqPkt = L900ProtocolConfig.buildFhCommandPacket(
      L900ProtocolConfig.funcPosiRequestGps,
      L900ProtocolConfig.funcDataInitGps,
      rxId: _rxIdBytes,
    );
    final hyMode = L900ProtocolConfig.buildHyModePacket(modeR: 0);
    final hyCtrl = L900ProtocolConfig.buildHyControlPacket();

    for (int i = 0; i < 3; i++) {
      if (_disposed) return;
      sock.send(initPkt, addr, 3456);
      sock.send(reqPkt, addr, 3456);
      _txCount += 2;
      _sendHyFrameToPorts(hyMode);
      _sendHyFrameToPorts(hyCtrl);
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  void _transmitControlTick() {
    final sock = _fhControlSocket;
    if (sock == null || _disposed) return;

    int toByte(double v) =>
        (128 + (v.clamp(-1.0, 1.0) * 127)).round().clamp(0, 255);

    final addr = InternetAddress(_resolvedDroneIp);
    final prof = L900ProtocolConfig.activeProfile;
    final rollB = toByte(_lastInput.roll);
    final pitchB = toByte(_lastInput.pitch);
    final thrB = toByte(_lastInput.throttle);
    final yawB = toByte(_lastInput.yaw);

    if (prof == L900ProtocolProfile.lewei5G || _activeControlProtocol == 's2x') {
      final pkt = L900ProtocolConfig.buildS2xControlPacket(
        roll: rollB,
        pitch: pitchB,
        throttle: thrB,
        yaw: yawB,
        flags: _lastInput.headless ? 0x10 : 0x00,
      );
      sock.send(
        pkt,
        addr,
        prof == L900ProtocolProfile.lewei5G ? 40000 : _activeControlPort,
      );
      _txCount++;
    } else if (prof == L900ProtocolProfile.cooingDv ||
        _activeControlProtocol == 'cooing') {
      final pkt = L900ProtocolConfig.buildCooingDvControlPacket(
        roll: rollB,
        pitch: pitchB,
        throttle: thrB,
        yaw: yawB,
        flags: _lastInput.headless ? 0x10 : 0x00,
      );
      sock.send(pkt, addr, 7099);
      _txCount++;
    } else if (_activeControlProtocol == 'ws') {
      final wsHb = L900ProtocolConfig.buildWsHeartbeatPacket();
      final wsCtrl = L900ProtocolConfig.buildWsControlPacket(
        roll: rollB,
        pitch: pitchB,
        throttle: thrB,
        yaw: yawB,
        headless: _lastInput.headless,
      );
      sock.send(wsHb, addr, _activeControlPort);
      sock.send(wsCtrl, addr, _activeControlPort);
      _txCount += 2;
    } else if (_activeControlProtocol == 'fh' && _protocolLocked) {
      final pkt = L900ProtocolConfig.buildFhRockerPacket(
        roll: rollB,
        pitch: pitchB,
        throttle: thrB,
        yaw: yawB,
        rxId: _rxIdBytes,
      );
      sock.send(pkt, addr, _activeControlPort);
      _txCount++;
      if (_txCount % 10 == 0) {
        final req = L900ProtocolConfig.buildFhCommandPacket(
          L900ProtocolConfig.funcPosiRequestGps,
          L900ProtocolConfig.funcDataInitGps,
          rxId: _rxIdBytes,
        );
        sock.send(req, addr, _activeControlPort);
        _txCount++;
      }
    } else {
      // HY `0x68 0x01 0x0D` + alternado `0x68 0x0B 0x08` (`protocol.d` padrão do RX DRONE)
      _hyFlipModeByte = !_hyFlipModeByte;
      if (_hyFlipModeByte) {
        _sendHyFrameToPorts(
          L900ProtocolConfig.buildHyModePacket(modeR: _hyModeR),
        );
      }
      _sendHyFrameToPorts(
        L900ProtocolConfig.buildHyControlPacket(
          roll: rollB,
          pitch: pitchB,
          throttle: thrB,
          yaw: yawB,
          flag0: _hyFlag0 | (_lastInput.headless ? 0x20 : 0),
          flag1: _hyFlag1,
          flag3: _hyFlag3,
        ),
      );
      // Enquanto autoDetect não travou em um único protocolo, sonda também `FH<` e `WS` em paralelo
      if (!_protocolLocked && _txCount % 2 == 0) {
        final fhPkt = L900ProtocolConfig.buildFhRockerPacket(
          roll: rollB,
          pitch: pitchB,
          throttle: thrB,
          yaw: yawB,
          rxId: _rxIdBytes,
        );
        sock.send(fhPkt, addr, 3456);
        _txCount++;
      }
      if (!_protocolLocked && _txCount % 10 == 0) {
        final req = L900ProtocolConfig.buildFhCommandPacket(
          L900ProtocolConfig.funcPosiRequestGps,
          L900ProtocolConfig.funcDataInitGps,
          rxId: _rxIdBytes,
        );
        sock.send(req, addr, 3456);
        _txCount++;
      }
    }

    if (_txCount % 30 == 1) _emitDiagnostics();
  }

  void _pulseHyFlags({
    int flag0Mask = 0,
    int flag1Mask = 0,
    int flag3Mask = 0,
    int modeR = 0,
    Duration duration = const Duration(milliseconds: 450),
  }) {
    _hyPulseTimer?.cancel();
    _hyFlag0 |= flag0Mask;
    _hyFlag1 |= flag1Mask;
    _hyFlag3 |= flag3Mask;
    if (modeR != 0) _hyModeR = modeR;
    _hyPulseTimer = Timer(duration, () {
      _hyFlag0 &= ~flag0Mask;
      _hyFlag1 &= ~flag1Mask;
      _hyFlag3 &= ~flag3Mask;
      _hyModeR = 0;
    });
  }

  /// Envia um comando GPS `FH<` de 8 bytes repetido 6 vezes (~240ms) como no RxDrone
  Future<void> _sendFhCommandBurst(int funcPosi, int funcData) async {
    final sock = _fhControlSocket;
    if (sock == null || _disposed) return;
    final pkt = L900ProtocolConfig.buildFhCommandPacket(
      funcPosi,
      funcData,
      rxId: _rxIdBytes,
    );
    final addr = InternetAddress(_resolvedDroneIp);
    final fhPort = _protocolLocked ? _activeControlPort : 3456;
    for (int i = 0; i < 6; i++) {
      sock.send(pkt, addr, fhPort);
      _txCount++;
      await Future.delayed(const Duration(milliseconds: 40));
    }
    _emitDiagnostics();
  }

  void _sendCtpFlightControlHex(List<int> payload) {
    if (_ctpSocket == null || _disposed) return;
    final hex = payload
        .map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0'))
        .join();
    _sendJieliCtp(
      'FLIGHT_CONTROL',
      L900ProtocolConfig.buildJieliCtpJson(
        op: 'PUT',
        param: {'data': hex},
      ),
    );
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
    _genericWakeupTimer?.cancel();
    _genericWakeupTimer = null;
    _autonomousTimer?.cancel();
    _autonomousTimer = null;
    _hyPulseTimer?.cancel();
    _hyPulseTimer = null;

    try {
      await _tcp6080Socket?.close();
    } catch (_) {}
    _tcp6080Socket = null;

    if (_ctpSocket != null) {
      try {
        _ctpSocket?.add(
          L900ProtocolConfig.buildJieliCtpFrame(
            'CLOSE_RT_STREAM',
            L900ProtocolConfig.buildJieliCtpJson(
              op: 'PUT',
              param: {'status': '1'},
            ),
          ),
        );
      } catch (_) {}
      try {
        await _ctpSocket?.close();
      } catch (_) {}
      _ctpSocket = null;
    }

    for (final c in _jieliTcpClients.values) {
      await c.close();
    }
    _jieliTcpClients.clear();

    await _legacyJieliClient?.close();
    _legacyJieliClient = null;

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
    for (final r in _portRtpReassemblers.values) {
      r.reset();
    }
    _portRtpReassemblers.clear();

    _jieli2224.reset();
    _jieli2229.reset();
    for (final r in _genericJieliReassemblers.values) {
      r.reset();
    }
    _genericJieliReassemblers.clear();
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
      imuFailed: false,
      magFailed: false,
      baroFailed: false,
      gpsFailed: false,
      magCalibrationNeeded: false,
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
    _pulseHyFlags(flag0Mask: 0x10, flag3Mask: 0x03);
    _sendCtpFlightControlHex(
      L900ProtocolConfig.buildHyControlPacket(flag0: 0x10, flag3: 0x03),
    );
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiUnlock,
        L900ProtocolConfig.funcDataUnlock,
      );
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiFlight,
        L900ProtocolConfig.funcDataTakeoff,
      );
    }
    _telemetry = _telemetry.copyWith(
      flightState: DroneFlightState.inFlight,
      isMotorsArmed: true,
    );
    _emitTelemetry();
  }

  @override
  Future<void> land() async {
    _pulseHyFlags(flag0Mask: 0x10);
    _sendCtpFlightControlHex(
      L900ProtocolConfig.buildHyControlPacket(flag0: 0x10),
    );
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiFlight,
        L900ProtocolConfig.funcDataLand,
      );
    }
    _telemetry = _telemetry.copyWith(flightState: DroneFlightState.landing);
    _emitTelemetry();
  }

  @override
  Future<void> triggerRth() async {
    _pulseHyFlags(flag1Mask: 0x20);
    _sendCtpFlightControlHex(
      L900ProtocolConfig.buildHyControlPacket(flag1: 0x20),
    );
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiFlight,
        L900ProtocolConfig.funcDataRth,
      );
    }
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
    _pulseHyFlags(flag1Mask: 0x40);
    _sendCtpFlightControlHex(
      L900ProtocolConfig.buildHyControlPacket(flag1: 0x40),
    );
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiFlight,
        L900ProtocolConfig.funcDataStop,
      );
    }
    _telemetry = _telemetry.copyWith(
      flightState: DroneFlightState.emergencyStopped,
      isMotorsArmed: false,
    );
    _emitTelemetry();
  }

  @override
  Future<void> setHeadless(bool enabled) async {
    if (enabled) {
      _hyFlag0 |= 0x20;
    } else {
      _hyFlag0 &= ~0x20;
    }
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiFlight,
        enabled
            ? L900ProtocolConfig.funcDataHeadlessOn
            : L900ProtocolConfig.funcDataHeadlessOff,
      );
    }
    _telemetry = _telemetry.copyWith(headlessMode: enabled);
    _emitTelemetry();
    _emitEvent(
      DroneEventMessage(
        code: enabled ? 'headless_on' : 'headless_off',
        title: enabled ? 'Modo Headless ativado' : 'Modo Headless desativado',
        severity: DroneEventSeverity.info,
      ),
    );
  }

  @override
  Future<void> setGpsMode(bool enabled) async {
    _manualIndoorOverride = !enabled;
    _gpsModeCandidate = enabled;
    _gpsModeStreak = 3;
    _prevGpsModeEnabled = enabled;
    _pulseHyFlags(flag1Mask: 0x04);
    _sendCtpFlightControlHex(
      L900ProtocolConfig.buildHyControlPacket(flag1: 0x04),
    );
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiGpsHold,
        enabled
            ? L900ProtocolConfig.funcDataGpsOn
            : L900ProtocolConfig.funcDataGpsOff,
      );
    }
    _telemetry = _telemetry.copyWith(
      gpsModeEnabled: enabled,
      flightModeLabel: enabled ? 'GPS' : 'Indoor',
    );
    _emitTelemetry();
    _emitEvent(
      DroneEventMessage(
        code: enabled ? 'gps_cmd_on' : 'gps_cmd_off',
        title: enabled
            ? 'Comando GPS Hold enviado ao drone'
            : 'Comando Modo Indoor (GPS OFF) enviado',
        severity:
            enabled ? DroneEventSeverity.info : DroneEventSeverity.warning,
      ),
      cooldown: const Duration(milliseconds: 800),
    );
  }

  @override
  Future<void> calibrateGyro() async {
    _pulseHyFlags(flag1Mask: 0x01);
    _sendCtpFlightControlHex(
      L900ProtocolConfig.buildHyControlPacket(flag1: 0x01),
    );
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiCalib,
        L900ProtocolConfig.funcDataCalibGyro,
      );
    }
  }

  @override
  Future<void> calibrateCompass() async {
    _pulseHyFlags(flag1Mask: 0x02);
    _sendCtpFlightControlHex(
      L900ProtocolConfig.buildHyControlPacket(flag1: 0x02),
    );
    if (!_protocolLocked || _activeControlProtocol == 'fh') {
      await _sendFhCommandBurst(
        L900ProtocolConfig.funcPosiCalib,
        L900ProtocolConfig.funcDataCalibCompass,
      );
    }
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

    if (dist > minDistanceMeters + 0.35) {
      final bearing = math.atan2(dLng, dLat) * 180.0 / math.pi;
      final yawError = ((bearing - _telemetry.yawDeg + 540) % 360) - 180;
      _lastInput = ControlInput(
        pitch: (0.22 + (dist - minDistanceMeters) / 14.0).clamp(0.22, 0.65),
        yaw: yawError.abs() > 8.0
            ? (yawError / 45.0).clamp(-0.6, 0.6)
            : 0.0,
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
    _sendJieliCtp(
      'PHOTO_CTRL',
      L900ProtocolConfig.buildJieliCtpJson(op: 'PUT'),
    );
  }

  @override
  Future<void> toggleVideoRecording(bool start) async {
    _sendJieliCtp(
      'VIDEO_CTRL',
      L900ProtocolConfig.buildJieliCtpJson(
        op: 'PUT',
        param: {'status': start ? '1' : '0'},
      ),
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
      final closeTopic =
          useDownwardCamera ? 'CLOSE_RT_STREAM' : 'CLOSE_PULL_RT_STREAM';
      _sendJieliCtp(
        closeTopic,
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'status': '1'},
        ),
      );
      await Future.delayed(const Duration(milliseconds: 100));
      if (_disposed) return;
      _startJieliTcpVideoClients();
      _sendOpenRtStream();
    }

    _legacyJieliClient?.switchCamera(useDownwardCamera);

    final camByte = useDownwardCamera ? 0x02 : 0x01;
    final addr = InternetAddress(_resolvedDroneIp);
    _fhControlSocket?.send([0x06, camByte], addr, 7099);
    _udpListeners[2228]?.send(
      L900ProtocolConfig.buildJieliCtpFrame(
        'SWITCH_CAMERA',
        L900ProtocolConfig.buildJieliCtpJson(
          op: 'PUT',
          param: {'cam': '$camByte'},
        ),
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
    _eventController.close();
    _diagController.close();
  }
}

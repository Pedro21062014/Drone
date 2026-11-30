import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import '../models/drone_telemetry.dart';

enum L900ProtocolProfile {
  rxDroneFhGps, // Protocolo EXATO extraído do RxDrone 1.0.34 (FH< UDP:3456 + JieLi CTP TCP:3333 -> UDP:2224/6666)
  autoDetect,
  lewei5G,
  fullhanVison,
  flowUfo,
  cooingDv,
}

/// Constantes reais extraídas do APK oficial RxDrone 1.0.34 (`ProtocolOfGPS` & `UDPClientGPS`)
/// e protocolos verificados da linha L900 / JieLi / FLOW-UFO / KY-UFO / Lewei.
class L900ProtocolConfig {
  /// IP padrão (sobrescrito automaticamente pelo Gateway Wi-Fi detectado: 192.168.80.1 / 192.168.1.1 / 192.168.169.1)
  static String droneIp = '192.168.80.1';

  /// Se true, força uso do IP/porta informados manualmente em SettingsDrawer mesmo se houver gateway DHCP.
  static bool manualEndpointOverride = false;

  /// Porta UDP REAL do `com.task.UDPClientGPS` (DEBUG_PORT = 3456)
  static int controlUdpPort = 3456;

  /// Porta TCP auxiliar do protocolo HY (`protocol.t0`)
  static const int hyTcpControlPort = 6080;

  /// Porta TCP REAL do protocolo JieLi CTP para abrir a câmera (`OPEN_RT_STREAM`)
  static int ctpTcpPort = 3333;

  /// Portas UDP REAIS de recepção do stream de vídeo RTP/JPEG/fragmentado do RxDrone / JieLi
  static int videoUdpPortPrimary = 6666;
  static int videoUdpPortSecondary = 2224;
  static int videoUdpPortTertiary = 2229;

  /// Portas TCP REAIS do stream de vídeo JieLi (`libjl_player.so` TCPRTStreamImpl) e controle legado (`2222`)
  static const List<int> jieliTcpVideoPorts = [2229, 2224, 2225];
  static int legacyCtpTcpPort = 2222;

  static L900ProtocolProfile activeProfile = L900ProtocolProfile.autoDetect;

  /// Intervalo real do `startGpsUdp(50)` no RxDrone = 50 ms (20 Hz)
  static const Duration controlLoopInterval = Duration(milliseconds: 50);

  /// Portas UDP candidatas para AutoDetect de vídeo FPV (RxDrone, HFun Pro, FLOW-UFO, KY-UFO, genéricos)
  static const List<int> autoDetectVideoUdpPorts = [
    2229,
    2224,
    6666,
    8800,
    8801,
    8888,
    8080,
    50000,
    1234,
    7070,
    7099,
    8000,
    9000,
    2228,
  ];

  /// IPs de gateway comuns em drones LYZRC L900 / HFun Pro / RxDrone / clones Wi-Fi
  static const List<String> fallbackGatewayIps = [
    '192.168.80.1',
    '192.168.1.1',
    '192.168.100.1',
    '192.168.8.1',
    '192.168.169.1',
    '192.168.0.1',
    '172.16.10.1',
  ];

  // Cabeçalho binário EXATO de `com.fh.util.ProtocolOfGPS`: "FH<" (0x46 0x48 0x3C)
  static const int fhHeader0 = 0x46; // 'F'
  static const int fhHeader1 = 0x48; // 'H'
  static const int fhHeader2 = 0x3C; // '<'
  static const int fhReplyHeader2 = 0x3E; // '>'

  // CMD de Joysticks (`packagingRocker` -> 11 bytes)
  static const int cmdRocker = 0x6A; // 106

  // Comandos GPS exatos (`packageGpsSMessage` -> 8 bytes: funcPosi + funcData)
  static const int funcPosiInitGps = 0x64; // 100 (`initGpsInfo`)
  static const int funcDataInitGps = 0x01;
  static const int funcPosiRequestGps = 0x65; // 101 (`requestGpsInfo`)

  static const int funcPosiFlight = 0x68; // 104
  static const int funcDataTakeoff = 0x01;
  static const int funcDataLand = 0x02;
  static const int funcDataStop = 0x04;
  static const int funcDataRth = 0x08;
  static const int funcDataStartFly = 0x10; // 16
  static const int funcDataHeadlessOn = 0x20; // 32
  static const int funcDataHeadlessOff = 0x21; // 33
  static const int funcDataClearStatus = 0x24; // 36

  static const int funcPosiUnlock = 0x67; // 103
  static const int funcDataUnlock = 0x00;
  static const int funcDataLock = 0x01;

  static const int funcPosiCalib = 0x66; // 102
  static const int funcDataCalibAccel = 0x01;
  static const int funcDataCalibCompass = 0x02;
  static const int funcDataCalibGyro = 0x03;
  static const int funcDataCalibEsc = 0x04;

  static const int funcPosiGpsHold = 0x69; // 105 (`setGpsHold`)
  static const int funcDataGpsOff = 0x02; // Indoor / Optical Flow
  static const int funcDataGpsOn = 0x04; // GPS Hold

  static const int funcPosiSpeed = 0x72; // 114 (`setSpeef`)
  static const int funcDataSpeedLow = 0x01;
  static const int funcDataSpeedHigh = 0x02;

  /// Monta pacote binário de 11 bytes IDÊNTICO a `ProtocolOfGPS.packagingRocker()`:
  /// [0x46, 0x48, 0x3C, 0x6A, 0x04, 0x00, pitch, roll, throttle, yaw, checksum]
  /// Quando `rxId` (`rxID0..3` de `0x64`) estiver disponível, aplica o hash exato de `getChecksum()`.
  static List<int> buildFhRockerPacket({
    required int roll,
    required int pitch,
    required int throttle,
    required int yaw,
    List<int>? rxId,
  }) {
    final pkt = <int>[
      fhHeader0,
      fhHeader1,
      fhHeader2,
      cmdRocker,
      0x04,
      0x00,
      pitch & 0xFF, // channel2
      roll & 0xFF, // channel1
      throttle & 0xFF, // channel3
      yaw & 0xFF, // channel4
      0x00,
    ];
    pkt[10] = _fhChecksum(pkt, 3, 7, rxId: rxId);
    return pkt;
  }

  /// Monta pacote binário de 8 bytes IDÊNTICO a `ProtocolOfGPS.packageGpsSMessage()`:
  /// [0x46, 0x48, 0x3C, funcPosi, 0x01, 0x00, funcData, checksum]
  static List<int> buildFhCommandPacket(
    int funcPosi,
    int funcData, {
    List<int>? rxId,
  }) {
    final pkt = <int>[
      fhHeader0,
      fhHeader1,
      fhHeader2,
      funcPosi & 0xFF,
      0x01,
      0x00,
      funcData & 0xFF,
      0x00,
    ];
    pkt[7] = _fhChecksum(
      pkt,
      3,
      4,
      rxId: (funcPosi & 0xFF) == funcPosiInitGps ? null : rxId,
    );
    return pkt;
  }

  /// Pacote de controle 11 bytes S2X / Fullhan alternativo (`0x66 0x80 ... 0x99`)
  static List<int> buildS2xControlPacket({
    required int roll,
    required int pitch,
    required int throttle,
    required int yaw,
    int flags = 0,
    int speedTier = 1,
  }) {
    final pkt = <int>[
      0x66,
      0x80,
      roll & 0xFF,
      pitch & 0xFF,
      throttle & 0xFF,
      yaw & 0xFF,
      flags & 0xFF,
      speedTier & 0x03,
      0x00,
      0x00,
      0x99,
    ];
    pkt[9] = _fhXorChecksum(pkt, 2, 7);
    return pkt;
  }

  /// Pacote CooingDV TC 9 bytes (`03 66 B1 B2 ACC TURN FLAGS CHK 99`)
  static List<int> buildCooingDvControlPacket({
    required int roll,
    required int pitch,
    required int throttle,
    required int yaw,
    int flags = 0,
  }) {
    final b1 = roll.clamp(1, 255);
    final b2 = pitch.clamp(1, 255);
    var acc = throttle.clamp(0, 255);
    if (acc == 1) acc = 0;
    final turn = yaw.clamp(1, 255);
    final chk = (b1 ^ b2 ^ acc ^ turn ^ flags) & 0xFF;
    return [0x03, 0x66, b1, b2, acc, turn, flags & 0xFF, chk, 0x99];
  }

  /// ACK BL60x / FLOW-UFO (48 bytes `0xEF 0x02 ...`)
  static List<int> buildFlowBl60xAck(
    int frameId,
    int fragMask, {
    int qpara = 0x324B142D,
    int cameraIndex = 0,
  }) {
    final pkt = List<int>.filled(48, 0);
    pkt[0] = 0xEF;
    pkt[1] = 0x02;
    pkt[2] = 0x30;
    pkt[3] = 0x00;
    pkt[4] = frameId & 0xFF;
    pkt[5] = (frameId >> 8) & 0xFF;
    pkt[6] = (frameId >> 16) & 0xFF;
    pkt[7] = (frameId >> 24) & 0xFF;
    pkt[8] = fragMask & 0xFF;
    pkt[9] = (fragMask >> 8) & 0xFF;
    pkt[10] = (fragMask >> 16) & 0xFF;
    pkt[11] = (fragMask >> 24) & 0xFF;
    pkt[12] = (qpara >> 24) & 0xFF;
    pkt[13] = (qpara >> 16) & 0xFF;
    pkt[14] = (qpara >> 8) & 0xFF;
    pkt[15] = qpara & 0xFF;
    pkt[16] = cameraIndex & 0xFF;
    return pkt;
  }

  /// Comando Lewei TCP:7060 (46 bytes `lewei_cmd\0` + 9 uint32 LE)
  static List<int> buildLeweiCmd(int cmd, [int arg = 0]) {
    final pkt = List<int>.filled(46, 0);
    const prefix = [0x6C, 0x65, 0x77, 0x65, 0x69, 0x5F, 0x63, 0x6D, 0x64, 0x00];
    for (int i = 0; i < prefix.length; i++) {
      pkt[i] = prefix[i];
    }
    pkt[10] = cmd & 0xFF;
    pkt[11] = (cmd >> 8) & 0xFF;
    pkt[12] = (cmd >> 16) & 0xFF;
    pkt[13] = (cmd >> 24) & 0xFF;
    pkt[14] = arg & 0xFF;
    pkt[15] = (arg >> 8) & 0xFF;
    pkt[16] = (arg >> 16) & 0xFF;
    pkt[17] = (arg >> 24) & 0xFF;
    return pkt;
  }

  static int _fhChecksum(
    List<int> buf,
    int offset,
    int length, {
    List<int>? rxId,
  }) {
    int sum = 0;
    final hasVerify = rxId != null && rxId.length >= 4 && buf[3] != funcPosiInitGps;
    final key = hasVerify
        ? (rxId[0] + rxId[1] - rxId[2] - rxId[3]) & 0xFF
        : 0;
    for (int i = 0; i < length; i++) {
      sum = (sum ^ (buf[offset + i] & 0xFF)) & 0xFF;
      if (hasVerify) {
        sum = (sum ^ key) & 0xFF;
      }
    }
    return sum;
  }

  static int _fhXorChecksum(List<int> buf, int offset, int length) {
    return _fhChecksum(buf, offset, length);
  }

  /// Pacote `protocol.d` (`0x68` TX / `0x58` RX — `ProtocolOfGpsHY`, padrão do `RX DRONE` / `192.168.80.1`)
  /// 17 bytes: `[0x68, 0x01, 0x0D, roll, pitch, throttle, yaw, cfg, flag0, flag1, flag2, flag3, 0, 0, 0, 0, xor]`
  static List<int> buildHyControlPacket({
    int roll = 128,
    int pitch = 128,
    int throttle = 128,
    int yaw = 128,
    bool headless = false,
    bool takeoff = false,
    bool land = false,
    bool rth = false,
    bool emergencyStop = false,
    bool calibGyro = false,
    bool calibCompass = false,
    int speedTier = 0,
    int flag0 = 0,
    int flag1 = 0,
    int flag3 = 0,
  }) {
    final flag0Bits = [
      emergencyStop ? 1 : 0, // S[0]: stop
      headless ? 1 : 0, // S[1]: headless
      headless ? 1 : 0, // S[2]: headless
      speedTier > 0 ? 1 : 0, // S[3]: speed > 0
      1, // S[4..7] = 0x08 (upper bits of trim=32)
      0,
      0,
      0,
    ];
    final flag1Bits = [
      emergencyStop ? 1 : 0, // S[0]: D0 stop
      0, // S[1]: F0 stop
      rth ? 1 : 0, // S[2]: H() RTH
      takeoff ? 1 : 0, // S[3]: i0() Takeoff
      land ? 1 : 0, // S[4]: j0() Land
      0, // S[5]: e0()
      calibGyro ? 1 : 0, // S[6]: c() Gyro/Acc Calib
      calibCompass ? 1 : 0, // S[7]: d() Compass Calib
    ];
    final pkt = <int>[
      0x68,
      0x01,
      0x0D,
      roll & 0xFF,
      pitch & 0xFF,
      throttle & 0xFF,
      yaw & 0xFF,
      0x20, // trim1=32, trim2=32 -> ((32<<6)&0xC0)|(32&0x3F)
      (packMsbBits(flag0Bits) | flag0) & 0xFF,
      (packMsbBits(flag1Bits) | flag1) & 0xFF,
      0x00,
      flag3 & 0xFF,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
    ];
    int xor = 0;
    for (int i = 1; i < 16; i++) {
      xor = (xor ^ (pkt[i] & 0xFF)) & 0xFF;
    }
    pkt[16] = xor;
    return pkt;
  }

  /// Pacote auxiliar `0x68 0x0B 0x08` (`protocol.d` `Q0`, alternado no loop 50ms e comandos GPS `Z(byte)`).
  static List<int> buildHyModePacket({
    int gpsCmdBits = 0, // bit 0 (`S[7]=1`) + bits 3..5 para `k(mode)`
    int? modeR,
  }) {
    final pkt = <int>[
      0x68,
      0x0B,
      0x08,
      (modeR ?? gpsCmdBits) & 0xFF,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
    ];
    int xor = 0;
    for (int i = 1; i < 11; i++) {
      xor = (xor ^ (pkt[i] & 0xFF)) & 0xFF;
    }
    pkt[11] = xor;
    return pkt;
  }

  /// Pacote `protocol.f` (`0xFF 0xFD` TX / `0xFF 0xFE` RX — `ProtocolOfGpsWS`)
  static List<int> buildWsHeartbeatPacket({
    int roll = 128,
    int pitch = 128,
    int throttle = 128,
    int yaw = 128,
  }) {
    return <int>[0xFF, 0xFD, 0x00, 0x00];
  }

  static List<int> buildWsControlPacket({
    required int roll,
    required int pitch,
    required int throttle,
    required int yaw,
    bool headless = false,
  }) {
    final flags = headless ? 0x20 : 0x00;
    final pkt = <int>[
      0xFF,
      0xFD,
      0x08,
      0x00,
      roll & 0xFF,
      pitch & 0xFF,
      throttle & 0xFF,
      yaw & 0xFF,
      flags,
      0x00,
      0x00,
    ];
    int xor = 0;
    for (int i = 2; i < 10; i++) {
      xor = (xor ^ (pkt[i] & 0xFF)) & 0xFF;
    }
    pkt[10] = xor;
    return pkt;
  }

  /// Utilitário exato de `com.rxmap.rxdrone.util.g.S(byte)` — ordem MSB-first (`S[0]=bit7 ... S[7]=bit0`).
  static List<int> msbBits(int b) => <int>[
        (b >> 7) & 1,
        (b >> 6) & 1,
        (b >> 5) & 1,
        (b >> 4) & 1,
        (b >> 3) & 1,
        (b >> 2) & 1,
        (b >> 1) & 1,
        b & 1,
      ];

  /// Utilitário exato de `com.rxmap.rxdrone.util.g.T(...)` — empacota 8 bits MSB-first (`s[0]=bit7 ... s[7]=bit0`).
  static int packMsbBits(List<int> s) {
    int out = 0;
    for (int i = 0; i < 8 && i < s.length; i++) {
      out = (out << 1) | (s[i] & 1);
    }
    return out & 0xFF;
  }

  static int u16be(int hi, int lo) => ((hi & 0xFF) << 8) | (lo & 0xFF);
  static int i16be(int hi, int lo) => u16be(hi, lo).toSigned(16);
  static int u16le(int lo, int hi) => (lo & 0xFF) | ((hi & 0xFF) << 8);
  static int i16le(int lo, int hi) => u16le(lo, hi).toSigned(16);
  static int i32le(int b0, int b1, int b2, int b3) =>
      ((b0 & 0xFF) |
              ((b1 & 0xFF) << 8) |
              ((b2 & 0xFF) << 16) |
              ((b3 & 0xFF) << 24))
          .toSigned(32);

  static String encodeHex(List<int> bytes, {int? maxBytes}) {
    final limit =
        (maxBytes != null && maxBytes < bytes.length) ? maxBytes : bytes.length;
    final sb = StringBuffer();
    for (int i = 0; i < limit; i++) {
      sb.write((bytes[i] & 0xFF).toRadixString(16).padLeft(2, '0').toUpperCase());
    }
    if (limit < bytes.length) {
      sb.write('...');
    }
    return sb.toString();
  }

  static Uint8List decodeHex(String hex) {
    final cleaned = hex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (cleaned.length < 2) return Uint8List(0);
    final len = cleaned.length ~/ 2;
    final out = Uint8List(len);
    for (int i = 0; i < len; i++) {
      out[i] = int.tryParse(cleaned.substring(i * 2, i * 2 + 2), radix: 16) ?? 0;
    }
    return out;
  }

  /// Constrói payload JSON exato do protocolo JieLi CTP (`SettingCmd.toString()` / `CmdInfo.toString()`)
  /// sempre incluindo `"errno":0` (sem `op` no `CTP_KEEP_ALIVE`!).
  static String buildJieliCtpJson({
    String? op,
    Map<String, dynamic>? param,
  }) {
    final map = <String, dynamic>{'errno': 0};
    if (op != null && op.isNotEmpty) {
      map['op'] = op;
    }
    if (param != null && param.isNotEmpty) {
      map['param'] = param;
    }
    return jsonEncode(map);
  }

  /// Constrói frame binário do protocolo JieLi CTP (`CTP:` + topicLen LE + topic + jsonLen LE + json)
  static List<int> buildJieliCtpFrame(String topic, String jsonPayload) {
    final topicBytes = utf8.encode(topic);
    final jsonBytes = utf8.encode(jsonPayload);
    return <int>[
      0x43, 0x54, 0x50, 0x3A, // "CTP:"
      topicBytes.length & 0xFF,
      (topicBytes.length >> 8) & 0xFF,
      ...topicBytes,
      jsonBytes.length & 0xFF,
      (jsonBytes.length >> 8) & 0xFF,
      (jsonBytes.length >> 16) & 0xFF,
      (jsonBytes.length >> 24) & 0xFF,
      ...jsonBytes,
    ];
  }

  /// Constrói frame legado do `CommandHub` (`TCP:2222`): `"CTP:%04d %04d %04d "` + params UTF-8.
  static List<int> buildLegacyJieliFrame(int id, int cmd, [String params = '']) {
    final paramBytes = params.isEmpty ? const <int>[] : utf8.encode(params);
    final hdr = 'CTP:${id.toString().padLeft(4, '0')} '
        '${cmd.toString().padLeft(4, '0')} '
        '${paramBytes.length.toString().padLeft(4, '0')} ';
    return <int>[...utf8.encode(hdr), ...paramBytes];
  }

  /// Formata `yyyyMMddHHmmss` exigido pelo comando `DATE_TIME` do JieLi CTP.
  static String formatJieliDate([DateTime? dt]) {
    final d = dt ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year.toString().padLeft(4, '0')}'
        '${two(d.month)}${two(d.day)}${two(d.hour)}${two(d.minute)}${two(d.second)}';
  }
}

/// Perfil/porta descobertos automaticamente no drone e salvos como padrão para reconexão imediata.
class LearnedDroneEndpoint {
  final String ssid;
  final String droneIp;
  final int controlPort;
  final String videoTransportKey; // ex: 'jieli_ctp_3333', 'flow_8800', 'udp_8888', 'rtsp_7070', 'http_8080', 'lewei_7060'
  final String videoLabel;
  final int videoPort;
  final String ctpAccessVer;
  final int ctpFormat;
  final DateTime updatedAt;

  const LearnedDroneEndpoint({
    required this.ssid,
    required this.droneIp,
    required this.controlPort,
    required this.videoTransportKey,
    required this.videoLabel,
    required this.videoPort,
    this.ctpAccessVer = '34',
    this.ctpFormat = 1,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'ssid': ssid,
        'droneIp': droneIp,
        'controlPort': controlPort,
        'videoTransportKey': videoTransportKey,
        'videoLabel': videoLabel,
        'videoPort': videoPort,
        'ctpAccessVer': ctpAccessVer,
        'ctpFormat': ctpFormat,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory LearnedDroneEndpoint.fromJson(Map<String, dynamic> json) =>
      LearnedDroneEndpoint(
        ssid: json['ssid'] as String? ?? '',
        droneIp: json['droneIp'] as String? ?? '192.168.1.1',
        controlPort: json['controlPort'] as int? ?? 3456,
        videoTransportKey: json['videoTransportKey'] as String? ?? '',
        videoLabel: json['videoLabel'] as String? ?? '',
        videoPort: json['videoPort'] as int? ?? 2229,
        ctpAccessVer: json['ctpAccessVer'] as String? ?? '34',
        ctpFormat: json['ctpFormat'] as int? ?? 1,
        updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
            DateTime.now(),
      );
}

/// Mensagem decodificada do framing TCP/UDP JieLi CTP (`CTP:...`).
class JieLiCtpMessage {
  final String topic;
  final String rawJson;
  final Map<String, dynamic> payload;
  final Map<String, dynamic> params;

  const JieLiCtpMessage({
    required this.topic,
    required this.rawJson,
    required this.payload,
    required this.params,
  });
}

/// Parser incremental para stream TCP/UDP do protocolo JieLi CTP (`CTP:`).
/// Reassembly de mensagens quebradas em múltiplos chunks ou concatenadas no mesmo buffer.
class JieLiCtpStreamParser {
  final List<int> _buffer = [];

  void clear() => _buffer.clear();

  List<JieLiCtpMessage> feed(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    if (_buffer.length + chunk.length > 128 * 1024) {
      _buffer.clear();
    }
    _buffer.addAll(chunk);

    final out = <JieLiCtpMessage>[];
    int offset = 0;

    while (offset + 10 <= _buffer.length) {
      if (_buffer[offset] != 0x43 ||
          _buffer[offset + 1] != 0x54 ||
          _buffer[offset + 2] != 0x50 ||
          _buffer[offset + 3] != 0x3A) {
        offset++;
        continue;
      }

      final topicLen = _buffer[offset + 4] | (_buffer[offset + 5] << 8);
      if (topicLen <= 0 || topicLen > 256) {
        offset += 4;
        continue;
      }
      if (offset + 6 + topicLen + 4 > _buffer.length) {
        break;
      }

      final jsonLenOff = offset + 6 + topicLen;
      final jsonLen = _buffer[jsonLenOff] |
          (_buffer[jsonLenOff + 1] << 8) |
          (_buffer[jsonLenOff + 2] << 16) |
          (_buffer[jsonLenOff + 3] << 24);
      if (jsonLen < 0 || jsonLen > 64 * 1024) {
        offset += 4;
        continue;
      }

      final totalLen = 6 + topicLen + 4 + jsonLen;
      if (offset + totalLen > _buffer.length) {
        break;
      }

      final topic = utf8.decode(
        _buffer.sublist(offset + 6, offset + 6 + topicLen),
        allowMalformed: true,
      );
      final rawJson = jsonLen > 0
          ? utf8.decode(
              _buffer.sublist(jsonLenOff + 4, jsonLenOff + 4 + jsonLen),
              allowMalformed: true,
            )
          : '{}';

      Map<String, dynamic> decoded = const {};
      Map<String, dynamic> params = const {};
      if (rawJson.trim().isNotEmpty) {
        try {
          final parsed = jsonDecode(rawJson);
          if (parsed is Map<String, dynamic>) {
            decoded = parsed;
            final p = parsed['param'];
            if (p is Map<String, dynamic>) {
              params = p;
            }
          }
        } catch (_) {}
      }

      out.add(JieLiCtpMessage(
        topic: topic,
        rawJson: rawJson,
        payload: decoded,
        params: params,
      ));
      offset += totalLen;
    }

    if (offset > 0) {
      _buffer.removeRange(0, offset);
    }
    return out;
  }
}

/// Resultado de telemetria decodificada de qualquer pacote do drone.
class ParsedDroneTelemetry {
  final bool hasUpdate;
  final double? altitudeMeters;
  final double? distanceToHomeMeters;
  final double? horizontalSpeedMs;
  final double? verticalSpeedMs;
  final double? latitude;
  final double? longitude;
  final double? rollDeg;
  final double? pitchDeg;
  final double? yawDeg;
  final int? satellites;
  final double? batteryPercent;
  final double? batteryVoltage;
  final int? lowVoltageLevel;
  final bool? gpsModeEnabled;
  final bool? gpsLocationOk;
  final int? planeFlagBit0;
  final int? planeFlagBit1;
  final String? flightModeLabel;
  final bool? isMotorsArmed;
  final bool? isRthActive;
  final bool? isLanding;
  final bool? headlessMode;
  final List<int>? rxIdBytes;
  final List<DroneEventMessage> events;
  final bool rcPhotoTrigger;
  final bool? rcVideoRecordingState;
  final double? rcBatteryPercent;
  final int? gpsQuality;
  final bool? imuFailed;
  final bool? magFailed;
  final bool? baroFailed;
  final bool? gpsFailed;
  final bool? magCalibrationNeeded;
  final String? telemetryProtocolName;
  final String? sourceTag;

  const ParsedDroneTelemetry({
    this.hasUpdate = false,
    this.altitudeMeters,
    this.distanceToHomeMeters,
    this.horizontalSpeedMs,
    this.verticalSpeedMs,
    this.latitude,
    this.longitude,
    this.rollDeg,
    this.pitchDeg,
    this.yawDeg,
    this.satellites,
    this.batteryPercent,
    this.batteryVoltage,
    this.lowVoltageLevel,
    this.gpsModeEnabled,
    this.gpsLocationOk,
    this.planeFlagBit0,
    this.planeFlagBit1,
    this.flightModeLabel,
    this.isMotorsArmed,
    this.isRthActive,
    this.isLanding,
    this.headlessMode,
    this.rxIdBytes,
    this.events = const [],
    this.rcPhotoTrigger = false,
    this.rcVideoRecordingState,
    this.rcBatteryPercent,
    this.gpsQuality,
    this.imuFailed,
    this.magFailed,
    this.baroFailed,
    this.gpsFailed,
    this.magCalibrationNeeded,
    this.telemetryProtocolName,
    this.sourceTag,
  });
}

/// Parser multi-protocolo real extraído de `com.rcfpv.rxdrone` & `com.rxmap.rxdrone`:
/// 1) `0x58` (`'X'` / `protocol.d` `ProtocolOfGpsHY`, padrão do `RX DRONE` em `192.168.80.1`)
/// 2) `FH>` (`0x46 0x48 0x3E` / `protocol.e` `ProtocolOfGPS` — frames concatenados `0x64`, `0x65`, `0x66`, `0xA0`)
/// 3) `0xFF 0xFE` (`protocol.f` `ProtocolOfGpsWS`)
/// 4) `0xA5` / `0xA5 0x5A` (`protocol.b` `ProtocolOfGpsDa`)
/// 5) `0x66 ... 0x99` (7B/15B/20B/62B) & `0xAA 0xAA 0xF2` (`protocol.g` & `protocol.i`)
/// 6) Respostas `CTP:` (`DRONE_DATA`, `FLIGHT_CONTROL`, `BAT_STATUS`, `SD_STATUS`, `GPS_INFO`)
class L900TelemetryParser {
  static ParsedDroneTelemetry parseUdp(Uint8List data) {
    if (data.length < 4) return const ParsedDroneTelemetry();

    // 1. Protocolo HY `0x58` ('X') — padrão `MainActivity.G` (`protocol_version = "3"`)
    if (data[0] == 0x58 && data.length >= 6) {
      final hy = _parseConcatenatedHyStream(data);
      if (hy.hasUpdate) return hy;
    }

    // 2. Protocolo WS `0xFF 0xFE` (`protocol.f`, `protocol_version = "4"`)
    if (data[0] == 0xFF && data[1] == 0xFE && data.length >= 6) {
      final ws = _parseWsPacket(data);
      if (ws.hasUpdate) return ws;
    }

    // 3. Protocolo FH> (`0x46 0x48 ...`, `protocol.e` / `ProtocolOfGPS`, `protocol_version = "1"`)
    for (int base = 0; base <= math.min(8, data.length - 8); base++) {
      if (data[base] == 0x46 && data[base + 1] == 0x48) {
        return _parseConcatenatedFhStream(
          base == 0 ? data : Uint8List.sublistView(data, base),
        );
      }
    }

    // 4. Protocolo DA `0xA5` (`0xA5 0x5A` ou header len `34/37/47/6/24/21`, `protocol.b`)
    if (data[0] == 0xA5 && data.length >= 6) {
      final da = _parseDaPacket(data);
      if (da.hasUpdate) return da;
    }

    // 5. Frame `0xAA 0xAA 0xF2` (`protocol.i` giro/atitude/calibração)
    if (data.length >= 16 &&
        data[0] == 0xAA &&
        data[1] == 0xAA &&
        data[2] == 0xF2) {
      final aa = _parseAaPacket(data);
      if (aa.hasUpdate) return aa;
    }

    // 6. Frame binário `0x66 ... 0x99` (`protocol.g`, `protocol.i`, S2X / Fullhan)
    if (data[0] == 0x66) {
      final s2x = _parse66Packet(data);
      if (s2x.hasUpdate) return s2x;
    }

    // 7. Envelope CTP: recebido via UDP (ex: porta 2228 CooingDV Jieli)
    if (data.length >= 10 &&
        data[0] == 0x43 &&
        data[1] == 0x54 &&
        data[2] == 0x50 &&
        data[3] == 0x3A) {
      final parser = JieLiCtpStreamParser();
      final msgs = parser.feed(data);
      for (final msg in msgs) {
        final parsed = parseCtpMessage(msg);
        if (parsed.hasUpdate) return parsed;
      }
      return const ParsedDroneTelemetry(
          hasUpdate: true, sourceTag: 'JieLi UDP CTP');
    }

    return const ParsedDroneTelemetry();
  }

  static ParsedDroneTelemetry _mergeParsedList(List<ParsedDroneTelemetry> list) {
    bool hasUpdate = false;
    double? altMeters;
    double? distMeters;
    double? hSpeed;
    double? vSpeed;
    double? lat;
    double? lng;
    double? rollDeg;
    double? pitchDeg;
    double? yawDeg;
    int? sats;
    double? battPct;
    double? volt;
    int? lowVtg;
    bool? gpsMode;
    bool? gpsLocOk;
    int? flagBit0;
    int? flagBit1;
    String? modeLabel;
    bool? armed;
    bool? rth;
    bool? landing;
    bool? headless;
    List<int>? rxIdBytes;
    final events = <DroneEventMessage>[];
    bool rcPhoto = false;
    bool? rcRecState;
    double? rcBattPct;
    int? gpsQ;
    bool? imuFail;
    bool? magFail;
    bool? baroFail;
    bool? gpsFail;
    bool? magCal;
    String? protoName;
    String? sourceTag;

    for (final parsed in list) {
      if (!parsed.hasUpdate) continue;
      hasUpdate = true;
      altMeters = parsed.altitudeMeters ?? altMeters;
      distMeters = parsed.distanceToHomeMeters ?? distMeters;
      hSpeed = parsed.horizontalSpeedMs ?? hSpeed;
      vSpeed = parsed.verticalSpeedMs ?? vSpeed;
      lat = parsed.latitude ?? lat;
      lng = parsed.longitude ?? lng;
      rollDeg = parsed.rollDeg ?? rollDeg;
      pitchDeg = parsed.pitchDeg ?? pitchDeg;
      yawDeg = parsed.yawDeg ?? yawDeg;
      sats = parsed.satellites ?? sats;
      battPct = parsed.batteryPercent ?? battPct;
      volt = parsed.batteryVoltage ?? volt;
      lowVtg = parsed.lowVoltageLevel ?? lowVtg;
      gpsMode = parsed.gpsModeEnabled ?? gpsMode;
      gpsLocOk = parsed.gpsLocationOk ?? gpsLocOk;
      flagBit0 = parsed.planeFlagBit0 ?? flagBit0;
      flagBit1 = parsed.planeFlagBit1 ?? flagBit1;
      modeLabel = parsed.flightModeLabel ?? modeLabel;
      armed = parsed.isMotorsArmed ?? armed;
      rth = parsed.isRthActive ?? rth;
      landing = parsed.isLanding ?? landing;
      headless = parsed.headlessMode ?? headless;
      rxIdBytes = parsed.rxIdBytes ?? rxIdBytes;
      if (parsed.events.isNotEmpty) events.addAll(parsed.events);
      if (parsed.rcPhotoTrigger) rcPhoto = true;
      rcRecState = parsed.rcVideoRecordingState ?? rcRecState;
      rcBattPct = parsed.rcBatteryPercent ?? rcBattPct;
      gpsQ = parsed.gpsQuality ?? gpsQ;
      imuFail = parsed.imuFailed ?? imuFail;
      magFail = parsed.magFailed ?? magFail;
      baroFail = parsed.baroFailed ?? baroFail;
      gpsFail = parsed.gpsFailed ?? gpsFail;
      magCal = parsed.magCalibrationNeeded ?? magCal;
      protoName = parsed.telemetryProtocolName ?? protoName;
      sourceTag = parsed.sourceTag ?? sourceTag;
    }

    if (!hasUpdate) return const ParsedDroneTelemetry();
    return ParsedDroneTelemetry(
      hasUpdate: true,
      altitudeMeters: altMeters,
      distanceToHomeMeters: distMeters,
      horizontalSpeedMs: hSpeed,
      verticalSpeedMs: vSpeed,
      latitude: lat,
      longitude: lng,
      rollDeg: rollDeg,
      pitchDeg: pitchDeg,
      yawDeg: yawDeg,
      satellites: sats,
      batteryPercent: battPct,
      batteryVoltage: volt,
      lowVoltageLevel: lowVtg,
      gpsModeEnabled: gpsMode,
      gpsLocationOk: gpsLocOk,
      planeFlagBit0: flagBit0,
      planeFlagBit1: flagBit1,
      flightModeLabel: modeLabel,
      isMotorsArmed: armed,
      isRthActive: rth,
      isLanding: landing,
      headlessMode: headless,
      rxIdBytes: rxIdBytes,
      events: events,
      rcPhotoTrigger: rcPhoto,
      rcVideoRecordingState: rcRecState,
      rcBatteryPercent: rcBattPct,
      gpsQuality: gpsQ,
      imuFailed: imuFail,
      magFailed: magFail,
      baroFailed: baroFail,
      gpsFailed: gpsFail,
      magCalibrationNeeded: magCal,
      telemetryProtocolName: protoName,
      sourceTag: sourceTag,
    );
  }

  static ParsedDroneTelemetry _parseConcatenatedFhStream(Uint8List stream) {
    if (stream.length < 8) return const ParsedDroneTelemetry();
    final frames = <ParsedDroneTelemetry>[];

    int pos = 0;
    while (pos + 8 <= stream.length) {
      if (stream[pos] != 0x46 || stream[pos + 1] != 0x48) {
        final nextFh = _findNextFh(stream, pos + 1);
        if (nextFh < 0) break;
        pos = nextFh;
        continue;
      }

      final payloadLen = stream[pos + 4] | (stream[pos + 5] << 8);
      final expectedLen = 7 + payloadLen;
      final int frameLen;
      if (payloadLen >= 1 &&
          payloadLen <= 512 &&
          pos + expectedLen <= stream.length) {
        frameLen = expectedLen;
      } else if (pos == 0) {
        frameLen = stream.length;
      } else {
        break;
      }

      final frame = Uint8List.sublistView(stream, pos, pos + frameLen);
      frames.add(_parseSingleFhPacket(frame));
      pos += frameLen;
    }

    return _mergeParsedList(frames);
  }

  static int _findNextFh(Uint8List data, int start) {
    for (int i = start; i + 7 < data.length; i++) {
      if (data[i] == 0x46 && data[i + 1] == 0x48) return i;
    }
    return -1;
  }

  static ParsedDroneTelemetry _parseSingleFhPacket(Uint8List data) {
    if (data.length < 8) return const ParsedDroneTelemetry();
    final cmd = data[3];

    // 0x64 (100): Resposta initGpsInfo -> versão + rxID0..3 em data[14..17] quando len == 16
    if (cmd == L900ProtocolConfig.funcPosiInitGps) {
      List<int>? rxId;
      if (data.length >= 18 && data[4] == 16) {
        rxId = List<int>.unmodifiable(data.sublist(14, 18));
      }
      return ParsedDroneTelemetry(
        hasUpdate: true,
        rxIdBytes: rxId,
        sourceTag: 'RxDrone FH> 0x64 (${data.length}B)',
      );
    }

    // 0x66 (102): Eventos de calibração & status do controle/drone (`handleMessage`)
    if (cmd == L900ProtocolConfig.funcPosiCalib) {
      final evt = _decodeFhStatusEvent(data[6]);
      return ParsedDroneTelemetry(
        hasUpdate: true,
        events: evt == null ? const [] : [evt],
        sourceTag: 'RxDrone FH> 0x66(0x${data[6].toRadixString(16)})',
      );
    }

    // 0xA0 (160): Disparo de foto / vídeo pelo botão do rádio controle físico
    if (cmd == 0xA0) {
      final code = data[6];
      if (code == 1) {
        return ParsedDroneTelemetry(
          hasUpdate: true,
          rcPhotoTrigger: true,
          events: [
            DroneEventMessage(
              code: 'rc_photo',
              title: 'Foto disparada pelo controle remoto',
              severity: DroneEventSeverity.info,
            ),
          ],
          sourceTag: 'RxDrone FH> 0xA0 photo',
        );
      }
      if (code == 2 || code == 4) {
        final rec = code == 2;
        return ParsedDroneTelemetry(
          hasUpdate: true,
          rcVideoRecordingState: rec,
          events: [
            DroneEventMessage(
              code: rec ? 'rc_rec_start' : 'rc_rec_stop',
              title: rec
                  ? 'Gravação iniciada pelo controle remoto'
                  : 'Gravação parada pelo controle remoto',
              severity:
                  rec ? DroneEventSeverity.warning : DroneEventSeverity.info,
            ),
          ],
          sourceTag: 'RxDrone FH> 0xA0 video=$rec',
        );
      }
      return ParsedDroneTelemetry(
        hasUpdate: true,
        sourceTag: 'RxDrone FH> 0xA0($code)',
      );
    }

    // 0x65 (101): Telemetria principal `ProtocolOfGPS.setPlaneData` (>= 30 bytes)
    if (cmd == L900ProtocolConfig.funcPosiRequestGps && data.length >= 30) {
      final bd = ByteData.sublistView(data);

      // [6..7] Roll, [8..9] Pitch, [10..11] Yaw (uint16 LE em décimos de grau)
      final rawRoll = bd.getUint16(6, Endian.little);
      final rollDeg =
          rawRoll <= 1800 ? rawRoll / 10.0 : -(0xFFFF - rawRoll) / 10.0;
      final rawPitch = bd.getUint16(8, Endian.little);
      final pitchDeg =
          rawPitch <= 1800 ? rawPitch / 10.0 : -(0xFFFF - rawPitch) / 10.0;
      final rawYaw = bd.getUint16(10, Endian.little);
      final yawDeg = rawYaw <= 1800
          ? ((360.0 - rawYaw / 10.0) % 360.0)
          : (((0xFFFF - rawYaw) / 10.0) % 360.0);

      // [12] Flags do drone: bits 0..3 = armamento/RTH/failsafe, bits 4..7 = modo GPS/Indoor/TakeOff/...
      final flagBit0 = data[12] & 0x0F;
      final flagBit1 = (data[12] >> 4) & 0x0F;

      // [13..14] Distância (uint16 LE / 10), [15] Vel H (/ 10), [16..17] Altitude (int16 LE / 10), [18] Vel V (/ 10)
      final distMeters = bd.getUint16(13, Endian.little) / 10.0;
      final hSpeed = (data[15] & 0xFF) / 10.0;
      final altMeters = bd.getInt16(16, Endian.little) / 10.0;
      final vSpeed = data[18].toSigned(8) / 10.0;

      // [19] Satélites (bits 0..5) + IsLowVtg1 (0x40) + IsLowVtg2 (0x80)
      final sats = data[19] & 0x3F;
      final lowVtg = (data[19] & 0x80) != 0
          ? 2
          : ((data[19] & 0x40) != 0 ? 1 : 0);

      // [20] gpsFine (bit 0 = 0x01), headless (0x02), saúde de sensores (0x04/0x08/0x20),
      // e bit 6 (0x40): `planeGpsFine` no ProtocolOfGPS 1.0.34 ou `GpsFailed` no protocol.e se sats==0
      final gpsFineBit0 = (data[20] & 0x01) != 0;
      final headlessBit = (data[20] & 0x02) != 0;
      final insFailedBit = (data[20] & 0x04) != 0;
      final baroFailedBit = (data[20] & 0x08) != 0;
      final hzMagCalBit = (data[20] & 0x10) != 0;
      final magFailedBit = (data[20] & 0x20) != 0;
      final bit6Set = (data[20] & 0x40) != 0;
      final gpsLocationOk = gpsFineBit0 || (bit6Set && sats >= 4);
      final gpsFailedBit = bit6Set && !gpsFineBit0 && sats == 0;

      // [21..24] Latitude (int32 LE / 1e7), [25..28] Longitude (int32 LE / 1e7)
      double? lat;
      double? lng;
      final rawLat = bd.getInt32(21, Endian.little) / 1e7;
      final rawLng = bd.getInt32(25, Endian.little) / 1e7;
      if ((rawLat.abs() > 0.0001 || rawLng.abs() > 0.0001) &&
          rawLat.abs() <= 90.0 &&
          rawLng.abs() <= 180.0) {
        lat = rawLat;
        lng = rawLng;
      }

      // [29] Bateria real do drone `planeBatVal` (0..100%)
      double? battPct;
      double? volt;
      if (data[29] <= 100) {
        battPct = data[29].toDouble();
        volt = _estimate2SVoltage(battPct);
      }

      // Modo GPS vs Indoor:
      // `planeFlagBit1 == 8` -> 'Indoor' (GPS desligado no controle/app)
      // `planeFlagBit1 == 1/4/5/6/7` -> GPS ativo
      // Nota: `flagBit1 == 0` mantém o estado atual sem oscilar por contagem de satélites.
      bool? gpsModeEnabled;
      if (flagBit1 == 8) {
        gpsModeEnabled = false;
      } else if (flagBit1 == 1 ||
          flagBit1 == 4 ||
          flagBit1 == 5 ||
          flagBit1 == 6 ||
          flagBit1 == 7) {
        gpsModeEnabled = true;
      }

      final modeLabel = switch (flagBit1) {
        1 => 'GPS',
        2 => 'Decolando',
        3 => 'Pousando',
        4 => 'RTH',
        5 => 'Follow',
        6 => 'Waypoint',
        7 => 'Órbita',
        8 => 'Indoor',
        _ => '',
      };

      bool? armed;
      if (flagBit0 == 1 || flagBit0 == 2 || flagBit1 == 2) {
        armed = true;
      } else if (flagBit0 == 0 && altMeters < 0.35) {
        armed = false;
      }

      final rth =
          flagBit1 == 4 || flagBit0 == 4 || flagBit0 == 5 || flagBit0 == 6;
      final landing = flagBit1 == 3 || flagBit0 == 7;

      return ParsedDroneTelemetry(
        hasUpdate: true,
        altitudeMeters:
            (altMeters >= -50.0 && altMeters <= 800.0) ? altMeters : null,
        distanceToHomeMeters:
            (distMeters >= 0.0 && distMeters <= 5000.0) ? distMeters : null,
        horizontalSpeedMs: hSpeed <= 40.0 ? hSpeed : null,
        verticalSpeedMs: vSpeed.abs() <= 25.0 ? vSpeed : null,
        latitude: lat,
        longitude: lng,
        rollDeg: rollDeg,
        pitchDeg: pitchDeg,
        yawDeg: ((yawDeg % 360.0) + 360.0) % 360.0,
        satellites: sats,
        batteryPercent: battPct,
        batteryVoltage: volt,
        lowVoltageLevel: lowVtg,
        gpsModeEnabled: gpsModeEnabled,
        gpsLocationOk: gpsLocationOk,
        planeFlagBit0: flagBit0,
        planeFlagBit1: flagBit1,
        flightModeLabel: modeLabel,
        isMotorsArmed: armed,
        isRthActive: rth,
        isLanding: landing,
        headlessMode: headlessBit ? true : null,
        imuFailed: insFailedBit,
        magFailed: magFailedBit,
        baroFailed: baroFailedBit,
        gpsFailed: gpsFailedBit,
        magCalibrationNeeded: hzMagCalBit,
        telemetryProtocolName: 'FH> 0x65',
        sourceTag:
            'RxDrone FH> 0x65 (${data.length}B bat=${data[29]}% sat=$sats mode=$modeLabel)',
      );
    }

    // Fallback para variantes curtas FH> (14..29B) caso um clone não envie 30B completo
    if (data.length >= 14) {
      final bd = ByteData.sublistView(data);
      final candAlt = bd.getInt16(6, Endian.little) / 10.0;
      final candDist = bd.getUint16(8, Endian.little) / 10.0;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        altitudeMeters:
            (candAlt >= -50.0 && candAlt <= 800.0) ? candAlt : null,
        distanceToHomeMeters:
            (candDist >= 0.0 && candDist <= 5000.0) ? candDist : null,
        sourceTag: 'RxDrone FH> short cmd=0x${cmd.toRadixString(16)} (${data.length}B)',
      );
    }

    return ParsedDroneTelemetry(
      hasUpdate: true,
      sourceTag: 'RxDrone FH> cmd=0x${cmd.toRadixString(16)} (${data.length}B)',
    );
  }

  static DroneEventMessage? _decodeFhStatusEvent(int code) {
    switch (code) {
      case 0x10:
        return DroneEventMessage(
          code: 'cal_accel_start',
          title: 'Iniciando calibração do acelerômetro...',
          severity: DroneEventSeverity.info,
        );
      case 0x11:
        return DroneEventMessage(
          code: 'cal_accel_ok',
          title: 'Acelerômetro calibrado com sucesso!',
          severity: DroneEventSeverity.success,
        );
      case 0x12:
        return DroneEventMessage(
          code: 'cal_accel_fail',
          title: 'Falha na calibração do acelerômetro',
          severity: DroneEventSeverity.error,
        );
      case 0x20:
      case 0x25:
        return DroneEventMessage(
          code: 'cal_compass_horiz',
          title: 'Calibração da bússola: gire o drone na horizontal (360°)',
          severity: DroneEventSeverity.info,
        );
      case 0x23:
      case 0x24:
      case 0x26:
        return DroneEventMessage(
          code: 'cal_compass_vert',
          title: 'Horizontal OK! Gire o drone na vertical (nariz p/ baixo)',
          severity: DroneEventSeverity.warning,
        );
      case 0x21:
        return DroneEventMessage(
          code: 'cal_compass_ok',
          title: 'Bússola calibrada com sucesso!',
          severity: DroneEventSeverity.success,
        );
      case 0x22:
        return DroneEventMessage(
          code: 'cal_compass_fail',
          title: 'Falha na calibração da bússola',
          severity: DroneEventSeverity.error,
        );
      case 0x30:
        return DroneEventMessage(
          code: 'cal_gyro_start',
          title: 'Iniciando calibração do giroscópio...',
          severity: DroneEventSeverity.info,
        );
      case 0x31:
        return DroneEventMessage(
          code: 'cal_gyro_ok',
          title: 'Giroscópio calibrado com sucesso!',
          severity: DroneEventSeverity.success,
        );
      case 0x32:
        return DroneEventMessage(
          code: 'cal_gyro_fail',
          title: 'Falha na calibração do giroscópio',
          severity: DroneEventSeverity.error,
        );
      case 0x40:
        return DroneEventMessage(
          code: 'cal_esc_start',
          title: 'Iniciando calibração ESC...',
          severity: DroneEventSeverity.info,
        );
      case 0x81:
        return DroneEventMessage(
          code: 'stop_emergency',
          title: 'Parada de emergência acionada pelo drone!',
          severity: DroneEventSeverity.error,
        );
      case 0x82:
        return DroneEventMessage(
          code: 'land_nogps',
          title: 'Pouso iniciado (sem sinal GPS)',
          severity: DroneEventSeverity.warning,
        );
      case 0x83:
        return DroneEventMessage(
          code: 'land_gps',
          title: 'Pouso iniciado (GPS ativo)',
          severity: DroneEventSeverity.info,
        );
      case 0x84:
        return DroneEventMessage(
          code: 'stick_lock',
          title: 'Motores travados pelos sticks do controle',
          severity: DroneEventSeverity.info,
        );
      case 0x85:
        return DroneEventMessage(
          code: 'idle_stop',
          title: 'Motores desligados por inatividade',
          severity: DroneEventSeverity.info,
        );
      case 0x87:
        return DroneEventMessage(
          code: 'tilt_stop',
          title: 'Proteção de inclinação acionada — motores parados',
          severity: DroneEventSeverity.error,
        );
      case 0x88:
      case 0x89:
        return DroneEventMessage(
          code: 'app_stop',
          title: 'Motores parados por comando do App',
          severity: DroneEventSeverity.warning,
        );
      case 0x8A:
      case 0x8B:
        return DroneEventMessage(
          code: 'rtl_land',
          title: 'Pouso RTH acionado!',
          severity: DroneEventSeverity.warning,
        );
      case 0x91:
      case 0x92:
        return DroneEventMessage(
          code: 'app_land',
          title: 'Pouso automático iniciado',
          severity: DroneEventSeverity.info,
        );
      case 0x93:
        return DroneEventMessage(
          code: 'low_bat_land',
          title: 'Pouso automático por bateria baixa!',
          severity: DroneEventSeverity.error,
        );
      case 0x94:
      case 0x95:
        return DroneEventMessage(
          code: 'failsafe_land',
          title: 'Pouso de segurança por perda de sinal!',
          severity: DroneEventSeverity.error,
        );
      default:
        return null;
    }
  }

  static ParsedDroneTelemetry _parseConcatenatedHyStream(Uint8List stream) {
    final frames = <ParsedDroneTelemetry>[];
    int pos = 0;
    while (pos + 4 <= stream.length) {
      if (stream[pos] != 0x58) {
        pos++;
        continue;
      }
      final payloadLen = stream[pos + 2] & 0xFF;
      final expectedLen = payloadLen + 4;
      final int frameLen;
      if (payloadLen >= 1 &&
          payloadLen <= 120 &&
          pos + expectedLen <= stream.length) {
        frameLen = expectedLen;
      } else if (pos == 0) {
        frameLen = stream.length;
      } else {
        break;
      }
      final slice = Uint8List.sublistView(stream, pos, pos + frameLen);
      frames.add(_parseSingleHyPacket(slice));
      pos += frameLen;
    }
    return _mergeParsedList(frames);
  }

  /// Decodifica protocolo `protocol.d` (`0x58` RX / `0x68` TX — `ProtocolOfGpsHY`, padrão do `RX DRONE`).
  static ParsedDroneTelemetry _parseSingleHyPacket(Uint8List data) {
    if (data.length < 4 || data[0] != 0x58) return const ParsedDroneTelemetry();
    final type = data[1] & 0xFF;
    final len = data[2] & 0xFF;

    // 0x8B (139): Estado de atitude, bateria %, GPS, sensores, calibração, modo de voo e shutter RC
    if (type == 0x8B) {
      if (len == 14 && data.length >= 18) {
        return _parseHy8bLen14(data);
      }
      if (data.length >= 14) {
        return _parseHy8bLen11(data);
      }
    }

    // 0x8C (140): Posição GPS, altitude ((u2 - 1000)/10), distância, vel H/V (`d.b1`)
    if (type == 0x8C && data.length >= 15) {
      final lngRaw = L900ProtocolConfig.i32le(data[3], data[4], data[5], data[6]);
      final latRaw = L900ProtocolConfig.i32le(data[7], data[8], data[9], data[10]);
      final S = L900ProtocolConfig.msbBits(data[12]);
      final S2 = L900ProtocolConfig.msbBits(data[13]);
      final S3 = L900ProtocolConfig.msbBits(data[14]);
      final altHi = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, S[4], S[5], S[6], S[7]]);
      final distLo = L900ProtocolConfig.packMsbBits([S2[4], S2[5], S2[6], S2[7], S[0], S[1], S[2], S[3]]);
      final distHi = L900ProtocolConfig.packMsbBits([0, 0, 0, S3[7], S2[0], S2[1], S2[2], S2[3]]);
      final alt = (L900ProtocolConfig.u16be(altHi, data[11]) - 1000) / 10.0;
      final dist = L900ProtocolConfig.u16be(distHi, distLo) / 10.0;
      final hSpd = L900ProtocolConfig.packMsbBits([0, S3[0], S3[1], S3[2], S3[3], S3[4], S3[5], S3[6]]) / 10.0;
      final vSpd = (data.length >= 17 || (data.length >= 16 && len >= 13))
          ? data[15].toSigned(8) / 10.0
          : null;
      final lat = latRaw / 1e7;
      final lng = lngRaw / 1e7;
      final coordsValid = (lat.abs() > 0.0001 || lng.abs() > 0.0001) &&
          lat.abs() <= 90.0 &&
          lng.abs() <= 180.0;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        latitude: coordsValid ? lat : null,
        longitude: coordsValid ? lng : null,
        altitudeMeters: (alt >= -50.0 && alt <= 800.0) ? alt : null,
        distanceToHomeMeters: (dist >= 0.0 && dist <= 5000.0) ? dist : null,
        horizontalSpeedMs: hSpd <= 40.0 ? hSpd : null,
        verticalSpeedMs:
            (vSpd != null && vSpd.abs() <= 25.0) ? vSpd : null,
        telemetryProtocolName: 'HY 0x58',
        sourceTag: 'RxDrone HY 0x58:0x8C',
      );
    }

    // 0x8E (142): Tensão da bateria + qualidade GPS + interferência magnética (`d.c1`)
    if (type == 0x8E && data.length >= 7) {
      final S = L900ProtocolConfig.msbBits(data[4]);
      final S2 = L900ProtocolConfig.msbBits(data[5]);
      final S3 = L900ProtocolConfig.msbBits(data[6]);
      final t2 = L900ProtocolConfig.packMsbBits([S2[6], S2[7], S[0], S[1], S[2], S[3], S[4], S[5]]);
      final t3 = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, S2[2], S2[3], S2[4], S2[5]]);
      final t4 = L900ProtocolConfig.packMsbBits([S3[2], S3[3], S3[4], S3[5], S3[6], S3[7], S2[0], S2[1]]);
      final t5 = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S3[0], S3[1]]);
      final rawVolt = L900ProtocolConfig.u16be(t3, t2);
      final gpsQ = L900ProtocolConfig.u16be(t5, t4);
      final volt = rawVolt > 0 ? (rawVolt / 100.0).clamp(3.0, 14.0) : null;
      final batt = volt != null ? _voltageToPercent(volt) : null;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        batteryVoltage: volt,
        batteryPercent: batt,
        gpsQuality: gpsQ,
        telemetryProtocolName: 'HY 0x58',
        sourceTag: 'RxDrone HY 0x58:0x8E',
      );
    }

    // 0x8F (143) e 0x9C (156): Tensão, Bateria %, IndoorMode, Distância, RC Bat, IMUFailed, MagFailed (`d.d1`/`d.e1`)
    if ((type == 0x8F || type == 0x9C) && data.length >= 11) {
      final S = L900ProtocolConfig.msbBits(data[4]);
      final S2 = L900ProtocolConfig.msbBits(data[5]);
      final S3 = L900ProtocolConfig.msbBits(data[6]);
      final S4 = L900ProtocolConfig.msbBits(data[7]);
      final S5 = L900ProtocolConfig.msbBits(data[8]);
      final S6 = L900ProtocolConfig.msbBits(data[9]);
      final S7 = L900ProtocolConfig.msbBits(data[10]);

      final t2 = L900ProtocolConfig.packMsbBits([S2[6], S2[7], S[0], S[1], S[2], S[3], S[4], S[5]]);
      final t3 = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, S2[2], S2[3], S2[4], S2[5]]);
      final t4 = L900ProtocolConfig.packMsbBits([S3[2], S3[3], S3[4], S3[5], S3[6], S3[7], S2[0], S2[1]]);
      final t5 = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S3[0], S3[1]]);

      final rawVolt = L900ProtocolConfig.u16be(t3, t2);
      final gpsQ = L900ProtocolConfig.u16be(t5, t4);
      final indoor = S4[7] == 1;
      final t6 = L900ProtocolConfig.packMsbBits([0, S4[0], S4[1], S4[2], S4[3], S4[4], S4[5], S4[6]]);
      final volt = rawVolt > 0 ? (rawVolt / 100.0).clamp(3.0, 14.0) : null;
      final batt = (t6 > 0 && t6 <= 100)
          ? t6.toDouble()
          : (volt != null ? _voltageToPercent(volt) : null);

      final longDist = S5[7] == 1;
      final t7 = L900ProtocolConfig.packMsbBits([S6[7], S5[0], S5[1], S5[2], S5[3], S5[4], S5[5], S5[6]]);
      final t8 = L900ProtocolConfig.packMsbBits([0, 0, 0, S6[2], S6[3], S6[4], S6[5], S6[6]]);
      final distRaw = L900ProtocolConfig.u16be(t8, t7);
      final dist = longDist ? distRaw.toDouble() : (distRaw / 10.0);

      final rcBatRaw = L900ProtocolConfig.packMsbBits([0, S7[3], S7[4], S7[5], S7[6], S7[7], S6[0], S6[1]]);
      final imuFail = S7[2] == 1;
      final magFail = S7[0] == 1;
      bool? magCal;
      if (type == 0x9C && data.length >= 13) {
        final S9 = L900ProtocolConfig.msbBits(data[12]);
        magCal = S9[6] == 1;
      }

      return ParsedDroneTelemetry(
        hasUpdate: true,
        batteryPercent: batt,
        batteryVoltage: volt ?? (batt != null ? _estimate2SVoltage(batt) : null),
        gpsModeEnabled: indoor ? false : null,
        flightModeLabel: indoor ? 'Indoor' : null,
        distanceToHomeMeters: dist <= 5000.0 ? dist : null,
        rcBatteryPercent: rcBatRaw > 0 ? (rcBatRaw <= 100 ? rcBatRaw.toDouble() : 100.0) : null,
        gpsQuality: gpsQ,
        imuFailed: imuFail,
        magFailed: magFail,
        magCalibrationNeeded: magCal,
        telemetryProtocolName: 'HY 0x58',
        sourceTag: 'RxDrone HY 0x58:0x${type.toRadixString(16)}',
      );
    }

    // 0x9D (157) e 0xAC (172): GPS lat/lon/alt/dist/vel (`d.f1` / `d.g1`)
    if (type == 0x9D && data.length >= 16) {
      final lng = L900ProtocolConfig.i32le(data[3], data[4], data[5], data[6]) / 1e7;
      final lat = L900ProtocolConfig.i32le(data[7], data[8], data[9], data[10]) / 1e7;
      final alt = L900ProtocolConfig.i16be(data[12], data[11]) / 10.0;
      final dist = L900ProtocolConfig.u16be(data[14], data[13]).toDouble();
      final hSpd = (data[15] & 0xFF) / 10.0;
      final vSpd = data.length >= 17 ? data[16].toSigned(8) / 10.0 : null;
      final coordsValid = (lat.abs() > 0.0001 || lng.abs() > 0.0001) &&
          lat.abs() <= 90.0 &&
          lng.abs() <= 180.0;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        latitude: coordsValid ? lat : null,
        longitude: coordsValid ? lng : null,
        altitudeMeters: (alt >= -50.0 && alt <= 800.0) ? alt : null,
        distanceToHomeMeters: (dist >= 0.0 && dist <= 5000.0) ? dist : null,
        horizontalSpeedMs: hSpd <= 40.0 ? hSpd : null,
        verticalSpeedMs:
            (vSpd != null && vSpd.abs() <= 25.0) ? vSpd : null,
        telemetryProtocolName: 'HY 0x58',
        sourceTag: 'RxDrone HY 0x58:0x9D',
      );
    }

    if (type == 0xAC && data.length >= 17) {
      final lng = L900ProtocolConfig.i32le(data[3], data[4], data[5], data[6]) / 1e7;
      final lat = L900ProtocolConfig.i32le(data[7], data[8], data[9], data[10]) / 1e7;
      final alt = (L900ProtocolConfig.u16be(data[12], data[11]) - 1000) / 10.0;
      final dist = L900ProtocolConfig.u16be(data[14], data[13]).toDouble();
      final hSpd = L900ProtocolConfig.u16be(data[16], data[15]) / 10.0;
      final vSpd = data.length >= 19
          ? L900ProtocolConfig.i16be(data[18], data[17]) / 10.0
          : null;
      final coordsValid = (lat.abs() > 0.0001 || lng.abs() > 0.0001) &&
          lat.abs() <= 90.0 &&
          lng.abs() <= 180.0;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        latitude: coordsValid ? lat : null,
        longitude: coordsValid ? lng : null,
        altitudeMeters: (alt >= -50.0 && alt <= 800.0) ? alt : null,
        distanceToHomeMeters: (dist >= 0.0 && dist <= 5000.0) ? dist : null,
        horizontalSpeedMs: hSpd <= 40.0 ? hSpd : null,
        verticalSpeedMs:
            (vSpd != null && vSpd.abs() <= 25.0) ? vSpd : null,
        telemetryProtocolName: 'HY 0x58',
        sourceTag: 'RxDrone HY 0x58:0xAC',
      );
    }

    return ParsedDroneTelemetry(
      hasUpdate: true,
      telemetryProtocolName: 'HY 0x58',
      sourceTag: 'RxDrone HY 0x58:0x${type.toRadixString(16)} (${data.length}B)',
    );
  }

  static ParsedDroneTelemetry _parseHy8bLen14(Uint8List data) {
    final S = L900ProtocolConfig.msbBits(data[10]);
    final S2 = L900ProtocolConfig.msbBits(data[11]);
    final S3 = L900ProtocolConfig.msbBits(data[12]);
    final S4 = L900ProtocolConfig.msbBits(data[13]);
    final S5 = L900ProtocolConfig.msbBits(data[14]);
    final S6 = L900ProtocolConfig.msbBits(data[15]);
    final S7 = L900ProtocolConfig.msbBits(data[16]);
    final S9 = L900ProtocolConfig.msbBits(data[9]);

    final u2 = L900ProtocolConfig.u16be(data[4], data[3]);
    final u3 = L900ProtocolConfig.u16be(data[6], data[5]);
    final u4 = L900ProtocolConfig.u16be(data[8], data[7]);
    final rollDeg = u2 <= 18000 ? u2 / 100.0 : (u2 - 65535) / 100.0;
    final pitchDeg = u3 <= 18000 ? u3 / 100.0 : (u3 - 65535) / 100.0;
    final yawDeg = u4 <= 18000 ? (u4 / 100.0) : (360.0 - (65535 - u4) / 100.0);

    final batVal = L900ProtocolConfig.packMsbBits([0, S2[2], S2[3], S2[4], S2[5], S2[6], S2[7], S[0]]);
    final lowBat = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S2[0], S2[1]]);
    final armedBits = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S3[3], S3[4]]);
    final flyMode = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, S4[7], S3[0], S3[1], S3[2]]);
    final sats = L900ProtocolConfig.packMsbBits([0, 0, 0, S5[1], S5[2], S5[3], S5[4], S5[5]]);
    final gpsFine = S5[0] == 1;
    final gpsQ = L900ProtocolConfig.packMsbBits([0, S6[1], S6[2], S6[3], S6[4], S6[5], S6[6], S6[7]]);
    final gpsMode = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S7[7], S6[0]]);

    final bool? gpsModeEnabled =
        gpsMode == 1 ? true : (gpsMode == 2 ? false : null);
    final modeLabel = switch (flyMode) {
      1 => 'RTH',
      2 => 'Follow',
      3 => 'Órbita',
      4 => 'Waypoint',
      _ => gpsMode == 2 ? 'Indoor' : (gpsMode == 1 ? 'GPS' : ''),
    };

    final events = <DroneEventMessage>[];
    if (S4[3] == 1) {
      events.add(DroneEventMessage(
        code: 'rc_photo',
        title: 'Foto disparada pelo controle remoto',
        severity: DroneEventSeverity.info,
      ));
    }

    return ParsedDroneTelemetry(
      hasUpdate: true,
      rollDeg: rollDeg,
      pitchDeg: pitchDeg,
      yawDeg: ((yawDeg % 360.0) + 360.0) % 360.0,
      batteryPercent: (batVal > 0 && batVal <= 100) ? batVal.toDouble() : null,
      batteryVoltage: (batVal > 0 && batVal <= 100) ? _estimate2SVoltage(batVal.toDouble()) : null,
      lowVoltageLevel: lowBat,
      isMotorsArmed: armedBits != 0 || S4[0] == 1,
      isRthActive: flyMode == 1,
      isLanding: S5[7] == 1,
      flightModeLabel: modeLabel,
      satellites: sats,
      gpsLocationOk: gpsFine,
      gpsModeEnabled: gpsModeEnabled,
      gpsQuality: gpsQ,
      // DebugInfo: InsInitOk/BaroInitOk/MagInitOk/GpsInitOk (1=normal, 0=falha)
      imuFailed: S9[7] == 0,
      baroFailed: S9[6] == 0,
      magFailed: S9[5] == 0,
      gpsFailed: S9[4] == 0,
      rcPhotoTrigger: S4[3] == 1,
      rcVideoRecordingState: S4[2] == 1 ? true : null,
      events: events,
      telemetryProtocolName: 'HY 0x58',
      sourceTag: 'RxDrone HY 0x58:0x8B(14)',
    );
  }

  static ParsedDroneTelemetry _parseHy8bLen11(Uint8List data) {
    final S = L900ProtocolConfig.msbBits(data[4]);
    final S2 = L900ProtocolConfig.msbBits(data[5]);
    final S3 = L900ProtocolConfig.msbBits(data[6]);
    final S5 = L900ProtocolConfig.msbBits(data[8]);
    final S6 = L900ProtocolConfig.msbBits(data[9]);
    final S7 = L900ProtocolConfig.msbBits(data[10]);
    final S8 = L900ProtocolConfig.msbBits(data[11]);
    final S9 = L900ProtocolConfig.msbBits(data[12]);
    final S10 = L900ProtocolConfig.msbBits(data[13]);

    final roll = L900ProtocolConfig.u16be(S[7], data[3]) - 180.0;
    final pitch = L900ProtocolConfig.u16be(S2[6], L900ProtocolConfig.packMsbBits([S2[7], S[0], S[1], S[2], S[3], S[4], S[5], S[6]])) - 180.0;
    final yaw = L900ProtocolConfig.u16be(S3[5], L900ProtocolConfig.packMsbBits([S3[6], S3[7], S2[0], S2[1], S2[2], S2[3], S2[4], S2[5]])).toDouble();

    final batVal = L900ProtocolConfig.packMsbBits([0, S6[7], S5[0], S5[1], S5[2], S5[3], S5[4], S5[5]]);
    final lowBat = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S6[5], S6[6]]);
    final armedBits = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S6[0], S6[1]]);
    final flyMode = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, S7[4], S7[5], S7[6], S7[7]]);
    final sats = L900ProtocolConfig.packMsbBits([0, 0, 0, S9[6], S9[7], S8[0], S8[1], S8[2]]);
    final gpsFine = S9[5] == 1;
    final gpsQ = L900ProtocolConfig.packMsbBits([0, S10[6], S10[7], S9[0], S9[1], S9[2], S9[3], S9[4]]);
    final gpsMode = L900ProtocolConfig.packMsbBits([0, 0, 0, 0, 0, 0, S10[4], S10[5]]);

    final bool? gpsModeEnabled =
        gpsMode == 1 ? true : (gpsMode == 2 ? false : null);
    final modeLabel = switch (flyMode) {
      1 => 'RTH',
      2 => 'Follow',
      3 => 'Órbita',
      4 => 'Waypoint',
      _ => gpsMode == 2 ? 'Indoor' : (gpsMode == 1 ? 'GPS' : ''),
    };

    return ParsedDroneTelemetry(
      hasUpdate: true,
      rollDeg: roll,
      pitchDeg: pitch,
      yawDeg: ((yaw % 360.0) + 360.0) % 360.0,
      batteryPercent: (batVal > 0 && batVal <= 100) ? batVal.toDouble() : null,
      batteryVoltage: (batVal > 0 && batVal <= 100) ? _estimate2SVoltage(batVal.toDouble()) : null,
      lowVoltageLevel: lowBat,
      isMotorsArmed: armedBits != 0 || S8[5] == 1,
      isRthActive: flyMode == 1,
      isLanding: S8[4] == 1,
      flightModeLabel: modeLabel,
      satellites: sats,
      gpsLocationOk: gpsFine,
      gpsModeEnabled: gpsModeEnabled,
      gpsQuality: gpsQ,
      imuFailed: S3[4] == 0,
      baroFailed: S3[3] == 0,
      magFailed: S3[2] == 0,
      gpsFailed: S3[1] == 0,
      telemetryProtocolName: 'HY 0x58',
      sourceTag: 'RxDrone HY 0x58:0x8B(11)',
    );
  }

  /// Protocolo `protocol.f` (`0xFF 0xFE` RX — `ProtocolOfGpsWS`).
  static ParsedDroneTelemetry _parseWsPacket(Uint8List data) {
    if (data.length < 5 || data[0] != 0xFF || data[1] != 0xFE) {
      return const ParsedDroneTelemetry();
    }
    final cmd = data[3] & 0xFF;
    if (cmd == 0 && data.length > 34) {
      final batV = L900ProtocolConfig.u16be(data[4], data[5]) / 100.0;
      final rcBat = L900ProtocolConfig.u16be(data[6], data[7]);
      final lng = L900ProtocolConfig.i32le(data[11], data[10], data[9], data[8]) / 1e7;
      final lat = L900ProtocolConfig.i32le(data[15], data[14], data[13], data[12]) / 1e7;
      final sats = data[16] & 0xFF;
      final yaw = L900ProtocolConfig.u16be(data[17], data[18]).toDouble();
      final dist = L900ProtocolConfig.u16be(data[19], data[20]) / 10.0;
      final alt = L900ProtocolConfig.i16be(data[21], data[22]) / 10.0;
      final hSpd = L900ProtocolConfig.u16be(data[23], data[24]) / 10.0;
      final vSpd = L900ProtocolConfig.i16be(data[25], data[26]) / 10.0;
      final coordsValid = (lat.abs() > 0.0001 || lng.abs() > 0.0001) &&
          lat.abs() <= 90.0 &&
          lng.abs() <= 180.0;
      final volt = batV > 1.0 ? batV.clamp(3.0, 14.0) : null;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        batteryVoltage: volt,
        batteryPercent: volt != null ? _voltageToPercent(volt) : null,
        rcBatteryPercent: rcBat > 0 ? (rcBat <= 100 ? rcBat.toDouble() : 100.0) : null,
        latitude: coordsValid ? lat : null,
        longitude: coordsValid ? lng : null,
        satellites: sats,
        yawDeg: ((yaw % 360.0) + 360.0) % 360.0,
        distanceToHomeMeters: dist <= 5000.0 ? dist : null,
        altitudeMeters: (alt >= -50.0 && alt <= 800.0) ? alt : null,
        horizontalSpeedMs: hSpd <= 40.0 ? hSpd : null,
        verticalSpeedMs: vSpd.abs() <= 25.0 ? vSpd : null,
        telemetryProtocolName: 'WS 0xFFFE',
        sourceTag: 'RxDrone WS 0xFFFE:0',
      );
    }
    if (cmd == 1 && data.length > 4) {
      final code = data[4];
      return ParsedDroneTelemetry(
        hasUpdate: true,
        rcPhotoTrigger: code == 1,
        rcVideoRecordingState: code == 2 ? true : (code == 3 ? false : null),
        telemetryProtocolName: 'WS 0xFFFE',
        sourceTag: 'RxDrone WS 0xFFFE:1($code)',
      );
    }
    if (cmd == 2 && data.length > 8) {
      final S = L900ProtocolConfig.msbBits(data[4]);
      final S2 = L900ProtocolConfig.msbBits(data[5]);
      final armed = S[7] == 1;
      final gpsFine = S[5] == 1;
      final gpsMode = S2[3] == 1;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        isMotorsArmed: armed,
        gpsLocationOk: gpsFine,
        gpsModeEnabled: gpsMode,
        flightModeLabel: gpsMode ? 'GPS' : 'Indoor',
        telemetryProtocolName: 'WS 0xFFFE',
        sourceTag: 'RxDrone WS 0xFFFE:2',
      );
    }
    return ParsedDroneTelemetry(
      hasUpdate: true,
      telemetryProtocolName: 'WS 0xFFFE',
      sourceTag: 'RxDrone WS 0xFFFE:$cmd',
    );
  }

  /// Protocolo `protocol.b` (`0xA5` / `0xA5 0x5A` — `ProtocolOfGpsDa`).
  static ParsedDroneTelemetry _parseDaPacket(Uint8List data) {
    if (data.length < 6 || data[0] != 0xA5) return const ParsedDroneTelemetry();
    final len = data[1] & 0xFF;
    final bd = ByteData.sublistView(data);
    // Struct A (34B / 37B / 47B)
    if (data.length >= 36 && (len == 34 || len == 37 || len == 47 || data[1] == 0x5A)) {
      final off = data[1] == 0x5A ? 2 : 0;
      if (data.length < off + 34) {
        return const ParsedDroneTelemetry(
          hasUpdate: true,
          telemetryProtocolName: 'DA 0xA5',
          sourceTag: 'RxDrone DA 0xA5 short',
        );
      }
      final sats = data[off + 4] & 0x3F;
      final bat = data[off + 5];
      final roll = bd.getInt16(off + 12, Endian.little) / 100.0;
      final pitch = bd.getInt16(off + 14, Endian.little) / 100.0;
      final yaw = (bd.getUint16(off + 16, Endian.little) / 100.0) % 360.0;
      final alt = bd.getInt16(off + 18, Endian.little) / 10.0;
      final dist = bd.getUint16(off + 20, Endian.little) / 10.0;
      final lat = bd.getInt32(off + 24, Endian.little) / 1e7;
      final lng = bd.getInt32(off + 28, Endian.little) / 1e7;
      final coordsValid = (lat.abs() > 0.0001 || lng.abs() > 0.0001) &&
          lat.abs() <= 90.0 &&
          lng.abs() <= 180.0;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        satellites: sats,
        batteryPercent: (bat <= 100) ? bat.toDouble() : null,
        batteryVoltage: (bat <= 100) ? _estimate2SVoltage(bat.toDouble()) : null,
        rollDeg: roll.abs() <= 180 ? roll : null,
        pitchDeg: pitch.abs() <= 180 ? pitch : null,
        yawDeg: yaw,
        altitudeMeters: (alt >= -50.0 && alt <= 800.0) ? alt : null,
        distanceToHomeMeters: dist <= 5000.0 ? dist : null,
        latitude: coordsValid ? lat : null,
        longitude: coordsValid ? lng : null,
        telemetryProtocolName: 'DA 0xA5',
        sourceTag: 'RxDrone DA 0xA5 (${data.length}B)',
      );
    }
    return ParsedDroneTelemetry(
      hasUpdate: true,
      telemetryProtocolName: 'DA 0xA5',
      sourceTag: 'RxDrone DA 0xA5 (${data.length}B)',
    );
  }

  /// Frame `0xAA 0xAA 0xF2` (`protocol.i` giro/atitude/calibração).
  static ParsedDroneTelemetry _parseAaPacket(Uint8List data) {
    if (data.length < 16) return const ParsedDroneTelemetry();
    final roll = L900ProtocolConfig.i16be(data[5], data[4]) / 100.0;
    final pitch = L900ProtocolConfig.i16be(data[7], data[6]) / 100.0;
    final yaw = (L900ProtocolConfig.u16be(data[9], data[8]) / 100.0) % 360.0;
    return ParsedDroneTelemetry(
      hasUpdate: true,
      rollDeg: roll.abs() <= 180 ? roll : null,
      pitchDeg: pitch.abs() <= 180 ? pitch : null,
      yawDeg: yaw,
      telemetryProtocolName: 'RX 0xAA',
      sourceTag: 'RxDrone 0xAA 0xF2',
    );
  }

  /// Frames `0x66 ... 0x99` (`protocol.g`, `protocol.i`, S2X/Fullhan 7B/15B/20B/62B).
  static ParsedDroneTelemetry _parse66Packet(Uint8List data) {
    // 15B frame (`protocol.i` / `protocol.g`): [0x66, 0x0F, flags, batV*10, flags2, pitch(2), roll(2), yaw(2), alt(2), xor, 0x99]
    if (data.length >= 15 && (data[1] == 0x0F || data[1] == 153 || data[14] == 0x99)) {
      final S2 = L900ProtocolConfig.msbBits(data[2]);
      final volt = (data[3] & 0xFF) / 10.0;
      final S3 = L900ProtocolConfig.msbBits(data[4]);
      final pitch = L900ProtocolConfig.u16be(data[6], data[5]).toSigned(16) / 100.0;
      final roll = L900ProtocolConfig.u16be(data[8], data[7]).toSigned(16) / 100.0;
      final yaw = (L900ProtocolConfig.u16be(data[10], data[9]) / 100.0) % 360.0;
      final alt = L900ProtocolConfig.u16be(data[12], data[11]) / 100.0;
      return ParsedDroneTelemetry(
        hasUpdate: true,
        batteryVoltage: volt > 1.0 ? volt : null,
        batteryPercent: volt > 1.0 ? _voltageToPercent(volt) : null,
        isMotorsArmed: S2[3] == 1 || S2[2] == 1,
        headlessMode: S2[6] == 1,
        lowVoltageLevel: S3[4] == 1 ? 1 : 0,
        rcPhotoTrigger: S3[6] == 1,
        rcVideoRecordingState: S3[5] == 1 ? true : null,
        pitchDeg: pitch.abs() <= 180 ? pitch : null,
        rollDeg: roll.abs() <= 180 ? roll : null,
        yawDeg: yaw,
        altitudeMeters: (alt >= 0 && alt <= 800) ? alt : null,
        telemetryProtocolName: 'S2X 0x66',
        sourceTag: 'RxDrone 0x66 15B',
      );
    }
    // 7B frame: [0x66, 0x07, flags, batV*10, flags2, xor, 0x99]
    if (data.length >= 7 && data[1] == 0x07 && data[6] == 0x99) {
      final S5 = L900ProtocolConfig.msbBits(data[2]);
      final volt = (data[3] & 0xFF) / 10.0;
      final S6 = L900ProtocolConfig.msbBits(data[4]);
      return ParsedDroneTelemetry(
        hasUpdate: true,
        batteryVoltage: volt > 1.0 ? volt : null,
        batteryPercent: volt > 1.0 ? _voltageToPercent(volt) : null,
        isMotorsArmed: S5[3] == 1 || S5[2] == 1,
        headlessMode: S5[6] == 1,
        lowVoltageLevel: S6[4] == 1 ? 1 : 0,
        rcPhotoTrigger: S6[6] == 1,
        rcVideoRecordingState: S6[5] == 1 ? true : null,
        telemetryProtocolName: 'S2X 0x66',
        sourceTag: 'RxDrone 0x66 7B',
      );
    }
    // 62B frame: [0x66, 0x3E, batPct, ..., S4@5, ..., 0x99]
    if (data.length >= 8 && data[1] == 0x3E && data[7] == 0x99) {
      final bat = data[2] & 0xFF;
      final S4 = L900ProtocolConfig.msbBits(data[5]);
      return ParsedDroneTelemetry(
        hasUpdate: true,
        batteryPercent: bat <= 100 ? bat.toDouble() : null,
        batteryVoltage: bat <= 100 ? _estimate2SVoltage(bat.toDouble()) : null,
        rcPhotoTrigger: S4[7] == 1,
        rcVideoRecordingState: S4[6] == 1,
        telemetryProtocolName: 'S2X 0x66',
        sourceTag: 'RxDrone 0x66 62B',
      );
    }
    // Frame 8..24B XOR checksum (`0x66 0x81 ... 0x99` / S2X)
    if (data.length >= 8 && data.length <= 24 && data.last == 0x99) {
      int xorSum = 0;
      for (int i = 1; i < data.length - 2; i++) {
        xorSum = (xorSum ^ data[i]) & 0xFF;
      }
      if (xorSum == data[data.length - 2]) {
        double? batt;
        double? volt;
        if ((data[1] == 0x81 || data[1] == 0x02) && data[3] <= 100) {
          batt = data[3].toDouble();
          volt = _estimate2SVoltage(batt);
        }
        return ParsedDroneTelemetry(
          hasUpdate: true,
          batteryPercent: batt,
          batteryVoltage: volt,
          telemetryProtocolName: 'S2X 0x66',
          sourceTag: 'FH/S2X 0x66',
        );
      }
    }
    return const ParsedDroneTelemetry();
  }

  static ParsedDroneTelemetry parseCtpMessage(JieLiCtpMessage msg) {
    // Suporta `DRONE_DATA` / `FLIGHT_CONTROL` / `GPS_INFO` em hex (`DeviceClientCmd` JieLi CTP TCP:3333)
    final hexData = msg.params['data'] ?? msg.params['hex'];
    if (hexData is String && hexData.trim().length >= 8) {
      final bytes = L900ProtocolConfig.decodeHex(hexData);
      if (bytes.length >= 4) {
        final inner = parseUdp(bytes);
        if (inner.hasUpdate) {
          return ParsedDroneTelemetry(
            hasUpdate: true,
            altitudeMeters: inner.altitudeMeters,
            distanceToHomeMeters: inner.distanceToHomeMeters,
            horizontalSpeedMs: inner.horizontalSpeedMs,
            verticalSpeedMs: inner.verticalSpeedMs,
            latitude: inner.latitude,
            longitude: inner.longitude,
            rollDeg: inner.rollDeg,
            pitchDeg: inner.pitchDeg,
            yawDeg: inner.yawDeg,
            satellites: inner.satellites,
            batteryPercent: inner.batteryPercent,
            batteryVoltage: inner.batteryVoltage,
            lowVoltageLevel: inner.lowVoltageLevel,
            gpsModeEnabled: inner.gpsModeEnabled,
            gpsLocationOk: inner.gpsLocationOk,
            planeFlagBit0: inner.planeFlagBit0,
            planeFlagBit1: inner.planeFlagBit1,
            flightModeLabel: inner.flightModeLabel,
            isMotorsArmed: inner.isMotorsArmed,
            isRthActive: inner.isRthActive,
            isLanding: inner.isLanding,
            headlessMode: inner.headlessMode,
            rxIdBytes: inner.rxIdBytes,
            events: inner.events,
            rcPhotoTrigger: inner.rcPhotoTrigger,
            rcVideoRecordingState: inner.rcVideoRecordingState,
            rcBatteryPercent: inner.rcBatteryPercent,
            gpsQuality: inner.gpsQuality,
            imuFailed: inner.imuFailed,
            magFailed: inner.magFailed,
            baroFailed: inner.baroFailed,
            gpsFailed: inner.gpsFailed,
            magCalibrationNeeded: inner.magCalibrationNeeded,
            telemetryProtocolName: inner.telemetryProtocolName ?? 'CTP ${msg.topic}',
            sourceTag: 'CTP ${msg.topic} -> ${inner.sourceTag}',
          );
        }
      }
    }

    double? batt;
    double? volt;

    final level = msg.params['level'] ??
        msg.params['battery'] ??
        msg.params['bat'] ??
        msg.params['power'];
    if (level != null) {
      final parsed = double.tryParse(level.toString());
      if (parsed != null && parsed >= 0 && parsed <= 100) {
        batt = parsed;
        volt = _estimate2SVoltage(parsed);
      } else if (parsed != null && parsed > 100 && parsed <= 9000) {
        volt = parsed > 100 ? (parsed / 1000.0).clamp(6.4, 8.4) : null;
        if (volt != null) {
          batt = (((volt - 6.80) / 1.60) * 100.0).clamp(0.0, 100.0);
        }
      }
    }

    if (msg.topic == 'BAT_STATUS' && batt == null) {
      final val = msg.params['status'] ?? msg.params['val'];
      final parsed = val != null ? double.tryParse(val.toString()) : null;
      if (parsed != null && parsed >= 0 && parsed <= 4) {
        batt = (parsed * 25.0).clamp(5.0, 100.0);
        volt = _estimate2SVoltage(batt);
      }
    }

    if (batt != null) {
      return ParsedDroneTelemetry(
        hasUpdate: true,
        batteryPercent: batt,
        batteryVoltage: volt,
        telemetryProtocolName: 'JieLi CTP',
        sourceTag: 'JieLi CTP ${msg.topic}',
      );
    }
    return const ParsedDroneTelemetry();
  }

  static double _voltageToPercent(double voltage) {
    // Suporta células 1S (3.7V) e 2S (7.4V)
    if (voltage < 5.0) {
      return (((voltage - 3.40) / 0.80) * 100.0).clamp(0.0, 100.0);
    }
    return (((voltage - 6.80) / 1.60) * 100.0).clamp(0.0, 100.0);
  }

  static double _estimate2SVoltage(double battPercent) {
    return (6.80 + (battPercent.clamp(0.0, 100.0) / 100.0) * 1.60)
        .clamp(6.4, 8.4);
  }
}

enum VideoPayloadKind { jpeg, h264AnnexB, h265AnnexB }

class DecodedVideoUnit {
  final VideoPayloadKind kind;
  final Uint8List data;
  final String transportTag;

  const DecodedVideoUnit({
    required this.kind,
    required this.data,
    required this.transportTag,
  });
}

/// Montador unificado de fragmentos UDP `2224`/`2229` JieLi:
/// 1) `libjl_player.so` (`udp_recv_parse`, cabeçalho de 20 bytes `<BBHIIII`, múltiplas peças/datagrama, tipos 1=audio,2=JPEG,3=H264,5=misto,8=meta)
/// 2) `libav_stream.so` (`AVPlayer`, cabeçalhos de 17 bytes `[seq,total,off,ts,type]` e 13 bytes `[seq,total,off,type]`)
class JieLi2224FragmentReassembler {
  static const int _maxFrameBytes = 2 * 1024 * 1024;

  int? _activeFrameId;
  int _totalLen = 0;
  int _bytesReceived = 0;
  int _activeKind = 2;
  int _activeHdrSize = 20;
  Uint8List? _buffer;
  Uint8List? _filled;

  bool get hasBufferedData => _buffer != null && _bytesReceived > 0;

  void reset() {
    _activeFrameId = null;
    _totalLen = 0;
    _bytesReceived = 0;
    _activeKind = 2;
    _activeHdrSize = 20;
    _buffer = null;
    _filled = null;
  }

  List<DecodedVideoUnit> feedDatagram(
    Uint8List datagram, {
    String sourceTagPrefix = 'JieLi UDP:2224',
  }) {
    if (datagram.length < 4) return const [];

    // Se vier JPEG puro completo sem cabeçalho de fragmentação, também aceita
    if (datagram[0] == 0xFF && datagram[1] == 0xD8 && datagram.length >= 16) {
      final complete = extractCompleteJpeg(datagram);
      if (complete != null) {
        return [
          DecodedVideoUnit(
            kind: VideoPayloadKind.jpeg,
            data: complete,
            transportTag: '$sourceTagPrefix Raw JPEG',
          ),
        ];
      }
    }

    // Annex-B direto sem wrapper
    if (datagram.length >= 6 &&
        datagram[0] == 0x00 &&
        datagram[1] == 0x00 &&
        datagram[2] == 0x00 &&
        datagram[3] == 0x01) {
      return [
        DecodedVideoUnit(
          kind: VideoPayloadKind.h264AnnexB,
          data: datagram,
          transportTag: '$sourceTagPrefix Raw H.264',
        ),
      ];
    }

    // Pass 1: Cabeçalho padrão 20 bytes (`libjl_player.so` udp_recv_parse)
    if (datagram.length >= 20) {
      final out = _parse20BytePieces(datagram, sourceTagPrefix);
      if (out != null) return out;
    }

    // Pass 2: Fallback legado `libav_stream.so` 17 bytes (`head_type=1/2`) ou 13 bytes (`head_type=0/3+`)
    for (final hdrSize in const [17, 13]) {
      final legacy = _tryParseLegacyHeader(datagram, hdrSize, sourceTagPrefix);
      if (legacy != null) return legacy;
    }

    return const [];
  }

  List<DecodedVideoUnit>? _parse20BytePieces(
    Uint8List datagram,
    String sourceTagPrefix,
  ) {
    final out = <DecodedVideoUnit>[];
    int pos = 0;
    int validPieces = 0;

    while (pos + 20 <= datagram.length) {
      final kind = datagram[pos] & 0x7F;
      final pieceLen = datagram[pos + 2] | (datagram[pos + 3] << 8);
      final frameId = datagram[pos + 4] |
          (datagram[pos + 5] << 8) |
          (datagram[pos + 6] << 16) |
          (datagram[pos + 7] << 24);
      final totalLen = datagram[pos + 8] |
          (datagram[pos + 9] << 8) |
          (datagram[pos + 10] << 16) |
          (datagram[pos + 11] << 24);
      final offset = datagram[pos + 12] |
          (datagram[pos + 13] << 8) |
          (datagram[pos + 14] << 16) |
          (datagram[pos + 15] << 24);

      if (!_isSupportedJieliKind(kind) ||
          pieceLen <= 0 ||
          pos + 20 + pieceLen > datagram.length ||
          totalLen < 4 ||
          totalLen > _maxFrameBytes ||
          offset + pieceLen > totalLen) {
        break;
      }

      pos += 20;
      validPieces++;

      // Tipo 1 (PCM audio) ou 8 (metadata): pula sem interromper peças seguintes do datagrama!
      if (kind != 2 && kind != 3 && kind != 5) {
        pos += pieceLen;
        continue;
      }

      final slice = Uint8List.sublistView(datagram, pos, pos + pieceLen);
      pos += pieceLen;

      final assembled = _pushFragment(
        hdrSize: 20,
        kind: kind,
        frameId: frameId,
        totalLen: totalLen,
        offset: offset,
        slice: slice,
        sourceTagPrefix: sourceTagPrefix,
        tagLabel: '20B Fragments',
      );
      if (assembled != null) {
        out.add(assembled);
      }
    }

    return validPieces > 0 ? out : null;
  }

  List<DecodedVideoUnit>? _tryParseLegacyHeader(
    Uint8List datagram,
    int hdrSize,
    String sourceTagPrefix,
  ) {
    if (datagram.length <= hdrSize) return null;
    final frameId = datagram[0] |
        (datagram[1] << 8) |
        (datagram[2] << 16) |
        (datagram[3] << 24);
    final totalLen = datagram[4] |
        (datagram[5] << 8) |
        (datagram[6] << 16) |
        (datagram[7] << 24);
    final offset = datagram[8] |
        (datagram[9] << 8) |
        (datagram[10] << 16) |
        (datagram[11] << 24);
    final kind = datagram[hdrSize - 1] & 0x7F;
    final payloadLen = datagram.length - hdrSize;

    if ((kind != 2 && kind != 3 && kind != 4 && kind != 5) ||
        totalLen < 4 ||
        totalLen > _maxFrameBytes ||
        offset + payloadLen > totalLen) {
      return null;
    }

    final sameActive = _activeHdrSize == hdrSize &&
        _activeFrameId == frameId &&
        _totalLen == totalLen;
    final p0 = datagram[hdrSize];
    final p1 = payloadLen > 1 ? datagram[hdrSize + 1] : 0;
    final looksLikeStart = offset == 0 &&
        ((p0 == 0xFF && p1 == 0xD8) ||
            (payloadLen >= 4 &&
                p0 == 0x00 &&
                p1 == 0x00 &&
                (datagram[hdrSize + 2] == 0x01 ||
                    (datagram[hdrSize + 2] == 0x00 &&
                        datagram[hdrSize + 3] == 0x01))));

    if (!sameActive && !looksLikeStart) {
      return null;
    }

    final slice = Uint8List.sublistView(datagram, hdrSize);
    final unit = _pushFragment(
      hdrSize: hdrSize,
      kind: kind == 4 ? 3 : kind,
      frameId: frameId,
      totalLen: totalLen,
      offset: offset,
      slice: slice,
      sourceTagPrefix: sourceTagPrefix,
      tagLabel: '${hdrSize}B AVPlayer',
    );
    return unit == null ? const [] : [unit];
  }

  DecodedVideoUnit? _pushFragment({
    required int hdrSize,
    required int kind,
    required int frameId,
    required int totalLen,
    required int offset,
    required Uint8List slice,
    required String sourceTagPrefix,
    required String tagLabel,
  }) {
    if (_activeFrameId != frameId ||
        _totalLen != totalLen ||
        _activeKind != kind ||
        _activeHdrSize != hdrSize ||
        _buffer == null) {
      if (_activeFrameId != null &&
          _activeHdrSize == hdrSize &&
          _isOlderCounter(frameId, _activeFrameId!) &&
          _bytesReceived > 0) {
        return null;
      }
      _activeFrameId = frameId;
      _totalLen = totalLen;
      _activeKind = kind;
      _activeHdrSize = hdrSize;
      _bytesReceived = 0;
      _buffer = Uint8List(totalLen);
      _filled = Uint8List(totalLen);
    }

    final buf = _buffer!;
    final filled = _filled!;
    for (int i = 0; i < slice.length; i++) {
      final dstIdx = offset + i;
      if (filled[dstIdx] == 0) {
        filled[dstIdx] = 1;
        buf[dstIdx] = slice[i];
        _bytesReceived++;
      }
    }

    if (_bytesReceived < _totalLen) return null;

    final completeBytes = buf;
    final kindSnap = _activeKind;
    reset();
    return classifyJieliVideoFrame(
      kindSnap,
      completeBytes,
      transportTag: '$sourceTagPrefix ($tagLabel)',
    );
  }

  static bool _isSupportedJieliKind(int kind) =>
      kind == 1 || kind == 2 || kind == 3 || kind == 5 || kind == 8;

  static bool _isOlderCounter(int candidate, int current) {
    final diff = (current - candidate) & 0xFFFFFFFF;
    return diff > 0 && diff < 0x80000000;
  }
}

/// Classifica frame completo JieLi (tipo 2=JPEG, 3=H.264, 5=auto JPEG/H.264).
DecodedVideoUnit? classifyJieliVideoFrame(
  int kind,
  Uint8List bytes, {
  required String transportTag,
}) {
  if (bytes.length < 4) return null;
  if (kind == 2) {
    final jpeg = extractCompleteJpeg(bytes);
    if (jpeg == null) return null;
    return DecodedVideoUnit(
      kind: VideoPayloadKind.jpeg,
      data: jpeg,
      transportTag: transportTag,
    );
  }
  if (kind == 5 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    final jpeg = extractCompleteJpeg(bytes);
    if (jpeg != null) {
      return DecodedVideoUnit(
        kind: VideoPayloadKind.jpeg,
        data: jpeg,
        transportTag: transportTag,
      );
    }
  }
  if (kind == 3 || kind == 5) {
    return DecodedVideoUnit(
      kind: VideoPayloadKind.h264AnnexB,
      data: _ensureAnnexBStartCode(bytes),
      transportTag: '$transportTag H.264',
    );
  }
  return null;
}

Uint8List _ensureAnnexBStartCode(Uint8List bytes) {
  if (bytes.length >= 4 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x00 &&
      (bytes[2] == 0x01 || (bytes[2] == 0x00 && bytes[3] == 0x01))) {
    return bytes;
  }
  // Se vier 1 NALU cru sem start code (0x67/0x68/0x65/0x61/0x41...), envolve com 00 00 00 01
  final out = Uint8List(4 + bytes.length);
  out[3] = 0x01;
  out.setRange(4, out.length, bytes);
  return out;
}

/// Parser incremental TCP do `libjl_player.so` (`tcp_client_create` / `tcp_receiver_runnable`
/// nas portas 2224, 2225 e 2229): cada pacote traz 20 bytes de cabeçalho seguidos diretamente
/// pelos `frameSize` bytes completos do quadro (sem sub-fragmentos UDP).
class JieLiTcpVideoParser {
  static const int _maxFrameBytes = 2 * 1024 * 1024;
  final List<int> _buffer = [];
  final String transportTag;

  JieLiTcpVideoParser({this.transportTag = 'JieLi TCP:2229'});

  void clear() => _buffer.clear();

  List<DecodedVideoUnit> feed(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    if (_buffer.length + chunk.length > _maxFrameBytes * 2) {
      _buffer.clear();
    }
    _buffer.addAll(chunk);

    final out = <DecodedVideoUnit>[];
    int pos = 0;

    while (pos + 20 <= _buffer.length) {
      final kind = _buffer[pos] & 0x7F;
      final frameSize = _buffer[pos + 8] |
          (_buffer[pos + 9] << 8) |
          (_buffer[pos + 10] << 16) |
          (_buffer[pos + 11] << 24);

      if ((kind != 1 && kind != 2 && kind != 3 && kind != 5 && kind != 8) ||
          frameSize <= 0 ||
          frameSize > _maxFrameBytes) {
        // Fallback se um firmware enviar JPEG bruto direto em TCP sem wrapper de 20B
        if (_buffer[pos] == 0xFF && _buffer[pos + 1] == 0xD8) {
          final slice = Uint8List.fromList(_buffer.sublist(pos));
          final jpeg = extractCompleteJpeg(slice);
          if (jpeg != null) {
            out.add(DecodedVideoUnit(
              kind: VideoPayloadKind.jpeg,
              data: jpeg,
              transportTag: '$transportTag Raw JPEG',
            ));
            final endIdx = _findJpegEnd(_buffer, pos);
            pos = endIdx >= 0 ? endIdx : _buffer.length;
            continue;
          }
          break;
        }
        pos++;
        continue;
      }

      if (pos + 20 + frameSize > _buffer.length) {
        break;
      }

      if (kind == 2 || kind == 3 || kind == 5) {
        final payload = Uint8List.fromList(
          _buffer.sublist(pos + 20, pos + 20 + frameSize),
        );
        final unit = classifyJieliVideoFrame(
          kind,
          payload,
          transportTag: transportTag,
        );
        if (unit != null) {
          out.add(unit);
        }
      }
      pos += 20 + frameSize;
    }

    if (pos > 0) {
      _buffer.removeRange(0, pos);
    }
    return out;
  }

  static int _findJpegEnd(List<int> buf, int start) {
    for (int i = start + 2; i < buf.length - 1; i++) {
      if (buf[i] == 0xFF && buf[i + 1] == 0xD9) {
        return i + 2;
      }
    }
    return -1;
  }
}

/// Extrai JPEG válido `0xFF 0xD8 ... 0xFF 0xD9` dentro de um buffer.
Uint8List? extractCompleteJpeg(Uint8List data) {
  if (data.length < 4) return null;
  int start = -1;
  for (int i = 0; i < data.length - 1; i++) {
    if (data[i] == 0xFF && data[i + 1] == 0xD8) {
      start = i;
      break;
    }
  }
  if (start < 0) return null;
  for (int i = data.length - 2; i >= start + 2; i--) {
    if (data[i] == 0xFF && data[i + 1] == 0xD9) {
      return Uint8List.sublistView(data, start, i + 2);
    }
  }
  return null;
}

/// Montador de pacotes RTP (RFC 2435 RTP/JPEG PT=26 e RFC 6184 RTP/H.264 PT=96)
/// além de fallback para datagramas JPEG brutos e Annex-B direto.
class RtpVideoReassembler {
  static const int _maxFrameBytes = 2 * 1024 * 1024;

  final BytesBuilder _jpegScan = BytesBuilder(copy: false);
  final BytesBuilder _h264Staging = BytesBuilder(copy: false);
  final BytesBuilder _fuBuffer = BytesBuilder(copy: false);
  final BytesBuilder _csdAnnexB = BytesBuilder(copy: false);
  final BytesBuilder _rawJpegStream = BytesBuilder(copy: false);

  int? _rtpJpegTs;
  int _rtpJpegWidth = 0;
  int _rtpJpegHeight = 0;
  int _rtpJpegType = 1;
  int _rtpJpegQ = 75;
  List<int> _customQTables = const [];
  bool _fuActive = false;
  bool _inRawJpeg = false;
  int _rawLastByte = -1;

  void reset() {
    _jpegScan.clear();
    _h264Staging.clear();
    _fuBuffer.clear();
    _csdAnnexB.clear();
    _rawJpegStream.clear();
    _rtpJpegTs = null;
    _customQTables = const [];
    _fuActive = false;
    _inRawJpeg = false;
    _rawLastByte = -1;
  }

  void pushCsdNal(Uint8List nal, {bool isHevc = false}) {
    if (nal.isEmpty || nal.length > 4096) return;
    if (!isHevc) {
      final type = nal[0] & 0x1F;
      if (type != 7 && type != 8) return;
    } else {
      final type = (nal[0] >> 1) & 0x3F;
      if (type != 32 && type != 33 && type != 34) return;
    }
    if (_csdAnnexB.length + nal.length + 4 > 4096) {
      _csdAnnexB.clear();
    }
    _csdAnnexB.add(const [0x00, 0x00, 0x00, 0x01]);
    _csdAnnexB.add(nal);
  }

  List<DecodedVideoUnit> feedPacket(
    Uint8List data, {
    String sourceTag = 'UDP:6666',
    bool isHevc = false,
    int? expectedPayloadType,
  }) {
    if (data.length < 4) return const [];

    // 1. Verifica pacote RTP versão 2 (`(b0 >> 6) == 2`), ignorando RTCP (PT 72..79)
    if (data.length >= 12 && (data[0] >> 6) == 2) {
      final hasPad = (data[0] & 0x20) != 0;
      final hasExt = (data[0] & 0x10) != 0;
      final csrcCount = data[0] & 0x0F;
      final marker = (data[1] & 0x80) != 0;
      final pt = data[1] & 0x7F;
      if (pt >= 72 && pt <= 79) return const [];
      final ts = (data[4] << 24) | (data[5] << 16) | (data[6] << 8) | data[7];

      int off = 12 + csrcCount * 4;
      if (hasExt) {
        if (off + 4 > data.length) return const [];
        final extWords = (data[off + 2] << 8) | data[off + 3];
        off += 4 + extWords * 4;
      }
      int endLen = data.length;
      if (hasPad && endLen > off) {
        final pad = data[endLen - 1];
        if (pad > 0 && pad <= endLen - off) endLen -= pad;
      }
      if (off >= endLen) return const [];

      final payload = Uint8List.sublistView(data, off, endLen);
      if (pt == 26) {
        return _handleRtpJpeg(ts, payload, marker, sourceTag);
      } else if ((expectedPayloadType != null && pt == expectedPayloadType) ||
          (pt >= 96 && pt <= 127)) {
        final embedded = extractCompleteJpeg(payload);
        if (embedded != null) {
          return [
            DecodedVideoUnit(
              kind: VideoPayloadKind.jpeg,
              data: embedded,
              transportTag: '$sourceTag RTP-RawJPEG',
            ),
          ];
        }
        return isHevc
            ? _handleRtpH265(payload, marker, sourceTag)
            : _handleRtpH264(payload, marker, sourceTag);
      }
      // Payload desconhecido: verifica se contém JPEG completo dentro
      final embedded = extractCompleteJpeg(payload);
      if (embedded != null) {
        return [
          DecodedVideoUnit(
            kind: VideoPayloadKind.jpeg,
            data: embedded,
            transportTag: '$sourceTag RTP-RawJPEG',
          ),
        ];
      }
      return const [];
    }

    // 2. Annex-B H.264/H.265 bruto sem RTP (`00 00 00 01`)
    if (data.length >= 5 &&
        data[0] == 0x00 &&
        data[1] == 0x00 &&
        data[2] == 0x00 &&
        data[3] == 0x01) {
      return [
        DecodedVideoUnit(
          kind: isHevc ? VideoPayloadKind.h265AnnexB : VideoPayloadKind.h264AnnexB,
          data: data,
          transportTag: '$sourceTag Raw ${isHevc ? "H.265" : "H.264"}',
        ),
      ];
    }

    // 3. JPEG puro (único datagrama ou stream contínuo FF D8 .. FF D9)
    final whole = extractCompleteJpeg(data);
    if (whole != null) {
      _rawJpegStream.clear();
      _inRawJpeg = false;
      _rawLastByte = -1;
      return [
        DecodedVideoUnit(
          kind: VideoPayloadKind.jpeg,
          data: whole,
          transportTag: '$sourceTag Raw JPEG',
        ),
      ];
    }

    // Stream fragmentado sem cabeçalho (O(N), sem realocações toBytes por byte)
    final out = <DecodedVideoUnit>[];
    for (int i = 0; i < data.length; i++) {
      final b = data[i];
      if (!_inRawJpeg) {
        if (_rawLastByte == 0xFF && b == 0xD8) {
          _rawJpegStream.clear();
          _rawJpegStream.addByte(0xFF);
          _rawJpegStream.addByte(0xD8);
          _inRawJpeg = true;
        }
      } else {
        if (_rawJpegStream.length >= _maxFrameBytes) {
          _rawJpegStream.clear();
          _inRawJpeg = false;
        } else {
          _rawJpegStream.addByte(b);
          if (_rawLastByte == 0xFF && b == 0xD9 && _rawJpegStream.length >= 4) {
            final complete = _rawJpegStream.takeBytes();
            _inRawJpeg = false;
            out.add(DecodedVideoUnit(
              kind: VideoPayloadKind.jpeg,
              data: complete,
              transportTag: '$sourceTag Stream JPEG',
            ));
          }
        }
      }
      _rawLastByte = b;
    }
    return out;
  }

  List<DecodedVideoUnit> _handleRtpJpeg(
    int timestamp,
    Uint8List payload,
    bool marker,
    String sourceTag,
  ) {
    if (payload.length < 8) return const [];
    final fragOffset = (payload[1] << 16) | (payload[2] << 8) | payload[3];
    final type = payload[4];
    final q = payload[5];
    final width = payload[6] * 8;
    final height = payload[7] * 8;
    int off = 8;

    // Cabeçalho opcional Restart Marker (4 bytes) quando type >= 64
    if (type >= 64 && type <= 127) {
      if (off + 4 > payload.length) return const [];
      off += 4;
    }

    if (fragOffset == 0 || _rtpJpegTs != timestamp) {
      _jpegScan.clear();
      _customQTables = const [];
      _rtpJpegTs = timestamp;
      _rtpJpegWidth = width > 0 ? width : 640;
      _rtpJpegHeight = height > 0 ? height : 480;
      _rtpJpegType = type & 0x3F;
      _rtpJpegQ = q;

      if (q >= 128 && off + 4 <= payload.length) {
        final qtLen = (payload[off + 2] << 8) | payload[off + 3];
        off += 4;
        if (qtLen > 0 && off + qtLen <= payload.length) {
          _customQTables = payload.sublist(off, off + qtLen);
          off += qtLen;
        }
      }
    }

    if (off < payload.length) {
      if (_jpegScan.length + (payload.length - off) > _maxFrameBytes) {
        _jpegScan.clear();
        return const [];
      }
      _jpegScan.add(Uint8List.sublistView(payload, off));
    }

    if (!marker || _jpegScan.isEmpty) return const [];

    final scanBytes = _jpegScan.takeBytes();
    _rtpJpegTs = null;

    if (scanBytes.length >= 2 && scanBytes[0] == 0xFF && scanBytes[1] == 0xD8) {
      final complete = extractCompleteJpeg(scanBytes) ??
          Uint8List.fromList([...scanBytes, 0xFF, 0xD9]);
      return [
        DecodedVideoUnit(
          kind: VideoPayloadKind.jpeg,
          data: complete,
          transportTag: '$sourceTag RTP/JPEG',
        ),
      ];
    }

    final header = buildStandardJpegHeader(
      width: _rtpJpegWidth,
      height: _rtpJpegHeight,
      quality: _rtpJpegQ >= 128 ? 75 : math.max(10, _rtpJpegQ),
      rtpType: _rtpJpegType,
      customQuantTables: _customQTables,
    );

    final out = BytesBuilder(copy: false)
      ..add(header)
      ..add(scanBytes);
    if (scanBytes.length < 2 ||
        scanBytes[scanBytes.length - 2] != 0xFF ||
        scanBytes[scanBytes.length - 1] != 0xD9) {
      out.add(const [0xFF, 0xD9]);
    }

    return [
      DecodedVideoUnit(
        kind: VideoPayloadKind.jpeg,
        data: out.takeBytes(),
        transportTag: '$sourceTag RTP/JPEG RFC2435',
      ),
    ];
  }

  List<DecodedVideoUnit> _handleRtpH264(
    Uint8List payload,
    bool marker,
    String sourceTag,
  ) {
    if (payload.isEmpty) return const [];
    final nalHdr = payload[0];
    final nalType = nalHdr & 0x1F;

    if (nalType >= 1 && nalType <= 23) {
      pushCsdNal(payload);
      _h264Staging.add(const [0x00, 0x00, 0x00, 0x01]);
      _h264Staging.add(payload);
      if (marker) return _commitH264Unit(nalType == 5, sourceTag);
    } else if (nalType == 24) {
      int off = 1;
      bool anyIdr = false;
      while (off + 2 <= payload.length) {
        final nsize = (payload[off] << 8) | payload[off + 1];
        off += 2;
        if (nsize == 0 || off + nsize > payload.length) break;
        final unit = Uint8List.sublistView(payload, off, off + nsize);
        pushCsdNal(unit);
        if ((unit[0] & 0x1F) == 5) anyIdr = true;
        _h264Staging.add(const [0x00, 0x00, 0x00, 0x01]);
        _h264Staging.add(unit);
        off += nsize;
      }
      if (marker) return _commitH264Unit(anyIdr, sourceTag);
    } else if (nalType == 28 && payload.length >= 2) {
      final fuInd = payload[0];
      final fuHdr = payload[1];
      final start = (fuHdr & 0x80) != 0;
      final end = (fuHdr & 0x40) != 0;
      final reconstructed = (fuInd & 0xE0) | (fuHdr & 0x1F);

      if (start) {
        _fuBuffer.clear();
        _fuBuffer.addByte(reconstructed);
        _fuActive = true;
      }
      if (_fuActive && payload.length > 2) {
        if (_fuBuffer.length + payload.length - 2 > _maxFrameBytes) {
          _fuBuffer.clear();
          _fuActive = false;
          return const [];
        }
        _fuBuffer.add(Uint8List.sublistView(payload, 2));
      }
      if (end && _fuActive) {
        final nal = _fuBuffer.takeBytes();
        _fuActive = false;
        pushCsdNal(nal);
        _h264Staging.add(const [0x00, 0x00, 0x00, 0x01]);
        _h264Staging.add(nal);
        if (marker) {
          return _commitH264Unit((reconstructed & 0x1F) == 5, sourceTag);
        }
      }
    }
    return const [];
  }

  List<DecodedVideoUnit> _commitH264Unit(bool isKey, String sourceTag) {
    if (_h264Staging.isEmpty) return const [];
    final body = _h264Staging.takeBytes();
    if (isKey && _csdAnnexB.isNotEmpty) {
      final csd = _csdAnnexB.toBytes();
      final combined = Uint8List(csd.length + body.length)
        ..setRange(0, csd.length, csd)
        ..setRange(csd.length, csd.length + body.length, body);
      return [
        DecodedVideoUnit(
          kind: VideoPayloadKind.h264AnnexB,
          data: combined,
          transportTag: '$sourceTag RTP/H.264',
        ),
      ];
    }
    return [
      DecodedVideoUnit(
        kind: VideoPayloadKind.h264AnnexB,
        data: body,
        transportTag: '$sourceTag RTP/H.264',
      ),
    ];
  }

  List<DecodedVideoUnit> _handleRtpH265(
    Uint8List payload,
    bool marker,
    String sourceTag,
  ) {
    if (payload.length < 2) return const [];
    final nalType = (payload[0] >> 1) & 0x3F;

    if (nalType < 48) {
      pushCsdNal(payload, isHevc: true);
      _h264Staging.add(const [0x00, 0x00, 0x00, 0x01]);
      _h264Staging.add(payload);
      if (marker) return _commitH265Unit(nalType >= 16 && nalType <= 21, sourceTag);
    } else if (nalType == 48) {
      int off = 2;
      bool anyIdr = false;
      while (off + 2 <= payload.length) {
        final nsize = (payload[off] << 8) | payload[off + 1];
        off += 2;
        if (nsize == 0 || off + nsize > payload.length) break;
        final unit = Uint8List.sublistView(payload, off, off + nsize);
        final uType = (unit[0] >> 1) & 0x3F;
        pushCsdNal(unit, isHevc: true);
        if (uType >= 16 && uType <= 21) anyIdr = true;
        _h264Staging.add(const [0x00, 0x00, 0x00, 0x01]);
        _h264Staging.add(unit);
        off += nsize;
      }
      if (marker) return _commitH265Unit(anyIdr, sourceTag);
    } else if (nalType == 49 && payload.length >= 3) {
      final fuHdr = payload[2];
      final start = (fuHdr & 0x80) != 0;
      final end = (fuHdr & 0x40) != 0;
      final fuType = fuHdr & 0x3F;
      final h0 = (payload[0] & 0x81) | ((fuType << 1) & 0x7E);
      final h1 = payload[1];

      if (start) {
        _fuBuffer.clear();
        _fuBuffer.addByte(h0);
        _fuBuffer.addByte(h1);
        _fuActive = true;
      }
      if (_fuActive && payload.length > 3) {
        if (_fuBuffer.length + payload.length - 3 > _maxFrameBytes) {
          _fuBuffer.clear();
          _fuActive = false;
          return const [];
        }
        _fuBuffer.add(Uint8List.sublistView(payload, 3));
      }
      if (end && _fuActive) {
        final nal = _fuBuffer.takeBytes();
        _fuActive = false;
        pushCsdNal(nal, isHevc: true);
        _h264Staging.add(const [0x00, 0x00, 0x00, 0x01]);
        _h264Staging.add(nal);
        if (marker) {
          return _commitH265Unit(fuType >= 16 && fuType <= 21, sourceTag);
        }
      }
    }
    return const [];
  }

  List<DecodedVideoUnit> _commitH265Unit(bool isKey, String sourceTag) {
    if (_h264Staging.isEmpty) return const [];
    final body = _h264Staging.takeBytes();
    if (isKey && _csdAnnexB.isNotEmpty) {
      final csd = _csdAnnexB.toBytes();
      final combined = Uint8List(csd.length + body.length)
        ..setRange(0, csd.length, csd)
        ..setRange(csd.length, csd.length + body.length, body);
      return [
        DecodedVideoUnit(
          kind: VideoPayloadKind.h265AnnexB,
          data: combined,
          transportTag: '$sourceTag RTP/H.265',
        ),
      ];
    }
    return [
      DecodedVideoUnit(
        kind: VideoPayloadKind.h265AnnexB,
        data: body,
        transportTag: '$sourceTag RTP/H.265',
      ),
    ];
  }
}

/// Resultado de um pacote BL60x (`0x93` 56 bytes na porta 8800/8801 FLOW-UFO).
class Bl60xPacketResult {
  final bool recognized;
  final int frameId;
  final int fragMask;
  final int camStatus0;
  final int camStatus1;
  final Uint8List? completedJpeg;

  const Bl60xPacketResult({
    this.recognized = false,
    this.frameId = 0,
    this.fragMask = 0,
    this.camStatus0 = 0,
    this.camStatus1 = 0,
    this.completedJpeg,
  });
}

class _Bl60xSlot {
  bool active = false;
  int frameId = 0;
  int totalFrags = 0;
  int quality = 50;
  int width = 640;
  int height = 360;
  int expectedBodyLen = 0;
  int receivedMask = 0;
  final List<Uint8List?> frags = List<Uint8List?>.filled(32, null);

  void reset() {
    active = false;
    frameId = 0;
    totalFrags = 0;
    receivedMask = 0;
    for (int i = 0; i < frags.length; i++) {
      frags[i] = null;
    }
  }
}

/// Montador de fragmentos JPEG BL60x (`0x93` 56B) para drones FLOW-UFO / WiFi_UAV.
class Bl60xFlowVideoReassembler {
  final List<_Bl60xSlot> _slots = List.generate(4, (_) => _Bl60xSlot());
  int _nextSlot = 0;

  void reset() {
    for (final s in _slots) {
      s.reset();
    }
  }

  Bl60xPacketResult feedPacket(Uint8List data) {
    if (data.length < 12 || data[0] != 0x93) return const Bl60xPacketResult();
    final msgType = data[1];
    final pktLen = data[2] | (data[3] << 8);
    if (pktLen > data.length) return const Bl60xPacketResult();
    if (msgType != 0x01 || data.length <= 56) {
      return const Bl60xPacketResult(recognized: true);
    }

    final frameId = data[4] | (data[5] << 8) | (data[6] << 16) | (data[7] << 24);
    final bodyLen = data[8] | (data[9] << 8) | (data[10] << 16) | (data[11] << 24);
    final fragIdx = data[12];
    final totalFragsRaw = data[13];
    final quality = data[14] > 0 ? data[14] : 50;
    final candW = data[16] | (data[17] << 8);
    final candH = data[18] | (data[19] << 8);
    final w = (candW >= 160 && candW <= 4096) ? candW : 640;
    final h = (candH >= 120 && candH <= 2160) ? candH : 360;
    final cam0 = data[0x34];
    final cam1 = data[0x35];

    final totalFrags = totalFragsRaw > 0
        ? totalFragsRaw
        : math.max(1, ((bodyLen + 1023) ~/ 1024));
    if (fragIdx >= 32 || totalFrags > 32 || fragIdx >= totalFrags) {
      return Bl60xPacketResult(
        recognized: true,
        frameId: frameId,
        camStatus0: cam0,
        camStatus1: cam1,
      );
    }

    _Bl60xSlot? target;
    for (final s in _slots) {
      if (s.active && s.frameId == frameId) {
        target = s;
        break;
      }
    }
    if (target == null) {
      target = _slots[_nextSlot];
      _nextSlot = (_nextSlot + 1) % _slots.length;
      target.reset();
      target.active = true;
      target.frameId = frameId;
      target.totalFrags = totalFrags;
      target.quality = quality;
      target.width = w;
      target.height = h;
      target.expectedBodyLen = bodyLen;
    }

    final avail = data.length - 56;
    final copyLen = (fragIdx + 1 == totalFrags && bodyLen > 0 && (bodyLen & 0x3FF) > 0)
        ? math.min(avail, bodyLen & 0x3FF)
        : math.min(avail, 1024);
    target.frags[fragIdx] = Uint8List.sublistView(data, 56, 56 + copyLen);
    target.receivedMask |= (1 << fragIdx);

    final maskSnap = target.receivedMask;
    final fullMask = totalFrags == 32 ? 0xFFFFFFFF : ((1 << totalFrags) - 1);
    Uint8List? completed;

    if ((target.receivedMask & fullMask) == fullMask) {
      final bb = BytesBuilder(copy: false);
      final first = target.frags[0];
      final alreadyFramed =
          first != null && first.length >= 2 && first[0] == 0xFF && first[1] == 0xD8;
      if (!alreadyFramed) {
        bb.add(buildStandardJpegHeader(
          width: target.width,
          height: target.height,
          quality: target.quality,
          rtpType: 1,
        ));
      }
      for (int i = 0; i < target.totalFrags; i++) {
        final f = target.frags[i];
        if (f != null) bb.add(f);
      }
      final bytes = bb.toBytes();
      if (bytes.length < 2 ||
          bytes[bytes.length - 2] != 0xFF ||
          bytes[bytes.length - 1] != 0xD9) {
        bb.add(const [0xFF, 0xD9]);
        completed = bb.takeBytes();
      } else {
        completed = bytes;
      }
      target.reset();
    }

    return Bl60xPacketResult(
      recognized: true,
      frameId: frameId,
      fragMask: maskSnap,
      camStatus0: cam0,
      camStatus1: cam1,
      completedJpeg: completed,
    );
  }
}

/// Parser incremental de mensagens TCP `lewei_cmd\0` (porta 7060).
class LeweiTcpParser {
  final List<int> _buffer = [];
  static const int _maxFrameBytes = 4 * 1024 * 1024;

  void clear() => _buffer.clear();

  List<DecodedVideoUnit> feed(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    if (_buffer.length + chunk.length > _maxFrameBytes * 2) {
      _buffer.clear();
    }
    _buffer.addAll(chunk);

    final out = <DecodedVideoUnit>[];
    int offset = 0;
    const prefix = [0x6C, 0x65, 0x77, 0x65, 0x69, 0x5F, 0x63, 0x6D, 0x64, 0x00];

    while (offset + 46 <= _buffer.length) {
      bool match = true;
      for (int i = 0; i < prefix.length; i++) {
        if (_buffer[offset + i] != prefix[i]) {
          match = false;
          break;
        }
      }
      if (!match) {
        offset++;
        continue;
      }

      final cmd = _readU32Le(_buffer, offset + 10);
      final bodyLen = _readU32Le(_buffer, offset + 22);
      final streamType = _readU32Le(_buffer, offset + 26);

      if (bodyLen > _maxFrameBytes) {
        offset += 10;
        continue;
      }
      if (offset + 46 + bodyLen > _buffer.length) {
        break;
      }

      if (cmd == 257 && bodyLen > 32) {
        final bodyOff = offset + 46;
        final frameLen = _readU32Le(_buffer, bodyOff + 4);
        final frameTs = _readU32Le(_buffer, bodyOff + 8);
        if (frameLen > 0 && 32 + frameLen <= bodyLen && streamType != 129) {
          final h264 = Uint8List.fromList(
            _buffer.sublist(bodyOff + 32, bodyOff + 32 + frameLen),
          );
          if (streamType == 1 && h264.isNotEmpty) {
            final idx = (frameLen ^ frameTs) % h264.length;
            if (idx >= 5) {
              h264[idx] ^= 0xFF;
            }
          }
          out.add(DecodedVideoUnit(
            kind: VideoPayloadKind.h264AnnexB,
            data: h264,
            transportTag: 'Lewei TCP:7060 H.264',
          ));
        }
      }

      offset += 46 + bodyLen;
    }

    if (offset > 0) {
      _buffer.removeRange(0, offset);
    }
    return out;
  }

  static int _readU32Le(List<int> b, int o) =>
      (b[o] & 0xFF) |
      ((b[o + 1] & 0xFF) << 8) |
      ((b[o + 2] & 0xFF) << 16) |
      ((b[o + 3] & 0xFF) << 24);
}

// Tabelas padrão ISO/IEC 10918-1 Annex K para construir cabeçalho JPEG completo (com DHT!)
const List<int> _kZigZag = [
  0, 1, 8, 16, 9, 2, 3, 10,
  17, 24, 32, 25, 18, 11, 4, 5,
  12, 19, 26, 33, 40, 48, 41, 34,
  27, 20, 13, 6, 7, 14, 21, 28,
  35, 42, 49, 56, 57, 50, 43, 36,
  29, 22, 15, 23, 30, 37, 44, 51,
  58, 59, 52, 45, 38, 31, 39, 46,
  53, 60, 61, 54, 47, 55, 62, 63,
];

const List<int> _kStdLumaQ = [
  16, 11, 10, 16, 24, 40, 51, 61,
  12, 12, 14, 19, 26, 58, 60, 55,
  14, 13, 16, 24, 40, 57, 69, 56,
  14, 17, 22, 29, 51, 87, 80, 62,
  18, 22, 37, 56, 68, 109, 103, 77,
  24, 35, 55, 64, 81, 104, 113, 92,
  49, 64, 78, 87, 103, 121, 120, 101,
  72, 92, 95, 98, 112, 100, 103, 99,
];

const List<int> _kStdChromaQ = [
  17, 18, 24, 47, 99, 99, 99, 99,
  18, 21, 26, 66, 99, 99, 99, 99,
  24, 26, 56, 99, 99, 99, 99, 99,
  47, 66, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99,
];

const List<int> _kLumDcBits = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
const List<int> _kLumDcVals = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const List<int> _kLumAcBits = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d];
const List<int> _kLumAcVals = [
  0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
  0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
  0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
  0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
  0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
  0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
  0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
  0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
  0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
  0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
  0xf9, 0xfa,
];

const List<int> _kChmDcBits = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0];
const List<int> _kChmDcVals = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const List<int> _kChmAcBits = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77];
const List<int> _kChmAcVals = [
  0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
  0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
  0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
  0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
  0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
  0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
  0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
  0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
  0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
  0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
  0xf9, 0xfa,
];

/// Gera cabeçalho JPEG Baseline DCT completo (SOI + APP0 + DQT + SOF0 + DHT + SOS)
/// para frames RTP/JPEG (RFC 2435) ou BL60x scan-only.
Uint8List buildStandardJpegHeader({
  required int width,
  required int height,
  int quality = 75,
  int rtpType = 1,
  List<int> customQuantTables = const [],
}) {
  final dst = BytesBuilder(copy: false);
  // SOI + APP0
  dst.add(const [
    0xFF, 0xD8,
    0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00,
    0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  ]);

  if (customQuantTables.length >= 128) {
    dst.add(const [0xFF, 0xDB, 0x00, 67, 0x00]);
    dst.add(customQuantTables.sublist(0, 64));
    dst.add(const [0xFF, 0xDB, 0x00, 67, 0x01]);
    dst.add(customQuantTables.sublist(64, 128));
  } else {
    _appendScaledDqt(dst, _kStdLumaQ, quality, 0);
    _appendScaledDqt(dst, _kStdChromaQ, quality, 1);
  }

  final ySamp = (rtpType & 0x01) == 0 ? 0x21 : 0x22;
  dst.add([
    0xFF, 0xC0, 0x00, 0x11, 0x08,
    (height >> 8) & 0xFF, height & 0xFF,
    (width >> 8) & 0xFF, width & 0xFF,
    0x03,
    0x01, ySamp, 0x00,
    0x02, 0x11, 0x01,
    0x03, 0x11, 0x01,
  ]);

  _appendDht(dst, 0x00, _kLumDcBits, _kLumDcVals);
  _appendDht(dst, 0x10, _kLumAcBits, _kLumAcVals);
  _appendDht(dst, 0x01, _kChmDcBits, _kChmDcVals);
  _appendDht(dst, 0x11, _kChmAcBits, _kChmAcVals);

  dst.add(const [
    0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11,
    0x00, 0x3F, 0x00,
  ]);
  return dst.takeBytes();
}

void _appendScaledDqt(BytesBuilder dst, List<int> baseQ, int quality, int id) {
  final q = quality.clamp(1, 99);
  final scale = q < 50 ? (5000 ~/ q) : (200 - q * 2);
  dst.add([0xFF, 0xDB, 0x00, 67, id]);
  for (int i = 0; i < 64; i++) {
    final val = ((baseQ[_kZigZag[i]] * scale) + 50) ~/ 100;
    dst.addByte(val.clamp(1, 255));
  }
}

void _appendDht(BytesBuilder dst, int tcTh, List<int> bits, List<int> vals) {
  final segLen = 2 + 1 + 16 + vals.length;
  dst.add([
    0xFF, 0xC4,
    (segLen >> 8) & 0xFF, segLen & 0xFF,
    tcTh,
    ...bits,
    ...vals,
  ]);
}

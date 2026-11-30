enum L900ProtocolProfile {
  rxDroneFhGps, // Protocolo EXATO extraído do RxDrone 1.0.34 (FH< UDP:3456 + JieLi CTP TCP:3333 -> UDP:6666/2224)
  autoDetect,
  lewei5G,
  fullhanVison,
  flowUfo,
  cooingDv,
}

/// Constantes reais extraídas do APK oficial RxDrone 1.0.34 (`ProtocolOfGPS` & `UDPClientGPS`).
class L900ProtocolConfig {
  /// IP padrão (sobrescrito automaticamente pelo Gateway Wi-Fi detectado: 192.168.1.1 / 192.168.80.1 / 192.168.8.1)
  static String droneIp = '192.168.1.1';

  /// Porta UDP REAL do `com.task.UDPClientGPS` (DEBUG_PORT = 3456)
  static int controlUdpPort = 3456;

  /// Porta TCP REAL do protocolo JieLi CTP para abrir a câmera (`OPEN_RT_STREAM`)
  static int ctpTcpPort = 3333;

  /// Portas UDP REAIS de recepção do stream de vídeo RTP/JPEG do RxDrone
  static int videoUdpPortPrimary = 6666;
  static int videoUdpPortSecondary = 2224;

  static L900ProtocolProfile activeProfile = L900ProtocolProfile.rxDroneFhGps;

  /// Intervalo real do `startGpsUdp(50)` no RxDrone = 50 ms (20 Hz)
  static const Duration controlLoopInterval = Duration(milliseconds: 50);

  // Cabeçalho binário EXATO de `com.fh.util.ProtocolOfGPS`: "FH<" (0x46 0x48 0x3C)
  static const int fhHeader0 = 0x46; // 'F'
  static const int fhHeader1 = 0x48; // 'H'
  static const int fhHeader2 = 0x3C; // '<'

  // CMD de Joysticks (`packagingRocker` -> 11 bytes)
  static const int cmdRocker = 0x6A; // 106

  // Comandos GPS exatos (`packageGpsSMessage` -> 8 bytes: funcPosi + funcData)
  static const int funcPosiFlight = 0x68; // 104
  static const int funcDataTakeoff = 0x01;
  static const int funcDataLand = 0x02;
  static const int funcDataStop = 0x04;
  static const int funcDataRth = 0x08;

  static const int funcPosiUnlock = 0x67; // 103
  static const int funcDataUnlock = 0x00;

  static const int funcPosiCalib = 0x66; // 102
  static const int funcDataCalibCompass = 0x02;
  static const int funcDataCalibGyro = 0x03;

  /// Monta pacote binário de 11 bytes IDÊNTICO a `ProtocolOfGPS.packagingRocker()`:
  /// [0x46, 0x48, 0x3C, 0x6A, 0x04, 0x00, pitch, roll, throttle, yaw, checksum]
  static List<int> buildFhRockerPacket({
    required int roll,
    required int pitch,
    required int throttle,
    required int yaw,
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
    pkt[10] = _fhXorChecksum(pkt, 3, 7);
    return pkt;
  }

  /// Monta pacote binário de 8 bytes IDÊNTICO a `ProtocolOfGPS.packageGpsSMessage()`:
  /// [0x46, 0x48, 0x3C, funcPosi, 0x01, 0x00, funcData, checksum]
  static List<int> buildFhCommandPacket(int funcPosi, int funcData) {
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
    pkt[7] = _fhXorChecksum(pkt, 3, 4);
    return pkt;
  }

  static int _fhXorChecksum(List<int> buf, int offset, int length) {
    int sum = 0;
    for (int i = 0; i < length; i++) {
      sum = (sum ^ (buf[offset + i] & 0xFF)) & 0xFF;
    }
    return sum;
  }

  /// Constrói frame binário do protocolo JieLi CTP (`CTP:` + topicLen LE + topic + jsonLen LE + json)
  static List<int> buildJieliCtpFrame(String topic, String jsonPayload) {
    final topicBytes = topic.codeUnits;
    final jsonBytes = jsonPayload.codeUnits;
    final out = <int>[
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
    return out;
  }
}

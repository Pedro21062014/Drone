enum L900ProtocolProfile {
  autoDetect,
  rxDroneStandard, // 192.168.1.1 / 172.16.10.1 UDP 8800/8080/50000
  lewei5G, // TCP 7060 (lewei_cmd) + UDP 50000 + UDP 40000
  fullhanVison, // 172.16.10.1 UDP 8080 + TCP 8888
  flowUfo, // 192.168.169.1 UDP 8800/8801
  cooingDv, // 192.168.1.1 UDP 7099 + RTSP 7070
}

class L900ProtocolConfig {
  /// IP padrão (sobrescrito automaticamente pelo Gateway Wi-Fi detectado)
  static String droneIp = '192.168.1.1';
  static int controlUdpPort = 8800;
  static int telemetryUdpPort = 8801;
  static int videoUdpPort = 8888;
  static int commandTcpPort = 7060;
  static L900ProtocolProfile activeProfile = L900ProtocolProfile.autoDetect;

  static const Duration controlLoopInterval = Duration(milliseconds: 40); // 25 Hz

  static const int frameHeader1 = 0x66;
  static const int frameHeader2 = 0x80;
  static const int frameFooter = 0x99;
  static const int stickNeutral = 0x80;

  static const int flagTakeoff = 0x01;
  static const int flagLand = 0x02;
  static const int flagEmergencyStop = 0x04;
  static const int flagRth = 0x08;
  static const int flagHeadless = 0x10;
  static const int flagGyroCalib = 0x20;
  static const int flagCompassCalib = 0x40;

  /// Payloads de inicialização de vídeo das famílias mais comuns no L900/RX Drone
  static const List<int> videoStartFlowUfo = [0xEF, 0x00, 0x04, 0x00];
  static const List<int> videoStartCooingDv = [0x01, 0x01];
  static const List<int> videoStartFullhan = [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x25, 0x25];

  static const List<int> cmdTakePhoto = [0x66, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x99];
  static const List<int> cmdToggleRecord = [0x66, 0x80, 0x80, 0x80, 0x80, 0x80, 0x81, 0x81, 0x99];
  static const List<int> cmdSwitchCamera = [0x66, 0x80, 0x80, 0x80, 0x80, 0x80, 0x82, 0x82, 0x99];

  /// Gera pacote binário de 46 bytes do protocolo Lewei (`lewei_cmd\0` + 9 uint32 LE)
  static List<int> buildLeweiCmd(int cmdId, {int arg1 = 1}) {
    final buf = List<int>.filled(46, 0);
    const magic = 'lewei_cmd';
    for (int i = 0; i < magic.length; i++) {
      buf[i] = magic.codeUnitAt(i);
    }
    // cmdId em offset 10 (little-endian 32-bit)
    buf[10] = cmdId & 0xFF;
    buf[11] = (cmdId >> 8) & 0xFF;
    buf[12] = (cmdId >> 16) & 0xFF;
    buf[13] = (cmdId >> 24) & 0xFF;
    // arg1 em offset 14
    buf[14] = arg1 & 0xFF;
    buf[15] = (arg1 >> 8) & 0xFF;
    return buf;
  }
}

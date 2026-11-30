/// ============================================================================
/// CONFIGURAÇÃO DO PROTOCOLO LYZRC L900 / L900 PRO (APP ORIGINAL "RX DRONE")
/// ============================================================================
/// O L900 cria uma rede Wi-Fi 5G própria (SSID geralmente "LYZRC-L900-5G-xxxx"
/// ou "RX-Drone-xxxx"). O smartphone recebe IP via DHCP na faixa 192.168.1.x
/// ou 172.16.10.x.
///
/// ONDE AJUSTAR CASO SEU LOTE DE FIRMWARE TENHA VARIAÇÃO:
/// 1. Capture o tráfego com PCAPdroid no Android + Wireshark (guia no README).
/// 2. Verifique o IP de destino e as portas UDP/TCP usadas pelo app RX Drone.
/// 3. Substitua os valores abaixo pelos bytes hexadecimais exatos capturados.
class L900ProtocolConfig {
  /// IP padrão do módulo Wi-Fi 5G do L900 (alguns lotes usam 192.168.1.1 ou 172.16.10.1)
  static const String droneIp = '192.168.1.1';

  /// Porta UDP de comandos de voo (20-25 Hz) e keepalive
  static const int controlUdpPort = 8800; // Variações comuns: 8800, 7099, 50000

  /// Porta UDP de telemetria GPS / Bateria / Satélites enviada pelo drone
  static const int telemetryUdpPort = 8801; // Variações comuns: 8801, 7100

  /// Porta UDP/RTSP do stream de vídeo (H.264 ou MJPEG)
  static const int videoUdpPort = 8888; // Variações comuns: 8888, 7070, 554 (RTSP)

  /// Porta TCP de controle de câmera / handshake inicial (quando aplicável)
  static const int commandTcpPort = 8802;

  /// Frequência do loop de controle (25 Hz = a cada 40 ms)
  static const Duration controlLoopInterval = Duration(milliseconds: 40);

  /// Cabeçalho e rodapé típicos do frame de controle de 8 a 11 bytes (estilo RX Drone / Lewei)
  /// Frame padrão: [0x66, 0x80, ROLL, PITCH, THROTTLE, YAW, FLAGS, CHECKSUM, 0x99]
  static const int frameHeader1 = 0x66;
  static const int frameHeader2 = 0x80;
  static const int frameFooter = 0x99;

  /// Valores neutros dos sticks (0x80 = 128 em escala 0x00..0xFF)
  static const int stickNeutral = 0x80;

  /// Flags de comando rápido no byte FLAGS (bitmask)
  static const int flagTakeoff = 0x01;
  static const int flagLand = 0x02;
  static const int flagEmergencyStop = 0x04;
  static const int flagRth = 0x08;
  static const int flagHeadless = 0x10;
  static const int flagGyroCalib = 0x20;
  static const int flagCompassCalib = 0x40;

  /// Pacote de inicialização / Keepalive do stream de vídeo (UDP/TCP)
  static const List<int> videoStartPayload = [0xEF, 0x00, 0x04, 0x00];
  static const List<int> keepalivePayload = [
    0x66,
    0x80,
    0x80,
    0x80,
    0x80,
    0x80,
    0x00,
    0x00,
    0x99,
  ];

  /// Comandos de câmera (Foto, Vídeo, Troca de câmera frontal/inferior)
  static const List<int> cmdTakePhoto = [0x66, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x99];
  static const List<int> cmdToggleRecord = [0x66, 0x80, 0x80, 0x80, 0x80, 0x80, 0x81, 0x81, 0x99];
  static const List<int> cmdSwitchCamera = [0x66, 0x80, 0x80, 0x80, 0x80, 0x80, 0x82, 0x82, 0x99];
}

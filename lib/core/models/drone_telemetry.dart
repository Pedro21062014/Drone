enum DroneFlightState {
  disconnected,
  readyToFly,
  takingOff,
  inFlight,
  rthActive,
  landing,
  orbitActive,
  followMeActive,
  waypointsActive,
  emergencyStopped,
}

enum DroneConnectionMode {
  simulator,
  wifiL900,
}

enum DroneEventSeverity {
  info,
  success,
  warning,
  error,
}

class DroneEventMessage {
  final String code;
  final String title;
  final String? detail;
  final DroneEventSeverity severity;
  final DateTime timestamp;

  DroneEventMessage({
    required this.code,
    required this.title,
    this.detail,
    this.severity = DroneEventSeverity.info,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();
}

class DroneTelemetry {
  final DroneFlightState flightState;
  final bool isConnected;
  final bool isMotorsArmed;
  final bool headlessMode;

  // Posição & Movimento
  final double latitude;
  final double longitude;
  final double homeLatitude;
  final double homeLongitude;
  final double altitudeMeters; // H (m)
  final double distanceToHomeMeters; // D (m)
  final double horizontalSpeedMs; // m/s
  final double verticalSpeedMs; // m/s

  // Atitude (graus)
  final double pitchDeg;
  final double rollDeg;
  final double yawDeg; // Proa 0..360°

  // Bateria 2S LiPo (7.4V nominal, 8.4V cheia, ~6.8V vazia)
  final double batteryPercent; // 0..100
  final double batteryVoltage; // V (ex: 7.4V)
  final double drainRatePercentPerSec; // %/s medido em voo
  final int estimatedRemainingFlightSec;
  final int lowVoltageLevel; // 0=normal, 1=IsLowVtg1, 2=IsLowVtg2

  // GPS & Link Wi-Fi 5G
  final int satellites;
  final bool gpsModeEnabled; // true = GPS Hold ativo | false = Modo Indoor/Óptico (GPS desativado)
  final bool gpsLocationOk; // data[20] & 0x01 (posicionamento GPS válido)
  final int planeFlagBit0; // data[12] & 0x0F (estado de armamento / RTH / failsafe)
  final int planeFlagBit1; // (data[12] >> 4) & 0x0F (1=GPS/Hold, 8=Indoor/Light, etc.)
  final String flightModeLabel; // ex: 'GPS', 'Indoor', 'Take Off', 'Land', 'Return'
  final int wifiSignalPercent; // 0..100
  final int wifiRssiDbm; // ex: -52 dBm

  // Saúde de Sensores & Protocolo Ativo
  final double rcBatteryPercent; // -1 = desconhecido, 0..100
  final int gpsQuality; // HDOP/qualidade GPS (0..100)
  final bool imuFailed;
  final bool magFailed;
  final bool baroFailed;
  final bool gpsFailed;
  final bool magCalibrationNeeded;
  final String telemetryProtocolName; // ex: 'HY 0x58', 'FH> 0x65', 'WS 0xFFFE', 'JieLi CTP'

  // Câmera & Sensores
  final double gimbalTiltDeg; // -90° a 0°
  final double downwardSensorMeters;
  final bool isRecording;
  final int recordingDurationSec;
  final int photoCount;

  // Trilha de voo recente
  final List<List<double>> flightTrail;

  const DroneTelemetry({
    this.flightState = DroneFlightState.disconnected,
    this.isConnected = false,
    this.isMotorsArmed = false,
    this.headlessMode = false,
    this.latitude = -23.550520,
    this.longitude = -46.633308,
    this.homeLatitude = -23.550520,
    this.homeLongitude = -46.633308,
    this.altitudeMeters = 0.0,
    this.distanceToHomeMeters = 0.0,
    this.horizontalSpeedMs = 0.0,
    this.verticalSpeedMs = 0.0,
    this.pitchDeg = 0.0,
    this.rollDeg = 0.0,
    this.yawDeg = 0.0,
    this.batteryPercent = 100.0,
    this.batteryVoltage = 8.40,
    this.drainRatePercentPerSec = 0.085,
    this.estimatedRemainingFlightSec = 1140,
    this.lowVoltageLevel = 0,
    this.satellites = 0,
    this.gpsModeEnabled = false,
    this.gpsLocationOk = false,
    this.planeFlagBit0 = 0,
    this.planeFlagBit1 = 0,
    this.flightModeLabel = '',
    this.wifiSignalPercent = 0,
    this.wifiRssiDbm = -90,
    this.rcBatteryPercent = -1.0,
    this.gpsQuality = 0,
    this.imuFailed = false,
    this.magFailed = false,
    this.baroFailed = false,
    this.gpsFailed = false,
    this.magCalibrationNeeded = false,
    this.telemetryProtocolName = '',
    this.gimbalTiltDeg = 0.0,
    this.downwardSensorMeters = 0.0,
    this.isRecording = false,
    this.recordingDurationSec = 0,
    this.photoCount = 0,
    this.flightTrail = const [],
  });

  DroneTelemetry copyWith({
    DroneFlightState? flightState,
    bool? isConnected,
    bool? isMotorsArmed,
    bool? headlessMode,
    double? latitude,
    double? longitude,
    double? homeLatitude,
    double? homeLongitude,
    double? altitudeMeters,
    double? distanceToHomeMeters,
    double? horizontalSpeedMs,
    double? verticalSpeedMs,
    double? pitchDeg,
    double? rollDeg,
    double? yawDeg,
    double? batteryPercent,
    double? batteryVoltage,
    double? drainRatePercentPerSec,
    int? estimatedRemainingFlightSec,
    int? lowVoltageLevel,
    int? satellites,
    bool? gpsModeEnabled,
    bool? gpsLocationOk,
    int? planeFlagBit0,
    int? planeFlagBit1,
    String? flightModeLabel,
    int? wifiSignalPercent,
    int? wifiRssiDbm,
    double? rcBatteryPercent,
    int? gpsQuality,
    bool? imuFailed,
    bool? magFailed,
    bool? baroFailed,
    bool? gpsFailed,
    bool? magCalibrationNeeded,
    String? telemetryProtocolName,
    double? gimbalTiltDeg,
    double? downwardSensorMeters,
    bool? isRecording,
    int? recordingDurationSec,
    int? photoCount,
    List<List<double>>? flightTrail,
  }) {
    return DroneTelemetry(
      flightState: flightState ?? this.flightState,
      isConnected: isConnected ?? this.isConnected,
      isMotorsArmed: isMotorsArmed ?? this.isMotorsArmed,
      headlessMode: headlessMode ?? this.headlessMode,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      homeLatitude: homeLatitude ?? this.homeLatitude,
      homeLongitude: homeLongitude ?? this.homeLongitude,
      altitudeMeters: altitudeMeters ?? this.altitudeMeters,
      distanceToHomeMeters: distanceToHomeMeters ?? this.distanceToHomeMeters,
      horizontalSpeedMs: horizontalSpeedMs ?? this.horizontalSpeedMs,
      verticalSpeedMs: verticalSpeedMs ?? this.verticalSpeedMs,
      pitchDeg: pitchDeg ?? this.pitchDeg,
      rollDeg: rollDeg ?? this.rollDeg,
      yawDeg: yawDeg ?? this.yawDeg,
      batteryPercent: batteryPercent ?? this.batteryPercent,
      batteryVoltage: batteryVoltage ?? this.batteryVoltage,
      drainRatePercentPerSec:
          drainRatePercentPerSec ?? this.drainRatePercentPerSec,
      estimatedRemainingFlightSec:
          estimatedRemainingFlightSec ?? this.estimatedRemainingFlightSec,
      lowVoltageLevel: lowVoltageLevel ?? this.lowVoltageLevel,
      satellites: satellites ?? this.satellites,
      gpsModeEnabled: gpsModeEnabled ?? this.gpsModeEnabled,
      gpsLocationOk: gpsLocationOk ?? this.gpsLocationOk,
      planeFlagBit0: planeFlagBit0 ?? this.planeFlagBit0,
      planeFlagBit1: planeFlagBit1 ?? this.planeFlagBit1,
      flightModeLabel: flightModeLabel ?? this.flightModeLabel,
      wifiSignalPercent: wifiSignalPercent ?? this.wifiSignalPercent,
      wifiRssiDbm: wifiRssiDbm ?? this.wifiRssiDbm,
      rcBatteryPercent: rcBatteryPercent ?? this.rcBatteryPercent,
      gpsQuality: gpsQuality ?? this.gpsQuality,
      imuFailed: imuFailed ?? this.imuFailed,
      magFailed: magFailed ?? this.magFailed,
      baroFailed: baroFailed ?? this.baroFailed,
      gpsFailed: gpsFailed ?? this.gpsFailed,
      magCalibrationNeeded: magCalibrationNeeded ?? this.magCalibrationNeeded,
      telemetryProtocolName:
          telemetryProtocolName ?? this.telemetryProtocolName,
      gimbalTiltDeg: gimbalTiltDeg ?? this.gimbalTiltDeg,
      downwardSensorMeters: downwardSensorMeters ?? this.downwardSensorMeters,
      isRecording: isRecording ?? this.isRecording,
      recordingDurationSec: recordingDurationSec ?? this.recordingDurationSec,
      photoCount: photoCount ?? this.photoCount,
      flightTrail: flightTrail ?? this.flightTrail,
    );
  }
}

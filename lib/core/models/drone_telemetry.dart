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

  // GPS & Link Wi-Fi 5G
  final int satellites;
  final int wifiSignalPercent; // 0..100
  final int wifiRssiDbm; // ex: -52 dBm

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
    this.satellites = 0,
    this.wifiSignalPercent = 0,
    this.wifiRssiDbm = -90,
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
    int? satellites,
    int? wifiSignalPercent,
    int? wifiRssiDbm,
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
      satellites: satellites ?? this.satellites,
      wifiSignalPercent: wifiSignalPercent ?? this.wifiSignalPercent,
      wifiRssiDbm: wifiRssiDbm ?? this.wifiRssiDbm,
      gimbalTiltDeg: gimbalTiltDeg ?? this.gimbalTiltDeg,
      downwardSensorMeters: downwardSensorMeters ?? this.downwardSensorMeters,
      isRecording: isRecording ?? this.isRecording,
      recordingDurationSec: recordingDurationSec ?? this.recordingDurationSec,
      photoCount: photoCount ?? this.photoCount,
      flightTrail: flightTrail ?? this.flightTrail,
    );
  }
}

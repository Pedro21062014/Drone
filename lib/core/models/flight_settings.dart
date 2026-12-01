enum StickMode { mode1, mode2, mode3 }

enum SpeedProfile { cine, normal, sport }

enum UnitSystem { metric, imperial }

enum ObstacleAction { bypass, brake, off }

enum CameraCaptureMode { photo, video, quickShot }

enum VideoCodec { h264, h265 }

class FlightSettings {
  // Safety
  final ObstacleAction obstacleAction;
  final double autoRthAltitudeMeters; // padrão 30m
  final double maxAltitudeMeters; // padrão 120m
  final double maxDistanceMeters; // padrão 500m
  final double rthReturnSpeedMs; // padrão 6.0 m/s
  final double rthSafetyMarginPercent; // margem extra p/ Auto-RTH (ex: 10% ou 20%)
  final double criticalBatteryPercent; // mínimo absoluto 2S (ex: 20%)
  final bool gpsTakeoffLock; // trava decolagem se satélites < 7

  // Control
  final UnitSystem unitSystem;
  final StickMode stickMode;
  final SpeedProfile speedProfile;
  final bool showVirtualJoysticks;
  final double pitchTrim; // -0.2 a +0.2
  final double rollTrim; // -0.2 a +0.2
  /// Aplica o trim só enquanto o piloto está no stick. Com `false` (padrão),
  /// um drone parado no ar NUNCA recebe inclinação residual do trim — era isso
  /// que fazia o drone "ir sozinho para frente" sem ninguém mexer no comando.
  final bool applyTrimAlways;
  final double yawExpo; // 0.1 a 1.0

  // Camera
  final bool showGridlines;
  final bool showHistogram;
  final bool showVerticalMask916;
  final bool proExposureMode;
  final int iso;
  final String shutterSpeed;
  final double evCompensation;
  final int whiteBalanceKelvin;
  final VideoCodec videoCodec;
  final String antiFlicker; // Off, Auto, 50Hz, 60Hz
  final double digitalZoom; // 1.0 a 3.0

  // Transmission
  final bool hdVideoDefinition; // true=HD, false=Smooth
  final bool frequency58Ghz; // true=5.8GHz (L900 5G), false=2.4GHz

  const FlightSettings({
    this.obstacleAction = ObstacleAction.brake,
    this.autoRthAltitudeMeters = 30.0,
    this.maxAltitudeMeters = 120.0,
    this.maxDistanceMeters = 500.0,
    this.rthReturnSpeedMs = 6.0,
    this.rthSafetyMarginPercent = 12.0,
    this.criticalBatteryPercent = 20.0,
    this.gpsTakeoffLock = true,
    this.unitSystem = UnitSystem.metric,
    this.stickMode = StickMode.mode2,
    this.speedProfile = SpeedProfile.normal,
    this.showVirtualJoysticks = true,
    this.pitchTrim = 0.0,
    this.rollTrim = 0.0,
    this.applyTrimAlways = false,
    this.yawExpo = 0.5,
    this.showGridlines = false,
    this.showHistogram = false,
    this.showVerticalMask916 = false,
    this.proExposureMode = false,
    this.iso = 100,
    this.shutterSpeed = '1/500',
    this.evCompensation = 0.0,
    this.whiteBalanceKelvin = 5500,
    this.videoCodec = VideoCodec.h264,
    this.antiFlicker = '60 Hz',
    this.digitalZoom = 1.0,
    this.hdVideoDefinition = true,
    this.frequency58Ghz = true,
  });

  double get speedMultiplier {
    switch (speedProfile) {
      case SpeedProfile.cine:
        return 0.30;
      case SpeedProfile.normal:
        return 0.60;
      case SpeedProfile.sport:
        return 1.00;
    }
  }

  String get speedLabel {
    switch (speedProfile) {
      case SpeedProfile.cine:
        return 'C Mode';
      case SpeedProfile.normal:
        return 'N Mode';
      case SpeedProfile.sport:
        return 'S Mode';
    }
  }

  FlightSettings copyWith({
    ObstacleAction? obstacleAction,
    double? autoRthAltitudeMeters,
    double? maxAltitudeMeters,
    double? maxDistanceMeters,
    double? rthReturnSpeedMs,
    double? rthSafetyMarginPercent,
    double? criticalBatteryPercent,
    bool? gpsTakeoffLock,
    UnitSystem? unitSystem,
    StickMode? stickMode,
    SpeedProfile? speedProfile,
    bool? showVirtualJoysticks,
    double? pitchTrim,
    double? rollTrim,
    bool? applyTrimAlways,
    double? yawExpo,
    bool? showGridlines,
    bool? showHistogram,
    bool? showVerticalMask916,
    bool? proExposureMode,
    int? iso,
    String? shutterSpeed,
    double? evCompensation,
    int? whiteBalanceKelvin,
    VideoCodec? videoCodec,
    String? antiFlicker,
    double? digitalZoom,
    bool? hdVideoDefinition,
    bool? frequency58Ghz,
  }) {
    return FlightSettings(
      obstacleAction: obstacleAction ?? this.obstacleAction,
      autoRthAltitudeMeters:
          autoRthAltitudeMeters ?? this.autoRthAltitudeMeters,
      maxAltitudeMeters: maxAltitudeMeters ?? this.maxAltitudeMeters,
      maxDistanceMeters: maxDistanceMeters ?? this.maxDistanceMeters,
      rthReturnSpeedMs: rthReturnSpeedMs ?? this.rthReturnSpeedMs,
      rthSafetyMarginPercent:
          rthSafetyMarginPercent ?? this.rthSafetyMarginPercent,
      criticalBatteryPercent:
          criticalBatteryPercent ?? this.criticalBatteryPercent,
      gpsTakeoffLock: gpsTakeoffLock ?? this.gpsTakeoffLock,
      unitSystem: unitSystem ?? this.unitSystem,
      stickMode: stickMode ?? this.stickMode,
      speedProfile: speedProfile ?? this.speedProfile,
      showVirtualJoysticks: showVirtualJoysticks ?? this.showVirtualJoysticks,
      pitchTrim: pitchTrim ?? this.pitchTrim,
      rollTrim: rollTrim ?? this.rollTrim,
      applyTrimAlways: applyTrimAlways ?? this.applyTrimAlways,
      yawExpo: yawExpo ?? this.yawExpo,
      showGridlines: showGridlines ?? this.showGridlines,
      showHistogram: showHistogram ?? this.showHistogram,
      showVerticalMask916: showVerticalMask916 ?? this.showVerticalMask916,
      proExposureMode: proExposureMode ?? this.proExposureMode,
      iso: iso ?? this.iso,
      shutterSpeed: shutterSpeed ?? this.shutterSpeed,
      evCompensation: evCompensation ?? this.evCompensation,
      whiteBalanceKelvin: whiteBalanceKelvin ?? this.whiteBalanceKelvin,
      videoCodec: videoCodec ?? this.videoCodec,
      antiFlicker: antiFlicker ?? this.antiFlicker,
      digitalZoom: digitalZoom ?? this.digitalZoom,
      hdVideoDefinition: hdVideoDefinition ?? this.hdVideoDefinition,
      frequency58Ghz: frequency58Ghz ?? this.frequency58Ghz,
    );
  }

  Map<String, dynamic> toJson() => {
        'obstacleAction': obstacleAction.name,
        'autoRthAltitudeMeters': autoRthAltitudeMeters,
        'maxAltitudeMeters': maxAltitudeMeters,
        'maxDistanceMeters': maxDistanceMeters,
        'rthReturnSpeedMs': rthReturnSpeedMs,
        'rthSafetyMarginPercent': rthSafetyMarginPercent,
        'criticalBatteryPercent': criticalBatteryPercent,
        'gpsTakeoffLock': gpsTakeoffLock,
        'unitSystem': unitSystem.name,
        'stickMode': stickMode.name,
        'speedProfile': speedProfile.name,
        'showVirtualJoysticks': showVirtualJoysticks,
        'pitchTrim': pitchTrim,
        'rollTrim': rollTrim,
        'applyTrimAlways': applyTrimAlways,
        'yawExpo': yawExpo,
        'showGridlines': showGridlines,
        'showHistogram': showHistogram,
        'showVerticalMask916': showVerticalMask916,
        'proExposureMode': proExposureMode,
        'iso': iso,
        'shutterSpeed': shutterSpeed,
        'evCompensation': evCompensation,
        'whiteBalanceKelvin': whiteBalanceKelvin,
        'videoCodec': videoCodec.name,
        'antiFlicker': antiFlicker,
        'digitalZoom': digitalZoom,
        'hdVideoDefinition': hdVideoDefinition,
        'frequency58Ghz': frequency58Ghz,
      };

  factory FlightSettings.fromJson(Map<String, dynamic> json) {
    T enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) {
      if (raw is String) {
        for (final v in values) {
          if (v.name == raw) return v;
        }
      }
      return fallback;
    }

    return FlightSettings(
      obstacleAction: enumByName(
        ObstacleAction.values,
        json['obstacleAction'],
        ObstacleAction.brake,
      ),
      autoRthAltitudeMeters:
          (json['autoRthAltitudeMeters'] as num?)?.toDouble() ?? 30.0,
      maxAltitudeMeters:
          (json['maxAltitudeMeters'] as num?)?.toDouble() ?? 120.0,
      maxDistanceMeters:
          (json['maxDistanceMeters'] as num?)?.toDouble() ?? 500.0,
      rthReturnSpeedMs:
          (json['rthReturnSpeedMs'] as num?)?.toDouble() ?? 6.0,
      rthSafetyMarginPercent:
          (json['rthSafetyMarginPercent'] as num?)?.toDouble() ?? 12.0,
      criticalBatteryPercent:
          (json['criticalBatteryPercent'] as num?)?.toDouble() ?? 20.0,
      gpsTakeoffLock: json['gpsTakeoffLock'] as bool? ?? true,
      unitSystem: enumByName(
        UnitSystem.values,
        json['unitSystem'],
        UnitSystem.metric,
      ),
      stickMode: enumByName(
        StickMode.values,
        json['stickMode'],
        StickMode.mode2,
      ),
      speedProfile: enumByName(
        SpeedProfile.values,
        json['speedProfile'],
        SpeedProfile.normal,
      ),
      showVirtualJoysticks: json['showVirtualJoysticks'] as bool? ?? true,
      pitchTrim: (json['pitchTrim'] as num?)?.toDouble() ?? 0.0,
      rollTrim: (json['rollTrim'] as num?)?.toDouble() ?? 0.0,
      applyTrimAlways: json['applyTrimAlways'] as bool? ?? false,
      yawExpo: (json['yawExpo'] as num?)?.toDouble() ?? 0.5,
      showGridlines: json['showGridlines'] as bool? ?? false,
      showHistogram: json['showHistogram'] as bool? ?? false,
      showVerticalMask916: json['showVerticalMask916'] as bool? ?? false,
      proExposureMode: json['proExposureMode'] as bool? ?? false,
      iso: json['iso'] as int? ?? 100,
      shutterSpeed: json['shutterSpeed'] as String? ?? '1/500',
      evCompensation: (json['evCompensation'] as num?)?.toDouble() ?? 0.0,
      whiteBalanceKelvin: json['whiteBalanceKelvin'] as int? ?? 5500,
      videoCodec: enumByName(
        VideoCodec.values,
        json['videoCodec'],
        VideoCodec.h264,
      ),
      antiFlicker: json['antiFlicker'] as String? ?? '60 Hz',
      digitalZoom: (json['digitalZoom'] as num?)?.toDouble() ?? 1.0,
      hdVideoDefinition: json['hdVideoDefinition'] as bool? ?? true,
      frequency58Ghz: json['frequency58Ghz'] as bool? ?? true,
    );
  }
}

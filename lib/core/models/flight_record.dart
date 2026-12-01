import 'dart:math' as math;
import 'drone_telemetry.dart';

class FlightSample {
  final int elapsedMs;
  final double latitude;
  final double longitude;
  final double altitudeMeters;
  final double distanceToHomeMeters;
  final double horizontalSpeedMs;
  final double verticalSpeedMs;
  final double rollDeg;
  final double pitchDeg;
  final double yawDeg;
  final double batteryPercent;
  final double batteryVoltage;
  final double? rcBatteryPercent;
  final int satellites;
  final bool gpsLocationOk;
  final bool gpsModeEnabled;
  final String flightModeLabel;
  final bool isMotorsArmed;
  final bool isRthActive;
  final int wifiSignalPercent;
  final double windSpeedMs;
  final int sensorFaultMask;

  const FlightSample({
    required this.elapsedMs,
    required this.latitude,
    required this.longitude,
    required this.altitudeMeters,
    required this.distanceToHomeMeters,
    required this.horizontalSpeedMs,
    required this.verticalSpeedMs,
    required this.rollDeg,
    required this.pitchDeg,
    required this.yawDeg,
    required this.batteryPercent,
    required this.batteryVoltage,
    this.rcBatteryPercent,
    required this.satellites,
    required this.gpsLocationOk,
    required this.gpsModeEnabled,
    required this.flightModeLabel,
    required this.isMotorsArmed,
    required this.isRthActive,
    required this.wifiSignalPercent,
    this.windSpeedMs = 0.0,
    this.sensorFaultMask = 0,
  });

  bool get imuFailed => (sensorFaultMask & 0x01) != 0;
  bool get magFailed => (sensorFaultMask & 0x02) != 0;
  bool get baroFailed => (sensorFaultMask & 0x04) != 0;
  bool get gpsFailed => (sensorFaultMask & 0x08) != 0;
  bool get magCalNeeded => (sensorFaultMask & 0x10) != 0;

  /// Estima a velocidade do vento em voo pela inclinação real do IMU
  /// necessária para compensar o arrasto além do movimento horizontal medido.
  ///
  /// Cuidado importante: quando o drone está ARMADO mas **parado no chão** com
  /// o acelerador em zero, o firmware inclina o chassi alguns graus ao armar os
  /// motores. Isso era lido como "inclinação sem velocidade" = vento alto, e o
  /// app avisava "vento forte" sem vento nenhum. Por isso o cálculo só vale
  /// com o drone realmente no ar (altura > 0,4 m).
  static double estimateWindSpeedMs(DroneTelemetry t) {
    final flying = t.altitudeMeters > 0.4 || t.downwardSensorMeters > 0.4;
    if (!flying) return 0.0;
    final tiltDeg =
        math.sqrt(t.rollDeg * t.rollDeg + t.pitchDeg * t.pitchDeg);
    final expectedTiltDeg = t.horizontalSpeedMs * 1.85;
    final excessDeg = math.max(0.0, tiltDeg - expectedTiltDeg - 1.5);
    return double.parse((excessDeg * 0.48).clamp(0.0, 20.0).toStringAsFixed(1));
  }

  factory FlightSample.fromTelemetry(DroneTelemetry t, int elapsedMs) {
    int mask = 0;
    if (t.imuFailed) mask |= 0x01;
    if (t.magFailed) mask |= 0x02;
    if (t.baroFailed) mask |= 0x04;
    if (t.gpsFailed) mask |= 0x08;
    if (t.magCalibrationNeeded) mask |= 0x10;

    final effectiveAlt =
        (t.altitudeMeters.abs() < 0.05 && t.downwardSensorMeters > 0.05)
            ? t.downwardSensorMeters
            : t.altitudeMeters;

    final hasRealCoords = (t.latitude.abs() > 0.0001 || t.longitude.abs() > 0.0001) &&
        (t.latitude - (-23.550520)).abs() > 0.00001;
    final effectiveGpsMode = t.gpsModeEnabled ||
        (t.gpsLocationOk && t.satellites >= 5) ||
        (hasRealCoords && t.satellites >= 7 && t.flightModeLabel != 'Indoor');

    final normalizedLabel = (t.flightModeLabel.isNotEmpty &&
            !(t.flightModeLabel == 'Indoor' && effectiveGpsMode))
        ? t.flightModeLabel
        : (effectiveGpsMode ? 'GPS' : 'Indoor');

    return FlightSample(
      elapsedMs: elapsedMs,
      latitude: t.latitude,
      longitude: t.longitude,
      altitudeMeters: double.parse(effectiveAlt.toStringAsFixed(2)),
      distanceToHomeMeters:
          double.parse(t.distanceToHomeMeters.toStringAsFixed(2)),
      horizontalSpeedMs: double.parse(t.horizontalSpeedMs.toStringAsFixed(2)),
      verticalSpeedMs: double.parse(t.verticalSpeedMs.toStringAsFixed(2)),
      rollDeg: double.parse(t.rollDeg.toStringAsFixed(1)),
      pitchDeg: double.parse(t.pitchDeg.toStringAsFixed(1)),
      yawDeg: double.parse(t.yawDeg.toStringAsFixed(1)),
      batteryPercent: double.parse(t.batteryPercent.toStringAsFixed(1)),
      batteryVoltage: double.parse(t.batteryVoltage.toStringAsFixed(2)),
      rcBatteryPercent: t.rcBatteryPercent >= 0
          ? double.parse(t.rcBatteryPercent.toStringAsFixed(0))
          : null,
      satellites: t.satellites,
      gpsLocationOk: t.gpsLocationOk,
      gpsModeEnabled: effectiveGpsMode,
      flightModeLabel: normalizedLabel,
      isMotorsArmed: t.isMotorsArmed,
      isRthActive: t.flightState == DroneFlightState.rthActive,
      wifiSignalPercent: t.wifiSignalPercent,
      windSpeedMs: estimateWindSpeedMs(t),
      sensorFaultMask: mask,
    );
  }

  Map<String, dynamic> toJson() => {
        't': elapsedMs,
        'la': latitude,
        'ln': longitude,
        'al': altitudeMeters,
        'di': distanceToHomeMeters,
        'hs': horizontalSpeedMs,
        'vs': verticalSpeedMs,
        'r': rollDeg,
        'p': pitchDeg,
        'y': yawDeg,
        'bp': batteryPercent,
        'bv': batteryVoltage,
        if (rcBatteryPercent != null) 'rb': rcBatteryPercent,
        'sa': satellites,
        'go': gpsLocationOk ? 1 : 0,
        'gm': gpsModeEnabled ? 1 : 0,
        if (flightModeLabel.isNotEmpty) 'ml': flightModeLabel,
        'ar': isMotorsArmed ? 1 : 0,
        'rt': isRthActive ? 1 : 0,
        'wf': wifiSignalPercent,
        'wi': windSpeedMs,
        if (sensorFaultMask != 0) 'sf': sensorFaultMask,
      };

  factory FlightSample.fromJson(Map<String, dynamic> json) => FlightSample(
        elapsedMs: json['t'] as int? ?? 0,
        latitude: (json['la'] as num?)?.toDouble() ?? 0.0,
        longitude: (json['ln'] as num?)?.toDouble() ?? 0.0,
        altitudeMeters: (json['al'] as num?)?.toDouble() ?? 0.0,
        distanceToHomeMeters: (json['di'] as num?)?.toDouble() ?? 0.0,
        horizontalSpeedMs: (json['hs'] as num?)?.toDouble() ?? 0.0,
        verticalSpeedMs: (json['vs'] as num?)?.toDouble() ?? 0.0,
        rollDeg: (json['r'] as num?)?.toDouble() ?? 0.0,
        pitchDeg: (json['p'] as num?)?.toDouble() ?? 0.0,
        yawDeg: (json['y'] as num?)?.toDouble() ?? 0.0,
        batteryPercent: (json['bp'] as num?)?.toDouble() ?? 0.0,
        batteryVoltage: (json['bv'] as num?)?.toDouble() ?? 0.0,
        rcBatteryPercent: (json['rb'] as num?)?.toDouble(),
        satellites: json['sa'] as int? ?? 0,
        gpsLocationOk: (json['go'] as int? ?? 0) == 1,
        gpsModeEnabled: (json['gm'] as int? ?? 0) == 1,
        flightModeLabel: json['ml'] as String? ?? '',
        isMotorsArmed: (json['ar'] as int? ?? 0) == 1,
        isRthActive: (json['rt'] as int? ?? 0) == 1,
        wifiSignalPercent: json['wf'] as int? ?? 0,
        windSpeedMs: (json['wi'] as num?)?.toDouble() ?? 0.0,
        sensorFaultMask: json['sf'] as int? ?? 0,
      );
}

class FlightRecordSummary {
  final String id;
  final String title;
  final DateTime startedAt;
  final DateTime endedAt;
  final int durationSeconds;
  final String modeName;
  final String protocolName;
  final String endReason;
  final double maxAltitudeMeters;
  final double maxDistanceMeters;
  final double maxSpeedMs;
  final double minBatteryPercent;
  final int sampleCount;
  final double homeLatitude;
  final double homeLongitude;
  final double lastLatitude;
  final double lastLongitude;
  final int maxSatellites;
  final int minSatellites;
  final double maxWindMs;
  final double avgWindMs;
  final int gpsActiveSamples;
  final String flightEnvironmentMode;
  final String? filePath;

  const FlightRecordSummary({
    required this.id,
    required this.title,
    required this.startedAt,
    required this.endedAt,
    required this.durationSeconds,
    required this.modeName,
    this.protocolName = '',
    this.endReason = 'manual_disconnect',
    required this.maxAltitudeMeters,
    required this.maxDistanceMeters,
    required this.maxSpeedMs,
    required this.minBatteryPercent,
    required this.sampleCount,
    required this.homeLatitude,
    required this.homeLongitude,
    required this.lastLatitude,
    required this.lastLongitude,
    this.maxSatellites = 0,
    this.minSatellites = 0,
    this.maxWindMs = 0.0,
    this.avgWindMs = 0.0,
    this.gpsActiveSamples = 0,
    this.flightEnvironmentMode = '',
    this.filePath,
  });

  bool get isGpsFlight {
    if (flightEnvironmentMode == 'GPS') return true;
    if (flightEnvironmentMode == 'Indoor') return false;
    return gpsActiveSamples > 0 || maxSatellites >= 6;
  }

  String get resolvedEnvironmentLabel => isGpsFlight ? 'GPS' : 'Indoor';

  String get endReasonLabel {
    switch (endReason) {
      case 'wifi_disconnected':
        return 'Auto: Wi-Fi desconectado';
      case 'manual_disconnect':
        return 'Encerrado manualmente';
      case 'recording_active':
        return 'Em gravação';
      default:
        return endReason;
    }
  }

  FlightRecordSummary copyWith({
    String? filePath,
    int? maxSatellites,
    int? minSatellites,
    double? maxWindMs,
    double? avgWindMs,
    int? gpsActiveSamples,
    String? flightEnvironmentMode,
  }) {
    return FlightRecordSummary(
      id: id,
      title: title,
      startedAt: startedAt,
      endedAt: endedAt,
      durationSeconds: durationSeconds,
      modeName: modeName,
      protocolName: protocolName,
      endReason: endReason,
      maxAltitudeMeters: maxAltitudeMeters,
      maxDistanceMeters: maxDistanceMeters,
      maxSpeedMs: maxSpeedMs,
      minBatteryPercent: minBatteryPercent,
      sampleCount: sampleCount,
      homeLatitude: homeLatitude,
      homeLongitude: homeLongitude,
      lastLatitude: lastLatitude,
      lastLongitude: lastLongitude,
      maxSatellites: maxSatellites ?? this.maxSatellites,
      minSatellites: minSatellites ?? this.minSatellites,
      maxWindMs: maxWindMs ?? this.maxWindMs,
      avgWindMs: avgWindMs ?? this.avgWindMs,
      gpsActiveSamples: gpsActiveSamples ?? this.gpsActiveSamples,
      flightEnvironmentMode:
          flightEnvironmentMode ?? this.flightEnvironmentMode,
      filePath: filePath ?? this.filePath,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'startedAt': startedAt.toIso8601String(),
        'endedAt': endedAt.toIso8601String(),
        'durationSeconds': durationSeconds,
        'modeName': modeName,
        'protocolName': protocolName,
        'endReason': endReason,
        'maxAltitudeMeters': maxAltitudeMeters,
        'maxDistanceMeters': maxDistanceMeters,
        'maxSpeedMs': maxSpeedMs,
        'minBatteryPercent': minBatteryPercent,
        'sampleCount': sampleCount,
        'homeLatitude': homeLatitude,
        'homeLongitude': homeLongitude,
        'lastLatitude': lastLatitude,
        'lastLongitude': lastLongitude,
        'maxSatellites': maxSatellites,
        'minSatellites': minSatellites,
        'maxWindMs': maxWindMs,
        'avgWindMs': avgWindMs,
        'gpsActiveSamples': gpsActiveSamples,
        'flightEnvironmentMode': flightEnvironmentMode,
        if (filePath != null) 'filePath': filePath,
      };

  factory FlightRecordSummary.fromJson(Map<String, dynamic> json) =>
      FlightRecordSummary(
        id: json['id'] as String,
        title: json['title'] as String? ?? 'Voo L900',
        startedAt: DateTime.parse(json['startedAt'] as String),
        endedAt: DateTime.parse(json['endedAt'] as String),
        durationSeconds: json['durationSeconds'] as int? ?? 0,
        modeName: json['modeName'] as String? ?? 'LYZRC L900',
        protocolName: json['protocolName'] as String? ?? '',
        endReason: json['endReason'] as String? ?? 'manual_disconnect',
        maxAltitudeMeters:
            (json['maxAltitudeMeters'] as num?)?.toDouble() ?? 0.0,
        maxDistanceMeters:
            (json['maxDistanceMeters'] as num?)?.toDouble() ?? 0.0,
        maxSpeedMs: (json['maxSpeedMs'] as num?)?.toDouble() ?? 0.0,
        minBatteryPercent:
            (json['minBatteryPercent'] as num?)?.toDouble() ?? 100.0,
        sampleCount: json['sampleCount'] as int? ?? 0,
        homeLatitude: (json['homeLatitude'] as num?)?.toDouble() ?? 0.0,
        homeLongitude: (json['homeLongitude'] as num?)?.toDouble() ?? 0.0,
        lastLatitude: (json['lastLatitude'] as num?)?.toDouble() ?? 0.0,
        lastLongitude: (json['lastLongitude'] as num?)?.toDouble() ?? 0.0,
        maxSatellites: json['maxSatellites'] as int? ?? 0,
        minSatellites: json['minSatellites'] as int? ?? 0,
        maxWindMs: (json['maxWindMs'] as num?)?.toDouble() ?? 0.0,
        avgWindMs: (json['avgWindMs'] as num?)?.toDouble() ?? 0.0,
        gpsActiveSamples: json['gpsActiveSamples'] as int? ?? 0,
        flightEnvironmentMode:
            json['flightEnvironmentMode'] as String? ?? '',
        filePath: json['filePath'] as String?,
      );
}

class FlightRecord {
  final FlightRecordSummary summary;
  final List<FlightSample> samples;

  const FlightRecord({
    required this.summary,
    required this.samples,
  });

  /// Recalcula métricas resumidas a partir das amostras caso o resumo tenha
  /// sido salvo antes ou esteja incompleto.
  FlightRecordSummary enrichedSummary() {
    if (samples.isEmpty) return summary;
    double maxAlt = summary.maxAltitudeMeters;
    double maxDist = summary.maxDistanceMeters;
    double maxSpd = summary.maxSpeedMs;
    double minBat = summary.minBatteryPercent;
    int maxSats = summary.maxSatellites;
    int minSats = summary.minSatellites > 0 ? summary.minSatellites : 999;
    double maxWind = summary.maxWindMs;
    double windSum = 0.0;
    int gpsSamples = 0;

    for (final s in samples) {
      if (s.altitudeMeters > maxAlt) maxAlt = s.altitudeMeters;
      if (s.distanceToHomeMeters > maxDist) maxDist = s.distanceToHomeMeters;
      if (s.horizontalSpeedMs > maxSpd) maxSpd = s.horizontalSpeedMs;
      if (s.batteryPercent > 0 && s.batteryPercent < minBat) {
        minBat = s.batteryPercent;
      }
      if (s.satellites > maxSats) maxSats = s.satellites;
      if (s.satellites > 0 && s.satellites < minSats) minSats = s.satellites;
      if (s.windSpeedMs > maxWind) maxWind = s.windSpeedMs;
      windSum += s.windSpeedMs;
      if (s.gpsModeEnabled || (s.gpsLocationOk && s.satellites >= 5)) {
        gpsSamples++;
      }
    }

    final avgWind = windSum / samples.length;
    final resolvedMinSats = minSats == 999 ? 0 : minSats;
    final envMode = (gpsSamples > 0 || maxSats >= 6) ? 'GPS' : 'Indoor';

    return FlightRecordSummary(
      id: summary.id,
      title: summary.title,
      startedAt: summary.startedAt,
      endedAt: summary.endedAt,
      durationSeconds: summary.durationSeconds,
      modeName: summary.modeName,
      protocolName: summary.protocolName,
      endReason: summary.endReason,
      maxAltitudeMeters: maxAlt,
      maxDistanceMeters: maxDist,
      maxSpeedMs: maxSpd,
      minBatteryPercent: minBat,
      sampleCount: samples.length,
      homeLatitude: summary.homeLatitude,
      homeLongitude: summary.homeLongitude,
      lastLatitude: summary.lastLatitude,
      lastLongitude: summary.lastLongitude,
      maxSatellites: maxSats,
      minSatellites: resolvedMinSats,
      maxWindMs: double.parse(maxWind.toStringAsFixed(1)),
      avgWindMs: double.parse(avgWind.toStringAsFixed(1)),
      gpsActiveSamples: gpsSamples,
      flightEnvironmentMode: envMode,
      filePath: summary.filePath,
    );
  }

  Map<String, dynamic> toJson() => {
        'version': 2,
        'summary': summary.toJson(),
        'samples': samples.map((s) => s.toJson()).toList(),
      };

  factory FlightRecord.fromJson(Map<String, dynamic> json) {
    final sumJson = json['summary'] as Map<String, dynamic>? ?? const {};
    final rawSamples = json['samples'] as List? ?? const [];
    return FlightRecord(
      summary: FlightRecordSummary.fromJson(sumJson),
      samples: rawSamples
          .whereType<Map<String, dynamic>>()
          .map(FlightSample.fromJson)
          .toList(),
    );
  }
}

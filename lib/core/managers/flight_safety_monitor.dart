import 'dart:math' as math;

import '../models/drone_telemetry.dart';
import '../models/flight_record.dart';
import '../models/flight_settings.dart';
import '../models/geo_zone.dart';
import 'flight_alert_manager.dart';
import 'smart_battery_rth_manager.dart';

/// Resultado de uma avaliação do monitor: alertas novos (ainda não emitidos)
/// e o estado consolidado usado pelos banners do HUD.
class FlightSafetyEvaluation {
  final List<FlightAlert> newAlerts;
  final bool insideRestrictedZone;
  final GeoZone? activeZone;
  final double? distanceToZoneEdgeMeters;
  final double estimatedWindMs;
  final bool rthPromptActive;

  const FlightSafetyEvaluation({
    this.newAlerts = const [],
    this.insideRestrictedZone = false,
    this.activeZone,
    this.distanceToZoneEdgeMeters,
    this.estimatedWindMs = 0.0,
    this.rthPromptActive = false,
  });
}

/// Monitor de segurança de voo: transforma telemetria em avisos com som.
///
/// Regras de ouro:
/// - NUNCA aciona RTH sozinho. Bateria crítica/distância apenas geram um
///   aviso sonoro pedindo confirmação do piloto.
/// - Cada alerta tem "cooldown" próprio para não virar metralhadora de beeps.
/// - Zonas GEO usam histerese (entra a 0 m, sai a 25 m) para evitar pisca-pisca.
class FlightSafetyMonitor {
  static const double _windStrongMs = 7.0;
  static const double _windGustDeltaMs = 3.2;
  static const double _zoneExitHysteresisMeters = 25.0;
  static const double _zoneApproachMeters = 250.0;
  static const double _lowSatellites = 6;

  final Map<FlightAlertKind, DateTime> _lastEmit = {};
  final Map<FlightAlertKind, Duration> _cooldowns = {
    FlightAlertKind.geofenceEntry: const Duration(seconds: 40),
    FlightAlertKind.geofenceApproach: const Duration(seconds: 90),
    FlightAlertKind.geofenceExit: const Duration(seconds: 30),
    FlightAlertKind.windStrong: const Duration(seconds: 75),
    FlightAlertKind.windGust: const Duration(seconds: 60),
    FlightAlertKind.rthBattery: const Duration(seconds: 45),
    FlightAlertKind.rthCritical: const Duration(seconds: 25),
    FlightAlertKind.linkLoss: const Duration(seconds: 30),
    FlightAlertKind.gpsWeak: const Duration(seconds: 60),
    FlightAlertKind.altitudeLimit: const Duration(seconds: 45),
    FlightAlertKind.distanceLimit: const Duration(seconds: 45),
    FlightAlertKind.obstacle: const Duration(seconds: 20),
  };

  bool _insideZone = false;
  GeoZone? _activeZone;
  bool _rthPromptActive = false;
  FlightAlert? _rthPromptAlert;

  double _lastWindMs = 0.0;
  DateTime? _lastWindAt;
  int _windHighSamples = 0;
  int? _windHighSinceMs;
  static const int _windSustainSamples = 4;
  bool _wasConnected = true;
  bool _wasBraking = false;

  bool get rthPromptActive => _rthPromptActive;
  FlightAlert? get rthPromptAlert => _rthPromptAlert;
  bool get insideZone => _insideZone;
  GeoZone? get activeZone => _activeZone;

  void clearRthPrompt() {
    _rthPromptActive = false;
    _rthPromptAlert = null;
  }

  /// Marca o prompt como dispensado (piloto tocou em "Agora não").
  void dismissRthPrompt() => clearRthPrompt();

  void reset() {
    _lastEmit.clear();
    _insideZone = false;
    _activeZone = null;
    _rthPromptActive = false;
    _rthPromptAlert = null;
    _lastWindMs = 0.0;
    _lastWindAt = null;
    _windHighSamples = 0;
    _windHighSinceMs = null;
    _wasConnected = true;
    _wasBraking = false;
  }

  FlightSafetyEvaluation evaluate({
    required DroneTelemetry telemetry,
    required FlightSettings settings,
    required SmartBatteryRthSnapshot battery,
    GeoZone? zoneContaining,
    double? signedDistanceToZone,
    GeoZone? nearestZone,
    double? signedDistanceToNearest,
    bool isBraking = false,
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    final alerts = <FlightAlert>[];

    void push(FlightAlert alert) {
      final cd = _cooldowns[alert.kind];
      final last = _lastEmit[alert.kind];
      if (cd != null && last != null && at.difference(last) < cd) return;
      _lastEmit[alert.kind] = at;
      alerts.add(alert);
    }

    final airborne = telemetry.isMotorsArmed ||
        telemetry.altitudeMeters > 0.4 ||
        telemetry.downwardSensorMeters > 0.4;

    // ------------------------- Zonas GEO -------------------------
    final zone = zoneContaining;
    final insideNow = zone != null;
    if (insideNow && !_insideZone) {
      _insideZone = true;
      _activeZone = zone;
      push(
        FlightAlert(
          id: 'geo_entry_${zone.id}',
          kind: FlightAlertKind.geofenceEntry,
          severity: zone.kind == GeoZoneKind.restricted
              ? FlightAlertSeverity.critical
              : FlightAlertSeverity.warning,
          title: 'Entrando em zona ${zone.kindLabel.toUpperCase()}',
          detail:
              '${zone.name} • ${zone.description ?? 'Área com restrição de voo.'} Afaste-se e reduza a altitude.',
          emittedAt: at,
        ),
      );
    } else if (!insideNow && _insideZone) {
      // Histerese na saída para não oscilar na borda.
      final edge = signedDistanceToNearest ?? 999.0;
      if (edge > _zoneExitHysteresisMeters) {
        _insideZone = false;
        final left = _activeZone;
        _activeZone = null;
        if (left != null) {
          push(
            FlightAlert(
              id: 'geo_exit_${left.id}',
              kind: FlightAlertKind.geofenceExit,
              severity: FlightAlertSeverity.info,
              title: 'Fora da zona restrita',
              detail: 'Você saiu de ${left.name}. Situação normalizada.',
              emittedAt: at,
            ),
          );
        }
      }
    } else if (insideNow) {
      _activeZone = zone;
    }

    final approachDist = signedDistanceToNearest ?? signedDistanceToZone;
    if (!insideNow &&
        approachDist != null &&
        approachDist > 0 &&
        approachDist <= _zoneApproachMeters) {
      final near = nearestZone;
      if (near != null &&
          (near.kind == GeoZoneKind.restricted ||
              near.kind == GeoZoneKind.altitudeLimit ||
              near.kind == GeoZoneKind.authorization)) {
        push(
          FlightAlert(
            id: 'geo_near_${near.id}',
            kind: FlightAlertKind.geofenceApproach,
            severity: FlightAlertSeverity.caution,
            title: 'Aproximando de zona restrita',
            detail:
                '${near.name} a ${approachDist.round()} m. ${near.maxAltitudeMeters != null ? 'Limite ${near.maxAltitudeMeters!.round()} m. ' : ''}Reduza a velocidade.',
            emittedAt: at,
          ),
        );
      }
    }

    // ------------------------- Vento -------------------------
    final wind = FlightSample.estimateWindSpeedMs(telemetry);
    final prevWind = _lastWindMs;
    final dWind = (wind - prevWind).abs();
    if (airborne) {
      // Vento forte exige rajada SUSTENTADA: a inclinação usada no cálculo vem
      // do IMU e um solavanco isolado (ou a própria correção do drone para
      // segurar a posição) inflava a conta e disparava "vento forte" sem vento.
      // Só avisamos se o vento estimado ficar alto por vários ciclos seguidos.
      if (wind >= _windStrongMs) {
        _windHighSamples++;
        if (_windHighSinceMs == null) {
          _windHighSinceMs = at.millisecondsSinceEpoch;
        }
      } else {
        _windHighSamples = 0;
        _windHighSinceMs = null;
      }
      final sustained =
          _windHighSamples >= _windSustainSamples && _windHighSinceMs != null;
      if (wind >= _windStrongMs && sustained) {
        // Pico isolado (1-3 ciclos) não avisa; só vira aviso se persistir.
        push(
          FlightAlert(
            id: 'wind_strong',
            kind: FlightAlertKind.windStrong,
            severity: wind >= _windStrongMs + 4
                ? FlightAlertSeverity.critical
                : FlightAlertSeverity.warning,
            title: 'Vento forte detectado',
            detail:
                'Estimado ${wind.toStringAsFixed(1)} m/s em altitude. Perfis N/S podem não vencer o vento: reduza a altura e aproxime-se.',
            emittedAt: at,
          ),
        );
      } else if (wind < _windStrongMs &&
          _lastWindAt != null &&
          at.difference(_lastWindAt!).inSeconds <= 12 &&
          dWind >= _windGustDeltaMs) {
        push(
          FlightAlert(
            id: 'wind_gust',
            kind: FlightAlertKind.windGust,
            severity: FlightAlertSeverity.caution,
            title: 'Rajada / variação brusca de vento',
            detail:
                'Vento mudou ${dWind.toStringAsFixed(1)} m/s em poucos segundos (agora ${wind.toStringAsFixed(1)} m/s). Segure o controle e evite manobras bruscas.',
            emittedAt: at,
          ),
        );
      }
    }
    _lastWindMs = wind;
    _lastWindAt = at;

    // --------------------- Bateria / RTH (SÓ PEDE, NÃO FAZ) ---------------------
    final rthAltitudeReached =
        telemetry.flightState == DroneFlightState.rthActive;
    if (airborne && !rthAltitudeReached) {
      if (battery.alertLevel == SmartBatteryAlertLevel.criticalAutoRth) {
        final alert = FlightAlert(
          id: 'rth_critical_${at.millisecondsSinceEpoch ~/ 25000}',
          kind: FlightAlertKind.rthCritical,
          severity: FlightAlertSeverity.critical,
          title: 'Bateria só dá para o retorno',
          detail:
              '${battery.currentBatteryPercent.toStringAsFixed(0)}% • ${battery.currentVoltage.toStringAsFixed(2)}V. Distância ${telemetry.distanceToHomeMeters.round()} m. Toque em ACIONAR RTH para voltar agora.',
          requiresConfirmation: true,
          actionLabel: 'Acionar RTH',
          emittedAt: at,
        );
        _rthPromptActive = true;
        _rthPromptAlert = alert;
        push(alert);
      } else if (battery.alertLevel == SmartBatteryAlertLevel.yellowWarning) {
        final alert = FlightAlert(
          id: 'rth_warn_${at.millisecondsSinceEpoch ~/ 30000}',
          kind: FlightAlertKind.rthBattery,
          severity: FlightAlertSeverity.warning,
          title: 'Hora de considerar o retorno',
          detail:
              'Precisa de ${battery.requiredRthBatteryPercent.toStringAsFixed(0)}% para voltar (${telemetry.distanceToHomeMeters.round()} m) e você tem ${battery.currentBatteryPercent.toStringAsFixed(0)}%. Pouco vento a favor? Toque em ACIONAR RTH.',
          requiresConfirmation: true,
          actionLabel: 'Acionar RTH',
          emittedAt: at,
        );
        _rthPromptActive = true;
        _rthPromptAlert = alert;
        push(alert);
      }
    } else if (!airborne || rthAltitudeReached) {
      clearRthPrompt();
    }

    // --------------------- Limites configurados ---------------------
    if (telemetry.altitudeMeters > settings.maxAltitudeMeters + 1.0) {
      push(
        FlightAlert(
          id: 'alt_limit',
          kind: FlightAlertKind.altitudeLimit,
          severity: FlightAlertSeverity.warning,
          title: 'Limite de altitude excedido',
          detail:
              '${telemetry.altitudeMeters.round()} m acima do limite de ${settings.maxAltitudeMeters.round()} m. Desça para continuar dentro das regras.',
          emittedAt: at,
        ),
      );
    }
    if (telemetry.distanceToHomeMeters > settings.maxDistanceMeters + 5.0) {
      push(
        FlightAlert(
          id: 'dist_limit',
          kind: FlightAlertKind.distanceLimit,
          severity: FlightAlertSeverity.warning,
          title: 'Limite de distância excedido',
          detail:
              '${telemetry.distanceToHomeMeters.round()} m do Home (limite ${settings.maxDistanceMeters.round()} m). Retorne antes de perder o sinal.',
          emittedAt: at,
        ),
      );
    }

    // --------------------- Link / GPS ---------------------
    if (_wasConnected && !telemetry.isConnected && airborne) {
      push(
        FlightAlert(
          id: 'link_loss',
          kind: FlightAlertKind.linkLoss,
          severity: FlightAlertSeverity.critical,
          title: 'Perda de sinal com o drone',
          detail:
              'Telemetria interrompida. Não entre em pânico: o L900 mantém a posição. Aproxime-se do drone e aguarde a reconexão.',
          emittedAt: at,
        ),
      );
    }
    _wasConnected = telemetry.isConnected;

    if (airborne &&
        telemetry.gpsModeEnabled &&
        telemetry.satellites < _lowSatellites) {
      push(
        FlightAlert(
          id: 'gps_weak',
          kind: FlightAlertKind.gpsWeak,
          severity: FlightAlertSeverity.caution,
          title: 'GPS fraco',
          detail:
              'Apenas ${telemetry.satellites} satélites. O RTH pode vir impreciso — suba para céu aberto.',
          emittedAt: at,
        ),
      );
    }

    // --------------------- Frenagem de obstáculo ---------------------
    if (isBraking && !_wasBraking) {
      push(
        FlightAlert(
          id: 'obstacle',
          kind: FlightAlertKind.obstacle,
          severity: FlightAlertSeverity.caution,
          title: 'Obstáculo próximo — drone freando',
          detail:
              'O rastreamento visual detectou aproximação rápida do alvo. O freio automático foi acionado.',
          emittedAt: at,
        ),
      );
    }
    _wasBraking = isBraking;

    double? edgeOut;
    if (approachDist != null) {
      edgeOut = math.max(-99999.0, approachDist);
    }

    return FlightSafetyEvaluation(
      newAlerts: alerts,
      insideRestrictedZone: _insideZone,
      activeZone: _activeZone,
      distanceToZoneEdgeMeters: edgeOut,
      estimatedWindMs: wind,
      rthPromptActive: _rthPromptActive,
    );
  }
}

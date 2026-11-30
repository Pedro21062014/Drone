import 'dart:math' as math;
import '../models/drone_telemetry.dart';
import '../models/flight_settings.dart';

enum SmartBatteryAlertLevel {
  normal,
  yellowWarning, // "No limite de alcance: recomenda-se iniciar RTH"
  criticalAutoRth, // Dispara contagem regressiva de 5s para Auto-RTH
}

class SmartBatteryRthSnapshot {
  final double currentBatteryPercent;
  final double currentVoltage;
  final double requiredRthBatteryPercent; // Porcentagem comprometida p/ retorno (barrinha amarela)
  final int estimatedReturnSeconds; // ETR em segundos
  final int estimatedTotalRemainingSeconds; // Autonomia total restante
  final SmartBatteryAlertLevel alertLevel;
  final String statusMessage;

  const SmartBatteryRthSnapshot({
    this.currentBatteryPercent = 100.0,
    this.currentVoltage = 8.40,
    this.requiredRthBatteryPercent = 15.0,
    this.estimatedReturnSeconds = 0,
    this.estimatedTotalRemainingSeconds = 1140,
    this.alertLevel = SmartBatteryAlertLevel.normal,
    this.statusMessage = '',
  });
}

/// Motor preditivo de Bateria × Distância × Altura (estilo DJI Fly).
///
/// NÃO olha apenas para uma porcentagem fixa: calcula continuamente a energia
/// necessária para o L900 subir até a altitude de RTH, percorrer a distância
/// horizontal `D` de volta ao ponto Home, descer com segurança e manter uma
/// reserva mínima contra vento e queda de tensão da bateria 2S (7.4V).
class SmartBatteryRTHManager {
  static const double _ascentSpeedMs = 2.5; // Velocidade média de subida no RTH
  static const double _descentSpeedMs = 1.6; // Velocidade controlada de descida
  static const double _windBufferSeconds = 45.0; // Reserva fixa contra vento
  static const double _critical2SVoltage = 7.00; // Limite sob carga p/ LiPo 2S (7.4V)

  double _smoothedDrainRate = 0.085; // % por segundo (média móvel exponencial)

  SmartBatteryRthSnapshot evaluate({
    required DroneTelemetry telemetry,
    required FlightSettings settings,
  }) {
    // 1. Atualiza taxa de consumo suavizada (EMA) quando em voo
    if (telemetry.isMotorsArmed && telemetry.drainRatePercentPerSec > 0.01) {
      _smoothedDrainRate =
          (_smoothedDrainRate * 0.85) + (telemetry.drainRatePercentPerSec * 0.15);
    }

    // 2. Tempo estimado de subida até a altitude segura de RTH (se H < RTH_Alt)
    final double climbMeters = math.max(
      0.0,
      settings.autoRthAltitudeMeters - telemetry.altitudeMeters,
    );
    final double climbTimeSec = climbMeters / _ascentSpeedMs;

    // 3. Tempo de trajeto horizontal de volta ao Home: D / V_retorno
    final double returnSpeed = math.max(3.0, settings.rthReturnSpeedMs);
    final double cruiseTimeSec = telemetry.distanceToHomeMeters / returnSpeed;

    // 4. Tempo de descida e pouso final: max(H, RTH_Alt) / V_descida
    final double totalDescentMeters = math.max(
      telemetry.altitudeMeters,
      settings.autoRthAltitudeMeters,
    );
    final double descentTimeSec =
        telemetry.isMotorsArmed ? (totalDescentMeters / _descentSpeedMs) : 0.0;

    // 5. ETR (Estimated Time to Return) incluindo margem contra vento
    final double etrSecondsRaw =
        climbTimeSec + cruiseTimeSec + descentTimeSec + _windBufferSeconds;
    final int etrSeconds = etrSecondsRaw.round().clamp(0, 1200);

    // 6. Converte ETR para % de bateria necessária:
    //    Bateria_Necessaria_RTH = (ETR * taxa_consumo) + margem_seguranca_configurada
    final double flightEnergyPercent = etrSecondsRaw * _smoothedDrainRate;

    // Fator de compensação de queda de tensão (voltage sag) para LiPo 2S 7.4V
    final double voltageSagPenalty =
        telemetry.batteryVoltage < 7.35 ? 3.5 : 0.0;

    final double requiredRthPercent = (flightEnergyPercent +
            settings.rthSafetyMarginPercent +
            voltageSagPenalty)
        .clamp(settings.criticalBatteryPercent, 95.0);

    // 7. Tempo total restante estimado até pouso forçado
    final int totalRemainingSec = _smoothedDrainRate > 0.01
        ? (telemetry.batteryPercent / _smoothedDrainRate).round().clamp(0, 1800)
        : telemetry.estimatedRemainingFlightSec;

    // 8. Avaliação dos gatilhos (Alerta Amarelo vs Auto-RTH Crítico)
    SmartBatteryAlertLevel alertLevel = SmartBatteryAlertLevel.normal;
    String message = '';

    final bool isVoltageCritical =
        telemetry.isMotorsArmed && telemetry.batteryVoltage <= _critical2SVoltage;

    if (telemetry.isMotorsArmed &&
        (telemetry.batteryPercent <= requiredRthPercent ||
            telemetry.batteryPercent <= settings.criticalBatteryPercent ||
            isVoltageCritical)) {
      alertLevel = SmartBatteryAlertLevel.criticalAutoRth;
      message =
          'Bateria crítica (${telemetry.batteryPercent.toStringAsFixed(0)}% / ${telemetry.batteryVoltage.toStringAsFixed(2)}V): Auto-RTH iminente!';
    } else if (telemetry.isMotorsArmed &&
        telemetry.batteryPercent <= requiredRthPercent + 8.0) {
      alertLevel = SmartBatteryAlertLevel.yellowWarning;
      message = 'No limite de alcance: recomenda-se iniciar RTH';
    }

    return SmartBatteryRthSnapshot(
      currentBatteryPercent: telemetry.batteryPercent,
      currentVoltage: telemetry.batteryVoltage,
      requiredRthBatteryPercent: requiredRthPercent,
      estimatedReturnSeconds: etrSeconds,
      estimatedTotalRemainingSeconds: totalRemainingSec,
      alertLevel: alertLevel,
      statusMessage: message,
    );
  }
}

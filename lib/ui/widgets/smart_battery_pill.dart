import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/managers/smart_battery_rth_manager.dart';
import '../../core/theme/dji_theme.dart';

/// Indicador numérico de bateria na barra superior direita do DJI Fly:
/// Círculo fino verde com a porcentagem dentro + autonomia estimada (ex: (83) 36'52").
class SmartBatteryPill extends StatelessWidget {
  final SmartBatteryRthSnapshot snapshot;
  final VoidCallback? onTap;

  const SmartBatteryPill({
    super.key,
    required this.snapshot,
    this.onTap,
  });

  String _formatMinSec(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return "$m'$s\"";
  }

  @override
  Widget build(BuildContext context) {
    final pct = snapshot.currentBatteryPercent.clamp(0.0, 100.0);
    final reqPct = snapshot.requiredRthBatteryPercent.clamp(0.0, 100.0);

    Color accent = DjiTheme.djiGreen;
    if (snapshot.alertLevel == SmartBatteryAlertLevel.yellowWarning) {
      accent = DjiTheme.djiYellow;
    } else if (snapshot.alertLevel == SmartBatteryAlertLevel.criticalAutoRth) {
      accent = DjiTheme.djiRed;
    }

    return GestureDetector(
      onTap: onTap ??
          () {
            final remMin = (snapshot.estimatedTotalRemainingSeconds / 60).ceil();
            final retMin = (snapshot.estimatedReturnSeconds / 60).ceil();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: const Color(0xE6101218),
                duration: const Duration(seconds: 3),
                content: Text(
                  'Restante: $remMin min | Retorno (RTH) exige: $retMin min / ${reqPct.toStringAsFixed(0)}% • ${snapshot.currentVoltage.toStringAsFixed(2)}V (2S)',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            );
          },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Círculo estilo DJI Fly com o número da bateria dentro
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: accent.withValues(alpha: 0.16),
              border: Border.all(color: accent, width: 1.6),
            ),
            alignment: Alignment.center,
            child: Text(
              pct.toStringAsFixed(0),
              style: TextStyle(
                color: accent,
                fontSize: 10,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            _formatMinSec(snapshot.estimatedTotalRemainingSeconds),
            style: TextStyle(
              color: accent,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              shadows: const [Shadow(blurRadius: 4, color: Colors.black)],
            ),
          ),
          const SizedBox(width: 4),
          Text(
            '${snapshot.currentVoltage.toStringAsFixed(1)}V',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 10,
              fontWeight: FontWeight.w500,
              shadows: [Shadow(blurRadius: 4, color: Colors.black)],
            ),
          ),
        ],
      ),
    );
  }
}

/// Linha fina horizontal estilo DJI Fly posicionada logo abaixo da barra superior:
/// - Verde: bateria livre para voar
/// - Amarelo + marcador [H]: porcentagem comprometida para retornar ao Home (RTH)
/// - Vermelho: reserva crítica de pouso forçado (20%)
class DjiTopBatteryBar extends StatelessWidget {
  final SmartBatteryRthSnapshot snapshot;

  const DjiTopBatteryBar({super.key, required this.snapshot});

  @override
  Widget build(BuildContext context) {
    final batt = (snapshot.currentBatteryPercent / 100.0).clamp(0.0, 1.0);
    final rth = math.max(0.24, (snapshot.requiredRthBatteryPercent / 100.0)).clamp(0.0, 1.0);
    const crit = 0.10;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final hPos = (w * math.min(batt, rth)).clamp(10.0, w - 10.0);

        return SizedBox(
          height: 14,
          width: w,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              // Trilho de fundo translúcido
              Container(
                height: 3,
                width: w,
                color: Colors.white12,
              ),
              // Carga atual (Verde)
              Container(
                height: 3,
                width: w * batt,
                color: DjiTheme.djiGreen,
              ),
              // Trecho comprometido com RTH (Barrinha Amarela)
              Container(
                height: 3.5,
                width: w * math.min(batt, rth),
                color: DjiTheme.djiYellow,
              ),
              // Trecho crítico de pouso forçado (Vermelho)
              Container(
                height: 3.5,
                width: w * math.min(batt, crit),
                color: DjiTheme.djiRed,
              ),
              // Marcador amarelo "H" exatamente no ponto onde o Auto-RTH dispara
              Positioned(
                left: hPos - 7,
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: DjiTheme.djiYellow,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black, width: 1),
                    boxShadow: const [
                      BoxShadow(color: Colors.black54, blurRadius: 3),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: const Text(
                    'H',
                    style: TextStyle(
                      color: Colors.black,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

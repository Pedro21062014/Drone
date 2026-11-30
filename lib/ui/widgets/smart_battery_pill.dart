import 'package:flutter/material.dart';
import '../../core/managers/smart_battery_rth_manager.dart';
import '../../core/theme/dji_theme.dart';

/// Barra de Bateria inteligente estilo DJI Fly com marcador amarelo indicando
/// quanto da bateria já está comprometido com o retorno seguro (RTH).
class SmartBatteryPill extends StatelessWidget {
  final SmartBatteryRthSnapshot snapshot;
  final VoidCallback? onTap;

  const SmartBatteryPill({
    super.key,
    required this.snapshot,
    this.onTap,
  });

  String _formatMinutesSeconds(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return "$m'$s\"";
  }

  @override
  Widget build(BuildContext context) {
    final battPct = snapshot.currentBatteryPercent.clamp(0.0, 100.0);
    final reqPct = snapshot.requiredRthBatteryPercent.clamp(0.0, 100.0);

    Color mainColor = DjiTheme.djiGreen;
    if (snapshot.alertLevel == SmartBatteryAlertLevel.yellowWarning) {
      mainColor = DjiTheme.djiYellow;
    } else if (snapshot.alertLevel == SmartBatteryAlertLevel.criticalAutoRth) {
      mainColor = DjiTheme.djiRed;
    }

    return GestureDetector(
      onTap: onTap ??
          () {
            final remMin = (snapshot.estimatedTotalRemainingSeconds / 60).ceil();
            final retMin = (snapshot.estimatedReturnSeconds / 60).ceil();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: DjiTheme.hudGlassStrong,
                duration: const Duration(seconds: 3),
                content: Text(
                  'Restante: $remMin min | Retorno exige: $retMin min / ${reqPct.toStringAsFixed(0)}% (${snapshot.currentVoltage.toStringAsFixed(2)}V 2S)',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            );
          },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: DjiTheme.hudGlass,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: snapshot.alertLevel == SmartBatteryAlertLevel.normal
                ? DjiTheme.borderSubtle
                : mainColor,
            width: 1.2,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: mainColor.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: mainColor, width: 1.3),
                  ),
                  child: Text(
                    '${battPct.toStringAsFixed(0)}%',
                    style: TextStyle(
                      color: mainColor,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '${snapshot.currentVoltage.toStringAsFixed(1)}V',
                  style: const TextStyle(
                    color: DjiTheme.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  _formatMinutesSeconds(snapshot.estimatedTotalRemainingSeconds),
                  style: TextStyle(
                    color: mainColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            // Barrinha horizontal estilo DJI: Verde = disponível, Amarela = reservada p/ RTH
            SizedBox(
              width: 148,
              height: 6,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Stack(
                  children: [
                    Container(color: Colors.white12),
                    // Carga atual total
                    FractionallySizedBox(
                      widthFactor: (battPct / 100.0).clamp(0.0, 1.0),
                      child: Container(color: mainColor),
                    ),
                    // Parcela comprometida com o retorno seguro (barrinha amarela)
                    FractionallySizedBox(
                      widthFactor:
                          (mathMin(battPct, reqPct) / 100.0).clamp(0.0, 1.0),
                      child: Container(
                        decoration: const BoxDecoration(
                          color: DjiTheme.djiYellow,
                          border: Border(
                            right: BorderSide(color: Colors.white, width: 2),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  double mathMin(double a, double b) => a < b ? a : b;
}

import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/managers/smart_battery_rth_manager.dart';
import '../../core/theme/dji_theme.dart';

/// Indicador de bateria idêntico ao DJI Fly (Pág. 4 do PDF):
/// Arco circular fino de progresso com a porcentagem dentro + tempo restante em verde.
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

    Color accent = const Color(0xFF2EE06E);
    if (snapshot.alertLevel == SmartBatteryAlertLevel.yellowWarning) {
      accent = const Color(0xFFFFCA28);
    } else if (snapshot.alertLevel == SmartBatteryAlertLevel.criticalAutoRth) {
      accent = const Color(0xFFFF3B30);
    }

    return GestureDetector(
      onTap: onTap ??
          () {
            final remMin = (snapshot.estimatedTotalRemainingSeconds / 60).ceil();
            final retMin = (snapshot.estimatedReturnSeconds / 60).ceil();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: const Color(0xEB10131A),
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
          // Anel circular estilo DJI Fly (arco proporcional à carga + número limpo)
          SizedBox(
            width: 26,
            height: 26,
            child: CustomPaint(
              painter: _DjiBatteryRingPainter(
                progress: pct / 100.0,
                color: accent,
              ),
              child: Center(
                child: Text(
                  pct.toStringAsFixed(0),
                  style: TextStyle(
                    color: accent,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            _formatMinSec(snapshot.estimatedTotalRemainingSeconds),
            style: TextStyle(
              color: accent,
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.2,
              shadows: const [Shadow(blurRadius: 4, color: Colors.black87)],
            ),
          ),
          const SizedBox(width: 5),
          Text(
            '${snapshot.currentVoltage.toStringAsFixed(1)}V',
            style: const TextStyle(
              color: Colors.white60,
              fontSize: 10,
              fontWeight: FontWeight.w400,
              shadows: [Shadow(blurRadius: 4, color: Colors.black87)],
            ),
          ),
        ],
      ),
    );
  }
}

class _DjiBatteryRingPainter extends CustomPainter {
  final double progress;
  final Color color;

  _DjiBatteryRingPainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 1.5;

    // Fundo sutil do círculo
    canvas.drawCircle(
      center,
      radius,
      Paint()..color = Colors.black.withValues(alpha: 0.35),
    );

    // Trilho cinza fino
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = Colors.white24
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );

    // Arco de carga colorido
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * progress.clamp(0.0, 1.0),
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.9
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _DjiBatteryRingPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}

/// Barrinha horizontal inteligente de bateria estilo DJI:
/// - Linha ultra-fina contínua logo abaixo da barra superior
/// - Trecho vermelho (pouso forçado 10%) + bolinha vermelha
/// - Trecho amarelo brilhante (energia necessária para voltar ao Home) + selo [H] amarelo
/// - Trecho verde (autonomia livre) + ponto branco brilhante na carga atual
class DjiTopBatteryBar extends StatelessWidget {
  final SmartBatteryRthSnapshot snapshot;

  const DjiTopBatteryBar({super.key, required this.snapshot});

  @override
  Widget build(BuildContext context) {
    final batt = (snapshot.currentBatteryPercent / 100.0).clamp(0.0, 1.0);
    final rth =
        math.max(0.24, (snapshot.requiredRthBatteryPercent / 100.0)).clamp(0.0, 1.0);
    const crit = 0.10;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final battX = (w * batt).clamp(6.0, w - 6.0);
        final rthX = (w * math.min(batt, rth)).clamp(14.0, w - 14.0);
        final critX = (w * math.min(batt, crit)).clamp(4.0, w - 4.0);

        return SizedBox(
          height: 16,
          width: w,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              // Trilho cinza ultra-fino (100%)
              Container(
                height: 2,
                width: w,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
              // Trecho Verde (autonomia livre de voo)
              Container(
                height: 2.5,
                width: battX,
                decoration: BoxDecoration(
                  color: const Color(0xFF2EE06E),
                  borderRadius: BorderRadius.circular(2),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF2EE06E).withValues(alpha: 0.45),
                      blurRadius: 4,
                    ),
                  ],
                ),
              ),
              // Trecho Amarelo (energia comprometida para voltar ao Home - RTH)
              Container(
                height: 2.8,
                width: rthX,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFCA28),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // Trecho Vermelho (reserva crítica de pouso forçado)
              Container(
                height: 2.8,
                width: critX,
                decoration: BoxDecoration(
                  color: const Color(0xFFFF3B30),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // Ponto vermelho no limite crítico
              Positioned(
                left: critX - 3,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFF3B30),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              // Selo amarelo [H] no ponto exato onde dispara o Auto-RTH
              Positioned(
                left: rthX - 7.5,
                child: Container(
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFCA28),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black87, width: 1.2),
                    boxShadow: const [
                      BoxShadow(color: Colors.black54, blurRadius: 4),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: const Text(
                    'H',
                    style: TextStyle(
                      color: Colors.black,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w900,
                      height: 1.0,
                    ),
                  ),
                ),
              ),
              // Ponto branco brilhante marcando a carga atual exata (estilo DJI)
              Positioned(
                left: battX - 4,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: snapshot.alertLevel ==
                              SmartBatteryAlertLevel.normal
                          ? const Color(0xFF2EE06E)
                          : DjiTheme.djiYellow,
                      width: 1.5,
                    ),
                    boxShadow: const [
                      BoxShadow(color: Colors.black54, blurRadius: 3),
                    ],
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

import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/theme/dji_theme.dart';

/// Exibe o feed real UDP (MJPEG/H.264) quando conectado ao L900 físico, ou
/// um feed sintético fluido em 60fps no Modo Simulador com horizonte artificial,
/// terreno, zoom digital, grade dos terços, máscara 9:16 e caixa FocusTrack.
class DroneCameraFeed extends StatefulWidget {
  final DroneTelemetry telemetry;
  final FlightSettings settings;
  final Uint8List? liveFrame;
  final bool isSimulated;
  final bool visualFollowActive;

  const DroneCameraFeed({
    super.key,
    required this.telemetry,
    required this.settings,
    required this.liveFrame,
    required this.isSimulated,
    required this.visualFollowActive,
  });

  @override
  State<DroneCameraFeed> createState() => _DroneCameraFeedState();
}

class _DroneCameraFeedState extends State<DroneCameraFeed>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  Offset _focusBoxOffset = const Offset(0.5, 0.48);

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 20),
    )..repeat();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final zoom = widget.settings.digitalZoom;

    return GestureDetector(
      onTapDown: widget.visualFollowActive
          ? (details) {
              final size = MediaQuery.of(context).size;
              setState(() {
                _focusBoxOffset = Offset(
                  (details.localPosition.dx / size.width).clamp(0.15, 0.85),
                  (details.localPosition.dy / size.height).clamp(0.2, 0.8),
                );
              });
            }
          : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Feed de vídeo (real UDP ou simulado)
          Transform.scale(
            scale: zoom,
            child: widget.liveFrame != null && !widget.isSimulated
                ? Image.memory(
                    widget.liveFrame!,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  )
                : AnimatedBuilder(
                    animation: _anim,
                    builder: (_, __) => CustomPaint(
                      painter: _SimulatedAerialPainter(
                        telemetry: widget.telemetry,
                        ev: widget.settings.evCompensation,
                        tick: _anim.value,
                      ),
                    ),
                  ),
          ),

          // 2. Grade dos terços + diagonais (se ativada em Camera)
          if (widget.settings.showGridlines)
            IgnorePointer(
              child: CustomPaint(painter: _GridOverlayPainter()),
            ),

          // 3. Máscara vertical 9:16 para redes sociais
          if (widget.settings.showVerticalMask916)
            IgnorePointer(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 9 / 16,
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: Colors.white54,
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // 4. Caixa verde de rastreamento Visual Follow / FocusTrack
          if (widget.visualFollowActive)
            LayoutBuilder(
              builder: (context, constraints) {
                return Positioned(
                  left: constraints.maxWidth * _focusBoxOffset.dx - 45,
                  top: constraints.maxHeight * _focusBoxOffset.dy - 45,
                  child: Container(
                    width: 90,
                    height: 90,
                    decoration: BoxDecoration(
                      border: Border.all(color: DjiTheme.djiGreen, width: 2.2),
                      borderRadius: BorderRadius.circular(6),
                      color: DjiTheme.djiGreen.withValues(alpha: 0.12),
                    ),
                    child: const Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: EdgeInsets.all(4),
                        child: Text(
                          'ALVO [•]',
                          style: TextStyle(
                            color: DjiTheme.djiGreen,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),

          // 5. Selo discreto indicando modo simulador
          if (widget.isSimulated)
            Positioned(
              top: 56,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'MODO SIMULADOR L900 • FEED SINTÉTICO',
                    style: TextStyle(
                      color: Colors.white60,
                      fontSize: 10,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SimulatedAerialPainter extends CustomPainter {
  final DroneTelemetry telemetry;
  final double ev;
  final double tick;

  _SimulatedAerialPainter({
    required this.telemetry,
    required this.ev,
    required this.tick,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final evFactor = (1.0 + ev * 0.15).clamp(0.5, 1.5);
    final horizonY = size.height * (0.44 + (telemetry.gimbalTiltDeg / 180.0)) +
        (telemetry.pitchDeg * 2.5);

    canvas.save();
    canvas.translate(size.width / 2, horizonY);
    canvas.rotate(-telemetry.rollDeg * math.pi / 180.0);

    // Céu
    final skyRect = Rect.fromLTRB(
      -size.width,
      -size.height * 2,
      size.width,
      0,
    );
    final skyPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.lerp(const Color(0xFF0A2444), Colors.lightBlueAccent,
              (evFactor - 0.5).clamp(0.0, 0.5))!,
          const Color(0xFF4A85B5),
        ],
      ).createShader(skyRect);
    canvas.drawRect(skyRect, skyPaint);

    // Terreno
    final groundRect = Rect.fromLTRB(
      -size.width,
      0,
      size.width,
      size.height * 2,
    );
    final groundPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF28432E), Color(0xFF142218)],
      ).createShader(groundRect);
    canvas.drawRect(groundRect, groundPaint);

    // Linhas de perspectiva do terreno para sensação de movimento/altura
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.10)
      ..strokeWidth = 1.0;
    final scroll = ((telemetry.distanceToHomeMeters * 3) + tick * 200) % 40;
    for (int i = 1; i <= 10; i++) {
      final y = math.pow(i, 1.65) * 6.0 + (scroll * 0.4);
      canvas.drawLine(Offset(-size.width, y), Offset(size.width, y), gridPaint);
    }
    final yawShift = (telemetry.yawDeg % 45) * 6;
    for (int i = -8; i <= 8; i++) {
      final topX = i * 35.0 - yawShift;
      final botX = i * 160.0 - yawShift * 2;
      canvas.drawLine(
        Offset(topX, 0),
        Offset(botX, size.height),
        gridPaint,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SimulatedAerialPainter oldDelegate) => true;
}

class _GridOverlayPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..strokeWidth = 0.8;
    // Terços verticais e horizontais
    canvas.drawLine(
        Offset(size.width / 3, 0), Offset(size.width / 3, size.height), p);
    canvas.drawLine(Offset(2 * size.width / 3, 0),
        Offset(2 * size.width / 3, size.height), p);
    canvas.drawLine(
        Offset(0, size.height / 3), Offset(size.width, size.height / 3), p);
    canvas.drawLine(Offset(0, 2 * size.height / 3),
        Offset(size.width, 2 * size.height / 3), p);
    // Diagonais
    final diag = Paint()
      ..color = Colors.white.withValues(alpha: 0.12)
      ..strokeWidth = 0.7;
    canvas.drawLine(Offset.zero, Offset(size.width, size.height), diag);
    canvas.drawLine(Offset(size.width, 0), Offset(0, size.height), diag);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/theme/dji_theme.dart';

/// Feed da câmera em tela cheia:
/// - Quando conectado ao L900 real: exibe os frames recebidos via UDP/TCP.
/// - No Modo Simulador: exibe uma paisagem aérea 4K realista que responde ao
///   Roll, Pitch, Zoom digital e compensação de exposição (EV) do drone.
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

class _DroneCameraFeedState extends State<DroneCameraFeed> {
  Offset _focusBoxOffset = const Offset(0.5, 0.48);

  @override
  Widget build(BuildContext context) {
    final zoom = widget.settings.digitalZoom;
    final ev = widget.settings.evCompensation;
    final rollRad = -widget.telemetry.rollDeg * math.pi / 180.0 * 0.35;
    final pitchOffsetY = (widget.telemetry.pitchDeg * 1.4).clamp(-35.0, 35.0);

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
          // 1. Feed de vídeo real ou cena aérea fotorrealista do simulador
          ClipRect(
            child: Transform.translate(
              offset: Offset(0, pitchOffsetY),
              child: Transform.rotate(
                angle: widget.isSimulated ? rollRad : 0.0,
                child: Transform.scale(
                  scale: widget.isSimulated ? (zoom * 1.08) : zoom,
                  child: widget.liveFrame != null && !widget.isSimulated
                      ? Image.memory(
                          widget.liveFrame!,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        )
                      : Image.asset(
                          'assets/images/sim_aerial_scene.jpg',
                          fit: BoxFit.cover,
                        ),
                ),
              ),
            ),
          ),

          // Ajuste visual de exposição (EV) em tempo real
          if (ev.abs() > 0.05)
            IgnorePointer(
              child: Container(
                color: ev > 0
                    ? Colors.white.withValues(alpha: (ev * 0.14).clamp(0.0, 0.3))
                    : Colors.black
                        .withValues(alpha: (-ev * 0.22).clamp(0.0, 0.45)),
              ),
            ),

          // 2. Grade dos terços + diagonais finíssimas (Pág. 4 do PDF)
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
                      border: Border.all(color: Colors.white54, width: 1.2),
                    ),
                  ),
                ),
              ),
            ),

          // 4. Caixa verde FocusTrack / Visual Follow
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
                      border: Border.all(color: DjiTheme.djiGreen, width: 2.0),
                      borderRadius: BorderRadius.circular(4),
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
        ],
      ),
    );
  }
}

class _GridOverlayPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: 0.24)
      ..strokeWidth = 0.7;
    canvas.drawLine(
        Offset(size.width / 3, 0), Offset(size.width / 3, size.height), p);
    canvas.drawLine(Offset(2 * size.width / 3, 0),
        Offset(2 * size.width / 3, size.height), p);
    canvas.drawLine(
        Offset(0, size.height / 3), Offset(size.width, size.height / 3), p);
    canvas.drawLine(Offset(0, 2 * size.height / 3),
        Offset(size.width, 2 * size.height / 3), p);
    final diag = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..strokeWidth = 0.6;
    canvas.drawLine(Offset.zero, Offset(size.width, size.height), diag);
    canvas.drawLine(Offset(size.width, 0), Offset(0, size.height), diag);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

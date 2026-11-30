import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/theme/dji_theme.dart';

/// Feed da câmera em tela cheia:
/// - Quando conectado ao L900 real: exibe os frames decodificados em tempo real ou
///   o estado honesto de busca/negociação da câmera (sem mascarar com imagem de simulador).
/// - No Modo Simulador: exibe a paisagem aérea fotorrealista respondendo ao Roll, Pitch, Zoom e EV.
class DroneCameraFeed extends StatefulWidget {
  final DroneTelemetry telemetry;
  final FlightSettings settings;
  final Uint8List? liveFrame;
  final bool isSimulated;
  final bool visualFollowActive;
  final String cameraStatusText;
  final int videoPacketsReceived;
  final VoidCallback? onRetryCamera;

  const DroneCameraFeed({
    super.key,
    required this.telemetry,
    required this.settings,
    required this.liveFrame,
    required this.isSimulated,
    required this.visualFollowActive,
    this.cameraStatusText = 'Buscando stream de vídeo...',
    this.videoPacketsReceived = 0,
    this.onRetryCamera,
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
          // 1. Feed de vídeo real ou cena aérea do simulador
          ClipRect(
            child: Transform.translate(
              offset: Offset(0, widget.isSimulated ? pitchOffsetY : 0.0),
              child: Transform.rotate(
                angle: widget.isSimulated ? rollRad : 0.0,
                child: Transform.scale(
                  scale: widget.isSimulated ? (zoom * 1.08) : zoom,
                  child: widget.isSimulated
                      ? Image.asset(
                          'assets/images/sim_aerial_scene.jpg',
                          fit: BoxFit.cover,
                        )
                      : (widget.liveFrame != null
                          ? Image.memory(
                              widget.liveFrame!,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) =>
                                  _buildWaitingCameraView(),
                            )
                          : _buildWaitingCameraView()),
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

          // 2. Grade dos terços + diagonais finíssimas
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

  Widget _buildWaitingCameraView() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 220 || constraints.maxHeight < 140;
        return Container(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment.center,
              radius: 1.1,
              colors: [Color(0xFF141923), Color(0xFF07090D)],
            ),
          ),
          child: Center(
            child: compact
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: DjiTheme.primaryBlue,
                        ),
                      ),
                      SizedBox(height: 6),
                      Text(
                        'Sem vídeo',
                        style: TextStyle(color: Colors.white70, fontSize: 10),
                      ),
                    ],
                  )
                : Container(
                    constraints: const BoxConstraints(maxWidth: 340),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 14),
                    decoration: BoxDecoration(
                      color: const Color(0x9910131A),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: DjiTheme.primaryBlue,
                          ),
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'Aguardando vídeo do L900',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.cameraStatusText,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 11.5),
                        ),
                        if (widget.videoPacketsReceived > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Pacotes de vídeo recebidos: ${widget.videoPacketsReceived}',
                            style: const TextStyle(
                                color: DjiTheme.djiYellow, fontSize: 10.5),
                          ),
                        ],
                        if (widget.onRetryCamera != null) ...[
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: const BorderSide(color: Colors.white24),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 6),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: widget.onRetryCamera,
                            icon: const Icon(Icons.refresh, size: 15),
                            label: const Text(
                              'Reconectar câmera',
                              style: TextStyle(fontSize: 11.5),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        );
      },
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

import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/managers/visual_body_tracker.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/models/flight_settings.dart';
import '../../core/theme/dji_theme.dart';

/// Feed da câmera em tela cheia:
/// - Quando conectado ao L900 real: exibe os frames decodificados em tempo real ou
///   o estado honesto de busca/negociação da câmera (sem mascarar com imagem de simulador).
/// - No Modo Simulador: exibe a paisagem aérea fotorrealista respondendo ao Roll, Pitch, Zoom e EV.
/// - Detecção de corpos humanos: contornos verdes em cada corpo detectado; toque longo
///   trava o alvo selecionado em vermelho para Follow Me em linha reta ou Órbita.
class DroneCameraFeed extends StatefulWidget {
  final DroneTelemetry telemetry;
  final FlightSettings settings;
  final Uint8List? liveFrame;
  final bool isSimulated;
  final bool visualFollowActive;
  final bool bodyDetectionEnabled;
  final List<DetectedBody> detectedBodies;
  final int? lockedBodyId;
  final bool visualTrackingRunning;
  final bool isBraking;
  final ValueChanged<Offset>? onLongPressLockBody;
  final VoidCallback? onTapUnlockBody;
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
    this.bodyDetectionEnabled = false,
    this.detectedBodies = const [],
    this.lockedBodyId,
    this.visualTrackingRunning = false,
    this.isBraking = false,
    this.onLongPressLockBody,
    this.onTapUnlockBody,
    this.cameraStatusText = 'Buscando stream de vídeo...',
    this.videoPacketsReceived = 0,
    this.onRetryCamera,
  });

  @override
  State<DroneCameraFeed> createState() => _DroneCameraFeedState();
}

class _DroneCameraFeedState extends State<DroneCameraFeed> {
  @override
  Widget build(BuildContext context) {
    final zoom = widget.settings.digitalZoom;
    final ev = widget.settings.evCompensation;
    final rollRad = -widget.telemetry.rollDeg * math.pi / 180.0 * 0.35;
    final pitchOffsetY = (widget.telemetry.pitchDeg * 1.4).clamp(-35.0, 35.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth > 0 ? constraints.maxWidth : 1.0;
        final h = constraints.maxHeight > 0 ? constraints.maxHeight : 1.0;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPressStart: widget.bodyDetectionEnabled
              ? (details) {
                  HapticFeedback.mediumImpact();
                  final norm = Offset(
                    (details.localPosition.dx / w).clamp(0.0, 1.0),
                    (details.localPosition.dy / h).clamp(0.0, 1.0),
                  );
                  widget.onLongPressLockBody?.call(norm);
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
                        ? Colors.white
                            .withValues(alpha: (ev * 0.14).clamp(0.0, 0.3))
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
                          border:
                              Border.all(color: Colors.white54, width: 1.2),
                        ),
                      ),
                    ),
                  ),
                ),

              // 4. Corpos humanos detectados (verde = detectado, vermelho = travado por pressão longa)
              if (widget.bodyDetectionEnabled &&
                  widget.detectedBodies.isNotEmpty)
                IgnorePointer(
                  child: CustomPaint(
                    painter: _DetectedBodiesPainter(
                      bodies: widget.detectedBodies,
                      lockedBodyId: widget.lockedBodyId,
                      drawSimulatedSilhouettes: widget.isSimulated,
                      isTracking: widget.visualTrackingRunning,
                      isBraking: widget.isBraking,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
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

class _DetectedBodiesPainter extends CustomPainter {
  final List<DetectedBody> bodies;
  final int? lockedBodyId;
  final bool drawSimulatedSilhouettes;
  final bool isTracking;
  final bool isBraking;

  const _DetectedBodiesPainter({
    required this.bodies,
    required this.lockedBodyId,
    required this.drawSimulatedSilhouettes,
    required this.isTracking,
    required this.isBraking,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Se houver 2+ corpos verdes detectados, desenha linha guia verde suave conectando os centros
    if (bodies.length >= 2) {
      final linkPaint = Paint()
        ..color = DjiTheme.djiGreen.withValues(alpha: 0.45)
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke;
      for (int i = 0; i < bodies.length - 1; i++) {
        final a = Offset(
          bodies[i].centerX * size.width,
          bodies[i].centerY * size.height,
        );
        final b = Offset(
          bodies[i + 1].centerX * size.width,
          bodies[i + 1].centerY * size.height,
        );
        canvas.drawLine(a, b, linkPaint);
      }
    }

    for (final body in bodies) {
      final isLocked = body.id == lockedBodyId;
      final color = isLocked ? DjiTheme.djiRed : DjiTheme.djiGreen;

      final rect = Rect.fromLTWH(
        body.normalizedRect.left * size.width,
        body.normalizedRect.top * size.height,
        body.normalizedRect.width * size.width,
        body.normalizedRect.height * size.height,
      );

      // No modo simulador, desenha silhueta nítida (pessoa ou carro) dentro do quadro
      if (drawSimulatedSilhouettes) {
        if (body.category == TrackTargetCategory.car) {
          _drawCarSilhouette(canvas, rect, isLocked);
        } else {
          _drawHumanSilhouette(canvas, rect, isLocked);
        }
      }

      // Preenchimento translúcido
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        Paint()..color = color.withValues(alpha: isLocked ? 0.14 : 0.08),
      );

      // Linha contínua ao redor do alvo (verde se livre, vermelha se travado)
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        Paint()
          ..color = color
          ..strokeWidth = isLocked ? 2.6 : 1.9
          ..style = PaintingStyle.stroke,
      );

      // Retículo de reconhecimento facial quando o rosto está identificado dentro do corpo
      if (body.category == TrackTargetCategory.person &&
          body.hasFace &&
          body.faceRect != null) {
        final fr = Rect.fromLTWH(
          body.faceRect!.left * size.width,
          body.faceRect!.top * size.height,
          body.faceRect!.width * size.width,
          body.faceRect!.height * size.height,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(fr, const Radius.circular(3)),
          Paint()
            ..color = color.withValues(alpha: 0.90)
            ..strokeWidth = 1.4
            ..style = PaintingStyle.stroke,
        );
      }

      // Cantoneiras reforçadas estilo visão computacional
      final corner = math.min(rect.width, rect.height) * 0.22;
      final cornerPaint = Paint()
        ..color = color
        ..strokeWidth = isLocked ? 3.5 : 2.6
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;

      // Top-left
      canvas.drawLine(rect.topLeft, rect.topLeft + Offset(corner, 0), cornerPaint);
      canvas.drawLine(rect.topLeft, rect.topLeft + Offset(0, corner), cornerPaint);
      // Top-right
      canvas.drawLine(
          rect.topRight, rect.topRight + Offset(-corner, 0), cornerPaint);
      canvas.drawLine(
          rect.topRight, rect.topRight + Offset(0, corner), cornerPaint);
      // Bottom-left
      canvas.drawLine(
          rect.bottomLeft, rect.bottomLeft + Offset(corner, 0), cornerPaint);
      canvas.drawLine(
          rect.bottomLeft, rect.bottomLeft + Offset(0, -corner), cornerPaint);
      // Bottom-right
      canvas.drawLine(
          rect.bottomRight, rect.bottomRight + Offset(-corner, 0), cornerPaint);
      canvas.drawLine(
          rect.bottomRight, rect.bottomRight + Offset(0, -corner), cornerPaint);

      // Mira central quando travado
      if (isLocked) {
        final c = rect.center;
        final crossPaint = Paint()
          ..color = color.withValues(alpha: 0.9)
          ..strokeWidth = 1.6;
        canvas.drawLine(c + const Offset(-8, 0), c + const Offset(8, 0), crossPaint);
        canvas.drawLine(c + const Offset(0, -8), c + const Offset(0, 8), crossPaint);
      }

      // Etiqueta superior
      final isCar = body.category == TrackTargetCategory.car;
      final prefix = isCar ? 'CARRO' : 'PESSOA';
      final faceTag = (!isCar && body.hasFace) ? ' • ROSTO' : '';
      final labelText = isLocked
          ? (isBraking
              ? 'FREANDO • ${body.estimatedDistanceMeters.toStringAsFixed(1)}m'
              : (isTracking
                  ? 'SEGUINDO $prefix$faceTag • ${body.estimatedDistanceMeters.toStringAsFixed(1)}m'
                  : 'ALVO $prefix #${body.id}$faceTag • ${body.estimatedDistanceMeters.toStringAsFixed(1)}m'))
          : '$prefix #${body.id} • ${body.estimatedDistanceMeters.toStringAsFixed(1)}m';

      final tp = TextPainter(
        text: TextSpan(
          text: labelText,
          style: TextStyle(
            color: isLocked ? Colors.white : Colors.black,
            fontSize: 9.5,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pillW = tp.width + 10;
      final pillH = tp.height + 4;
      final pillTop = math.max(4.0, rect.top - pillH - 4);
      final pillLeft = rect.left
          .clamp(4.0, math.max(4.0, size.width - pillW - 4))
          .toDouble();
      final pillRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(pillLeft, pillTop, pillW, pillH),
        const Radius.circular(4),
      );
      canvas.drawRRect(pillRect, Paint()..color = color);
      tp.paint(canvas, Offset(pillLeft + 5, pillTop + 2));
    }
  }

  void _drawHumanSilhouette(Canvas canvas, Rect rect, bool isLocked) {
    final bodyPaint = Paint()
      ..color = const Color(0xCC111622)
      ..style = PaintingStyle.fill;
    final edgePaint = Paint()
      ..color = Colors.white.withValues(alpha: isLocked ? 0.72 : 0.45)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;

    final cx = rect.center.dx;
    final headR = rect.width * 0.19;
    final headCenter = Offset(cx, rect.top + rect.height * 0.14);
    canvas.drawCircle(headCenter, headR, bodyPaint);
    canvas.drawCircle(headCenter, headR, edgePaint);

    // Tronco
    final torsoRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(cx, rect.top + rect.height * 0.42),
        width: rect.width * 0.44,
        height: rect.height * 0.34,
      ),
      const Radius.circular(6),
    );
    canvas.drawRRect(torsoRect, bodyPaint);
    canvas.drawRRect(torsoRect, edgePaint);

    // Pernas
    final legPaint = Paint()
      ..color = const Color(0xCC111622)
      ..strokeWidth = math.max(3.5, rect.width * 0.14)
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(cx - rect.width * 0.11, rect.top + rect.height * 0.57),
      Offset(cx - rect.width * 0.14, rect.bottom - rect.height * 0.05),
      legPaint,
    );
    canvas.drawLine(
      Offset(cx + rect.width * 0.11, rect.top + rect.height * 0.57),
      Offset(cx + rect.width * 0.14, rect.bottom - rect.height * 0.05),
      legPaint,
    );
  }

  void _drawCarSilhouette(Canvas canvas, Rect rect, bool isLocked) {
    final fill = Paint()
      ..color = const Color(0xCC182538)
      ..style = PaintingStyle.fill;
    final edge = Paint()
      ..color = Colors.white.withValues(alpha: isLocked ? 0.78 : 0.48)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;

    // Teto / para-brisa
    final cabin = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        rect.left + rect.width * 0.18,
        rect.top + rect.height * 0.12,
        rect.width * 0.64,
        rect.height * 0.36,
      ),
      const Radius.circular(6),
    );
    canvas.drawRRect(cabin, fill);
    canvas.drawRRect(cabin, edge);

    // Carroceria principal
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        rect.left + rect.width * 0.05,
        rect.top + rect.height * 0.36,
        rect.width * 0.90,
        rect.height * 0.44,
      ),
      const Radius.circular(6),
    );
    canvas.drawRRect(body, fill);
    canvas.drawRRect(body, edge);

    // Rodas
    final wheelPaint = Paint()..color = const Color(0xEE0B0E14);
    final wr = rect.height * 0.13;
    canvas.drawCircle(
      Offset(rect.left + rect.width * 0.22, rect.bottom - wr * 0.8),
      wr,
      wheelPaint,
    );
    canvas.drawCircle(
      Offset(rect.right - rect.width * 0.22, rect.bottom - wr * 0.8),
      wr,
      wheelPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _DetectedBodiesPainter oldDelegate) => true;
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/models/flight_settings.dart';
import '../../core/protocol/drone_protocol_adapter.dart';

/// Joysticks Virtuais redesenhados no estilo minimalista do DJI Virtual Flight:
/// - Vidro translúcido ultra-limpo com anel duplo fino e eixos em cruz sutis
/// - Ícones vetoriais limpos (sem textos poluídos ou caracteres quebrados)
/// - Knob branco fosco com borda nítida e brilho azul DJI ao tocar
class DualVirtualJoysticks extends StatefulWidget {
  final StickMode stickMode;
  final ValueChanged<ControlInput> onChanged;

  const DualVirtualJoysticks({
    super.key,
    required this.stickMode,
    required this.onChanged,
  });

  @override
  State<DualVirtualJoysticks> createState() => _DualVirtualJoysticksState();
}

class _DualVirtualJoysticksState extends State<DualVirtualJoysticks> {
  Offset _left = Offset.zero;
  Offset _right = Offset.zero;

  void _emit() {
    late double throttle, yaw, pitch, roll;
    switch (widget.stickMode) {
      case StickMode.mode2:
        throttle = _left.dy;
        yaw = _left.dx;
        pitch = _right.dy;
        roll = _right.dx;
        break;
      case StickMode.mode1:
        pitch = _left.dy;
        yaw = _left.dx;
        throttle = _right.dy;
        roll = _right.dx;
        break;
      case StickMode.mode3:
        throttle = _left.dy;
        roll = _left.dx;
        pitch = _right.dy;
        yaw = _right.dx;
        break;
    }

    widget.onChanged(
      ControlInput(
        throttle: throttle,
        yaw: yaw,
        pitch: pitch,
        roll: roll,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMode2 = widget.stickMode == StickMode.mode2;
    // Antes: padding fixo de 185 px por lado. Em tela estreita (ou com a barra
    // de gestos) isso estourava o layout e, junto com qualquer outro overlay
    // sobre a câmera, empurrava o botão de disparo. Agora o joystick se adapta
    // à largura disponível e nunca passa da borda.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _DjiStickPad(
            isYawOnHorizontal: widget.stickMode != StickMode.mode3,
            isAltitudeOnVertical: isMode2 || widget.stickMode == StickMode.mode3,
            onStickChanged: (val) {
              _left = val;
              _emit();
            },
          ),
          _DjiStickPad(
            isYawOnHorizontal: widget.stickMode == StickMode.mode3,
            isAltitudeOnVertical: widget.stickMode == StickMode.mode1,
            onStickChanged: (val) {
              _right = val;
              _emit();
            },
          ),
        ],
      ),
    );
  }
}

class _DjiStickPad extends StatefulWidget {
  final bool isYawOnHorizontal;
  final bool isAltitudeOnVertical;
  final ValueChanged<Offset> onStickChanged;

  const _DjiStickPad({
    required this.isYawOnHorizontal,
    required this.isAltitudeOnVertical,
    required this.onStickChanged,
  });

  @override
  State<_DjiStickPad> createState() => _DjiStickPadState();
}

class _DjiStickPadState extends State<_DjiStickPad> {
  static const double _radius = 54.0;
  static const double _knobSize = 38.0;
  Offset _knob = Offset.zero;
  bool _active = false;

  void _updateFromLocal(Offset localPos) {
    const center = Offset(_radius, _radius);
    const maxTravel = _radius - (_knobSize / 2) - 2;
    var delta = localPos - center;
    if (delta.distance > maxTravel) {
      delta = Offset.fromDirection(delta.direction, maxTravel);
    }
    setState(() {
      _knob = delta;
      _active = true;
    });
    widget.onStickChanged(
      Offset(
        (delta.dx / maxTravel).clamp(-1.0, 1.0),
        (-delta.dy / maxTravel).clamp(-1.0, 1.0),
      ),
    );
  }

  void _reset() {
    setState(() {
      _knob = Offset.zero;
      _active = false;
    });
    widget.onStickChanged(Offset.zero);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onPanStart: (d) {
        HapticFeedback.selectionClick();
        _updateFromLocal(d.localPosition);
      },
      onPanUpdate: (d) => _updateFromLocal(d.localPosition),
      onPanEnd: (_) => _reset(),
      onPanCancel: _reset,
      child: SizedBox(
        width: _radius * 2,
        height: _radius * 2,
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Base vetorial limpa (anel duplo fino + cruz sutil, sem linha azul)
            CustomPaint(
              size: const Size(_radius * 2, _radius * 2),
              painter: _DjiStickBasePainter(active: _active),
            ),

            // 4 ícones direcionais minimalistas
            Positioned(
              top: 6,
              child: Icon(
                widget.isAltitudeOnVertical
                    ? Icons.keyboard_double_arrow_up
                    : Icons.keyboard_arrow_up,
                color: Colors.white.withValues(alpha: _active ? 0.85 : 0.48),
                size: 15,
              ),
            ),
            Positioned(
              bottom: 6,
              child: Icon(
                widget.isAltitudeOnVertical
                    ? Icons.keyboard_double_arrow_down
                    : Icons.keyboard_arrow_down,
                color: Colors.white.withValues(alpha: _active ? 0.85 : 0.48),
                size: 15,
              ),
            ),
            Positioned(
              left: 6,
              child: Icon(
                widget.isYawOnHorizontal
                    ? Icons.rotate_left
                    : Icons.keyboard_arrow_left,
                color: Colors.white.withValues(alpha: _active ? 0.85 : 0.48),
                size: 14,
              ),
            ),
            Positioned(
              right: 6,
              child: Icon(
                widget.isYawOnHorizontal
                    ? Icons.rotate_right
                    : Icons.keyboard_arrow_right,
                color: Colors.white.withValues(alpha: _active ? 0.85 : 0.48),
                size: 14,
              ),
            ),

            // Knob branco fosco translúcido limpo
            Transform.translate(
              offset: _knob,
              child: Container(
                width: _knobSize,
                height: _knobSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: _active ? 0.32 : 0.22),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: _active ? 0.95 : 0.82),
                    width: 2.0,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 10,
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.92),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DjiStickBasePainter extends CustomPainter {
  final bool active;

  _DjiStickBasePainter({required this.active});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;

    canvas.drawCircle(
      center,
      r - 1,
      Paint()..color = Colors.black.withValues(alpha: active ? 0.30 : 0.20),
    );

    canvas.drawCircle(
      center,
      r - 1,
      Paint()
        ..color = Colors.white.withValues(alpha: active ? 0.55 : 0.32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    canvas.drawCircle(
      center,
      r * 0.56,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.12)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    final axisPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.12)
      ..strokeWidth = 0.8;
    canvas.drawLine(
      Offset(center.dx - r * 0.52, center.dy),
      Offset(center.dx + r * 0.52, center.dy),
      axisPaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - r * 0.52),
      Offset(center.dx, center.dy + r * 0.52),
      axisPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _DjiStickBasePainter oldDelegate) =>
      oldDelegate.active != active;
}

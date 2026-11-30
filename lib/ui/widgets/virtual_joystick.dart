import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/models/flight_settings.dart';
import '../../core/protocol/drone_protocol_adapter.dart';
import '../../core/theme/dji_theme.dart';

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
  Offset _left = Offset.zero; // x: -1..1, y: -1..1 (cima positivo)
  Offset _right = Offset.zero;

  void _emit() {
    late double throttle, yaw, pitch, roll;
    switch (widget.stickMode) {
      case StickMode.mode2: // Padrão mundial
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
    final leftLabels = switch (widget.stickMode) {
      StickMode.mode2 => ('SUBIR', 'DESCER', 'GIRAR ←', 'GIRAR →'),
      StickMode.mode1 => ('FRENTE', 'TRÁS', 'GIRAR ←', 'GIRAR →'),
      StickMode.mode3 => ('SUBIR', 'DESCER', 'ESQ', 'DIR'),
    };
    final rightLabels = switch (widget.stickMode) {
      StickMode.mode2 => ('FRENTE', 'TRÁS', 'ESQ', 'DIR'),
      StickMode.mode1 => ('SUBIR', 'DESCER', 'ESQ', 'DIR'),
      StickMode.mode3 => ('FRENTE', 'TRÁS', 'GIRAR ←', 'GIRAR →'),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 178, vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _SingleStickPad(
            topLabel: leftLabels.$1,
            bottomLabel: leftLabels.$2,
            leftLabel: leftLabels.$3,
            rightLabel: leftLabels.$4,
            onStickChanged: (val) {
              _left = val;
              _emit();
            },
          ),
          _SingleStickPad(
            topLabel: rightLabels.$1,
            bottomLabel: rightLabels.$2,
            leftLabel: rightLabels.$3,
            rightLabel: rightLabels.$4,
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

class _SingleStickPad extends StatefulWidget {
  final String topLabel;
  final String bottomLabel;
  final String leftLabel;
  final String rightLabel;
  final ValueChanged<Offset> onStickChanged;

  const _SingleStickPad({
    required this.topLabel,
    required this.bottomLabel,
    required this.leftLabel,
    required this.rightLabel,
    required this.onStickChanged,
  });

  @override
  State<_SingleStickPad> createState() => _SingleStickPadState();
}

class _SingleStickPadState extends State<_SingleStickPad> {
  static const double _radius = 58.0;
  Offset _knob = Offset.zero; // em pixels dentro do círculo
  bool _active = false;

  void _updateFromLocal(Offset localPos) {
    final center = const Offset(_radius, _radius);
    var delta = localPos - center;
    final dist = delta.distance;
    if (dist > _radius - 16) {
      delta = Offset.fromDirection(delta.direction, _radius - 16);
    }
    setState(() {
      _knob = delta;
      _active = true;
    });
    final maxTravel = _radius - 16;
    // y invertido para cima = +1.0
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
      child: Container(
        width: _radius * 2,
        height: _radius * 2,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: DjiTheme.hudGlass.withValues(alpha: _active ? 0.65 : 0.35),
          border: Border.all(
            color: _active ? DjiTheme.primaryBlue : Colors.white24,
            width: 1.5,
          ),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Mira central
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: Colors.white24,
                shape: BoxShape.circle,
              ),
            ),
            Positioned(
              top: 5,
              child: Text(
                widget.topLabel,
                style: const TextStyle(color: Colors.white54, fontSize: 8),
              ),
            ),
            Positioned(
              bottom: 5,
              child: Text(
                widget.bottomLabel,
                style: const TextStyle(color: Colors.white54, fontSize: 8),
              ),
            ),
            Positioned(
              left: 5,
              child: Text(
                widget.leftLabel,
                style: const TextStyle(color: Colors.white54, fontSize: 8),
              ),
            ),
            Positioned(
              right: 5,
              child: Text(
                widget.rightLabel,
                style: const TextStyle(color: Colors.white54, fontSize: 8),
              ),
            ),
            // Knob móvel
            Transform.translate(
              offset: _knob,
              child: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      _active ? DjiTheme.primaryBlue : Colors.white70,
                      _active
                          ? DjiTheme.primaryBlue.withValues(alpha: 0.4)
                          : Colors.white24,
                    ],
                  ),
                  border: Border.all(color: Colors.white70, width: 1.5),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.45),
                      blurRadius: 8,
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
}

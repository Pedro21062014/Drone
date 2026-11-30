import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/theme/dji_theme.dart';

class CompassCalibrationDialog extends StatefulWidget {
  final DroneController controller;
  const CompassCalibrationDialog({super.key, required this.controller});

  @override
  State<CompassCalibrationDialog> createState() =>
      _CompassCalibrationDialogState();
}

class _CompassCalibrationDialogState extends State<CompassCalibrationDialog> {
  int _step = 0;
  String? _liveStatus;
  bool _failed = false;
  StreamSubscription<DroneEventMessage>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.controller.eventStream.listen((evt) {
      if (!mounted) return;
      if (evt.code == 'cal_compass_horiz') {
        setState(() {
          _step = 0;
          _failed = false;
          _liveStatus = evt.title;
        });
      } else if (evt.code == 'cal_compass_vert') {
        setState(() {
          _step = 1;
          _failed = false;
          _liveStatus = evt.title;
        });
      } else if (evt.code == 'cal_compass_ok') {
        Navigator.pop(context);
      } else if (evt.code == 'cal_compass_fail') {
        setState(() {
          _failed = true;
          _liveStatus = evt.title;
        });
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: DjiTheme.surfaceDark,
      title: const Text('Calibração de Bússola L900'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _failed
                ? Icons.error_outline
                : (_step == 0 ? Icons.rotate_right : Icons.screen_rotation),
            color: _failed ? DjiTheme.djiRed : DjiTheme.primaryBlue,
            size: 56,
          ),
          const SizedBox(height: 12),
          Text(
            _liveStatus ??
                (_step == 0
                    ? 'Passo 1/2: Segure o drone na horizontal e gire 360° lentamente até os LEDs piscarem rápido.'
                    : 'Passo 2/2: Aponte o nariz do drone para baixo (vertical) e gire 360° até os LEDs ficarem fixos.'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: _failed ? DjiTheme.djiRed : Colors.white,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: () {
            if (_step == 0 || _failed) {
              widget.controller.calibrateCompass();
              setState(() {
                _failed = false;
                _step = 1;
              });
            } else {
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Bússola calibrada com sucesso!')),
              );
            }
          },
          child: Text(_step == 0 ? 'Iniciar / Próximo' : 'Concluir'),
        ),
      ],
    );
  }
}

Future<bool> showEmergencyStopConfirmation(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: DjiTheme.surfaceDark,
      title: const Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: DjiTheme.djiRed),
          SizedBox(width: 8),
          Text('Parada de Emergência'),
        ],
      ),
      content: const Text(
        'Os motores serão desligados imediatamente. Se o drone estiver no ar, ele cairá. Deseja confirmar?',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: DjiTheme.djiRed),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('DESLIGAR MOTORES',
              style: TextStyle(color: Colors.white)),
        ),
      ],
    ),
  );
  return result ?? false;
}

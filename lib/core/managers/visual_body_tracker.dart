import 'dart:math' as math;

import 'package:flutter/services.dart';
import '../protocol/drone_protocol_adapter.dart';

enum VisualTrackMode {
  followStraight,
  orbit,
}

class RawBodyBox {
  final double x;
  final double y;
  final double w;
  final double h;
  final double confidence;

  const RawBodyBox({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.confidence = 0.9,
  });

  Rect get rect => Rect.fromLTWH(x, y, w, h);
}

class DetectedBody {
  final int id;
  final Rect normalizedRect;
  final double confidence;
  final double estimatedDistanceMeters;
  final DateTime lastSeenAt;

  const DetectedBody({
    required this.id,
    required this.normalizedRect,
    required this.confidence,
    required this.estimatedDistanceMeters,
    required this.lastSeenAt,
  });

  double get centerX => normalizedRect.left + normalizedRect.width / 2.0;
  double get centerY => normalizedRect.top + normalizedRect.height / 2.0;

  DetectedBody copyWith({
    Rect? normalizedRect,
    double? confidence,
    double? estimatedDistanceMeters,
    DateTime? lastSeenAt,
  }) {
    return DetectedBody(
      id: id,
      normalizedRect: normalizedRect ?? this.normalizedRect,
      confidence: confidence ?? this.confidence,
      estimatedDistanceMeters:
          estimatedDistanceMeters ?? this.estimatedDistanceMeters,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
    );
  }
}

class VisualTrackGuidance {
  final ControlInput command;
  final bool isBraking;
  final bool targetVisible;
  final double? estimatedDistanceMeters;
  final double approachSpeedMs;
  final String statusLabel;

  const VisualTrackGuidance({
    this.command = const ControlInput(),
    this.isBraking = false,
    this.targetVisible = false,
    this.estimatedDistanceMeters,
    this.approachSpeedMs = 0.0,
    this.statusLabel = 'Aguardando alvo',
  });
}

/// Rastreador de corpos humanos em tempo real + malha de controle visual:
/// - Ponte nativa com Apple Vision (iOS) e Google ML Kit Pose (Android)
/// - Associação persistente de IDs (mantém caixas verdes e seleção vermelha estáveis)
/// - Follow Me em linha reta com freio ativo contra colisão quando o alvo para
/// - Órbita visual ao redor do corpo selecionado com distância configurável
class VisualBodyTracker {
  static const MethodChannel _channel =
      MethodChannel('com.skyfly.l900/body_tracker');

  static const double _assumedHumanHeightMeters = 1.68;
  static const double _verticalFovRad = 52.0 * math.pi / 180.0;

  final List<DetectedBody> _tracks = [];
  int _nextTrackId = 1;
  int? _lockedTargetId;

  DateTime? _lastTargetEvalAt;
  double? _prevTargetDistMeters;
  double _smoothedApproachMs = 0.0;
  DateTime? _brakeLatchUntil;
  double _lastForwardPitch = 0.0;

  // Estado do simulador de alvos humanos (modo simulador)
  double _simP1Cx = 0.46;
  double _simP1Dist = 9.5;
  double _simP2Cx = 0.74;
  double _simP2Dist = 11.5;
  DateTime? _simLastStepAt;
  DateTime? _simEpochAt;

  List<DetectedBody> get tracks => List.unmodifiable(_tracks);
  int? get lockedTargetId => _lockedTargetId;

  DetectedBody? get lockedTarget {
    if (_lockedTargetId == null) return null;
    for (final t in _tracks) {
      if (t.id == _lockedTargetId) return t;
    }
    return null;
  }

  static double estimateDistanceFromHeight(double normalizedHeight) {
    final h = normalizedHeight.clamp(0.05, 0.95);
    final dist = _assumedHumanHeightMeters /
        (2.0 * math.tan(_verticalFovRad / 2.0) * h);
    return dist.clamp(1.2, 40.0);
  }

  static double heightForDistance(double distanceMeters) {
    final d = distanceMeters.clamp(1.2, 40.0);
    return (_assumedHumanHeightMeters /
            (2.0 * math.tan(_verticalFovRad / 2.0) * d))
        .clamp(0.05, 0.85);
  }

  Future<List<RawBodyBox>> detectFromJpeg(Uint8List jpegBytes) async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectBodies',
        {'data': jpegBytes},
      );
      if (raw == null) return const [];
      final out = <RawBodyBox>[];
      for (final item in raw) {
        if (item is Map) {
          final x = (item['x'] as num?)?.toDouble();
          final y = (item['y'] as num?)?.toDouble();
          final w = (item['w'] as num?)?.toDouble();
          final h = (item['h'] as num?)?.toDouble();
          final c = (item['confidence'] as num?)?.toDouble() ?? 0.9;
          if (x != null && y != null && w != null && h != null) {
            out.add(RawBodyBox(
              x: x.clamp(0.0, 0.96),
              y: y.clamp(0.0, 0.96),
              w: w.clamp(0.04, 1.0),
              h: h.clamp(0.06, 1.0),
              confidence: c,
            ));
          }
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Gera 2 pessoas simuladas andando e parando periodicamente no modo Simulador
  /// para testar seleção verde -> vermelho, seguimento em linha reta, freio e órbita.
  List<RawBodyBox> stepSimulatedBodies({
    required ControlInput droneCmd,
    required DateTime now,
  }) {
    _simEpochAt ??= now;
    _simLastStepAt ??= now;
    final dt = (now.difference(_simLastStepAt!).inMilliseconds / 1000.0)
        .clamp(0.01, 0.25);
    _simLastStepAt = now;
    final elapsed = now.difference(_simEpochAt!).inMilliseconds / 1000.0;

    // Pessoa 1: anda para frente por 5s, PARA subitamente por 3.5s (testa freio!), repete
    final cycle = elapsed % 8.5;
    final p1Walking = cycle < 5.0;
    if (p1Walking) {
      _simP1Dist += 1.35 * dt;
      _simP1Cx = (_simP1Cx + math.sin(elapsed * 0.55) * 0.04 * dt)
          .clamp(0.18, 0.82);
    }

    // Resposta física do drone simulado na imagem
    _simP1Dist = (_simP1Dist - droneCmd.pitch * 3.8 * dt).clamp(1.8, 28.0);
    _simP1Cx = (_simP1Cx - droneCmd.yaw * 0.45 * dt - droneCmd.roll * 0.28 * dt)
        .clamp(0.08, 0.92);

    // Pessoa 2: caminha calmamente na lateral direita
    _simP2Dist = (11.5 + math.sin(elapsed * 0.4) * 2.0 - droneCmd.pitch * 3.2 * dt)
        .clamp(2.2, 28.0);
    _simP2Cx = (0.74 + math.cos(elapsed * 0.35) * 0.09 - droneCmd.yaw * 0.45 * dt)
        .clamp(0.10, 0.92);

    List<RawBodyBox> makeBox(double cx, double dist) {
      final h = heightForDistance(dist);
      final w = (h * 0.38).clamp(0.06, 0.32);
      final left = (cx - w / 2.0).clamp(0.02, 0.98 - w);
      final top = (0.54 - h / 2.0).clamp(0.06, 0.94 - h);
      return [
        RawBodyBox(x: left, y: top, w: w, h: h, confidence: 0.96),
      ];
    }

    return [
      ...makeBox(_simP1Cx, _simP1Dist),
      ...makeBox(_simP2Cx, _simP2Dist),
    ];
  }

  /// Atualiza a lista de corpos detectados preservando IDs estáveis (suavização EMA).
  List<DetectedBody> updateDetections(List<RawBodyBox> rawBoxes, DateTime now) {
    const keepWindow = Duration(milliseconds: 650);
    final usedTrackIds = <int>{};

    for (final box in rawBoxes) {
      final boxCx = box.x + box.w / 2.0;
      final boxCy = box.y + box.h / 2.0;

      int bestIdx = -1;
      double bestScore = 0.22; // Distância máxima tolerada entre frames

      for (int i = 0; i < _tracks.length; i++) {
        final t = _tracks[i];
        if (usedTrackIds.contains(t.id)) continue;
        final dx = t.centerX - boxCx;
        final dy = t.centerY - boxCy;
        final dist = math.sqrt(dx * dx + dy * dy);
        if (dist < bestScore) {
          bestScore = dist;
          bestIdx = i;
        }
      }

      final estDist = estimateDistanceFromHeight(box.h);
      if (bestIdx >= 0) {
        final prev = _tracks[bestIdx];
        usedTrackIds.add(prev.id);
        const alpha = 0.44;
        final smoothed = Rect.fromLTWH(
          prev.normalizedRect.left * (1 - alpha) + box.x * alpha,
          prev.normalizedRect.top * (1 - alpha) + box.y * alpha,
          prev.normalizedRect.width * (1 - alpha) + box.w * alpha,
          prev.normalizedRect.height * (1 - alpha) + box.h * alpha,
        );
        _tracks[bestIdx] = prev.copyWith(
          normalizedRect: smoothed,
          confidence: box.confidence,
          estimatedDistanceMeters:
              prev.estimatedDistanceMeters * (1 - alpha) + estDist * alpha,
          lastSeenAt: now,
        );
      } else {
        final newId = _nextTrackId++;
        usedTrackIds.add(newId);
        _tracks.add(DetectedBody(
          id: newId,
          normalizedRect: box.rect,
          confidence: box.confidence,
          estimatedDistanceMeters: estDist,
          lastSeenAt: now,
        ));
      }
    }

    _tracks.removeWhere((t) => now.difference(t.lastSeenAt) > keepWindow);
    if (_lockedTargetId != null &&
        !_tracks.any((t) => t.id == _lockedTargetId)) {
      // Aguarda janela curta antes de soltar o alvo selecionado
      // (já filtrado pelo keepWindow de 650ms acima)
      _lockedTargetId = null;
    }
    return List.unmodifiable(_tracks);
  }

  /// Seleciona o corpo sob o ponto tocado/segurado pelo usuário (coordenada normalizada 0..1).
  /// Retorna o corpo selecionado se encontrado.
  DetectedBody? lockTargetAtNormalizedPoint(Offset normPos) {
    DetectedBody? best;
    double bestDist = double.infinity;

    for (final t in _tracks) {
      // Margem generosa ao redor da caixa verde para facilitar toque/long-press no celular
      final expanded = t.normalizedRect.inflate(0.06);
      if (expanded.contains(normPos)) {
        final dx = t.centerX - normPos.dx;
        final dy = t.centerY - normPos.dy;
        final d = dx * dx + dy * dy;
        if (d < bestDist) {
          bestDist = d;
          best = t;
        }
      }
    }

    if (best != null) {
      _lockedTargetId = best.id;
      _prevTargetDistMeters = best.estimatedDistanceMeters;
      _lastTargetEvalAt = null;
      _smoothedApproachMs = 0.0;
      _brakeLatchUntil = null;
    }
    return best;
  }

  void lockTargetById(int id) {
    _lockedTargetId = id;
    final t = lockedTarget;
    _prevTargetDistMeters = t?.estimatedDistanceMeters;
    _lastTargetEvalAt = null;
    _smoothedApproachMs = 0.0;
    _brakeLatchUntil = null;
  }

  void unlockTarget() {
    _lockedTargetId = null;
    _prevTargetDistMeters = null;
    _lastTargetEvalAt = null;
    _smoothedApproachMs = 0.0;
    _brakeLatchUntil = null;
    _lastForwardPitch = 0.0;
  }

  void resetAll() {
    _tracks.clear();
    unlockTarget();
    _simLastStepAt = null;
  }

  /// Calcula comandos de voo para Follow Me (linha reta + freio ativo) ou Órbita visual.
  VisualTrackGuidance computeGuidance({
    required VisualTrackMode mode,
    required double targetDistanceMeters,
    double orbitSpeedMs = 3.0,
    bool orbitClockwise = true,
    required DateTime now,
  }) {
    final target = lockedTarget;
    if (target == null) {
      _lastForwardPitch = 0.0;
      return const VisualTrackGuidance(
        command: ControlInput(),
        isBraking: false,
        targetVisible: false,
        statusLabel: 'Alvo fora de quadro — pairando',
      );
    }

    final currDist = target.estimatedDistanceMeters;
    if (_lastTargetEvalAt != null && _prevTargetDistMeters != null) {
      final dt = now.difference(_lastTargetEvalAt!).inMilliseconds / 1000.0;
      if (dt >= 0.03 && dt <= 1.0) {
        final instantApproach = (_prevTargetDistMeters! - currDist) / dt;
        _smoothedApproachMs =
            _smoothedApproachMs * 0.60 + instantApproach * 0.40;
      }
    }
    _lastTargetEvalAt = now;
    _prevTargetDistMeters = currDist;

    // 1. Alinhamento horizontal (Yaw) para manter o corpo no centro (linha reta!)
    final errX = target.centerX - 0.5;
    double yawCmd = 0.0;
    if (errX.abs() > 0.035) {
      yawCmd = (errX * 1.55).clamp(-0.65, 0.65);
    }

    // 2. Altura suave (Throttle) para manter o corpo bem enquadrado
    final errY = 0.52 - target.centerY;
    double throttleCmd = 0.0;
    if (errY.abs() > 0.11) {
      throttleCmd = (errY * 0.40).clamp(-0.22, 0.22);
    }

    // 3. Controle longitudinal (Pitch) com FREIO ATIVO se o alvo parar / se aproximar
    final distErr = currDist - targetDistanceMeters;
    double pitchCmd = 0.0;
    bool braking = false;

    if (currDist < targetDistanceMeters - 0.45) {
      // Muito perto do alvo -> freia e recua suavemente para não bater
      braking = true;
      pitchCmd = ((currDist - targetDistanceMeters) * 0.42).clamp(-0.65, -0.20);
      _brakeLatchUntil = now.add(const Duration(milliseconds: 350));
    } else if ((_smoothedApproachMs > 0.30 && distErr < 1.8) ||
        (_lastForwardPitch > 0.12 &&
            _smoothedApproachMs > 0.22 &&
            distErr < 1.3)) {
      // Alvo parou enquanto o drone tinha velocidade de aproximação -> pulso de contra-pitch!
      braking = true;
      _brakeLatchUntil = now.add(const Duration(milliseconds: 420));
      pitchCmd = (-0.24 - _smoothedApproachMs * 0.22).clamp(-0.65, -0.22);
    } else if (_brakeLatchUntil != null && now.isBefore(_brakeLatchUntil!)) {
      braking = true;
      pitchCmd = -0.24;
    } else if (distErr.abs() <= 0.55) {
      // Dentro da distância alvo -> paira estável
      pitchCmd = 0.0;
    } else if (distErr > 0.55) {
      // Alvo afastou -> segue em linha reta, reduzindo quando desalinhado ou aproximando rápido
      double forward = ((distErr - 0.45) * 0.16).clamp(0.0, 0.58);
      if (errX.abs() > 0.26) {
        forward *= 0.45;
      }
      if (_smoothedApproachMs > 0.45 && distErr < 3.0) {
        forward = (forward - _smoothedApproachMs * 0.18).clamp(0.0, 0.58);
      }
      pitchCmd = forward;
    }

    _lastForwardPitch = pitchCmd > 0 ? pitchCmd : 0.0;

    if (mode == VisualTrackMode.orbit) {
      final dir = orbitClockwise ? 1.0 : -1.0;
      final rollCmd = dir * (orbitSpeedMs / 6.5).clamp(0.20, 0.58);
      return VisualTrackGuidance(
        command: ControlInput(
          roll: rollCmd,
          pitch: pitchCmd,
          throttle: throttleCmd,
          yaw: yawCmd,
        ),
        isBraking: braking,
        targetVisible: true,
        estimatedDistanceMeters: currDist,
        approachSpeedMs: _smoothedApproachMs,
        statusLabel: braking
            ? 'Órbita ${targetDistanceMeters.round()}m • FREANDO!'
            : 'Orbitando alvo a ${currDist.toStringAsFixed(1)}m',
      );
    }

    return VisualTrackGuidance(
      command: ControlInput(
        roll: 0.0, // Sem desvio lateral — segue em linha reta na direção da proa!
        pitch: pitchCmd,
        throttle: throttleCmd,
        yaw: yawCmd,
      ),
      isBraking: braking,
      targetVisible: true,
      estimatedDistanceMeters: currDist,
      approachSpeedMs: _smoothedApproachMs,
      statusLabel: braking
          ? 'FREANDO p/ não bater (${currDist.toStringAsFixed(1)}m)'
          : (pitchCmd > 0.05
              ? 'Seguindo em linha reta (${currDist.toStringAsFixed(1)}m -> ${targetDistanceMeters.round()}m)'
              : 'Alvo parado — mantendo ${currDist.toStringAsFixed(1)}m'),
    );
  }
}

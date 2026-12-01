import 'dart:math' as math;

import 'package:flutter/services.dart';
import '../protocol/drone_protocol_adapter.dart';

enum VisualTrackMode {
  followStraight,
  orbit,
}

enum TrackTargetCategory {
  person,
  car,
}

class RawBodyBox {
  final double x;
  final double y;
  final double w;
  final double h;
  final double confidence;
  final TrackTargetCategory category;
  final List<double>? faceSignature;
  final bool hasFace;
  final Rect? faceRect;

  const RawBodyBox({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.confidence = 0.9,
    this.category = TrackTargetCategory.person,
    this.faceSignature,
    this.hasFace = false,
    this.faceRect,
  });

  Rect get rect => Rect.fromLTWH(x, y, w, h);
}

class DetectedBody {
  final int id;
  final Rect normalizedRect;
  final double confidence;
  final double estimatedDistanceMeters;
  final DateTime lastSeenAt;
  final TrackTargetCategory category;
  final List<double>? faceSignature;
  final bool hasFace;
  final Rect? faceRect;

  const DetectedBody({
    required this.id,
    required this.normalizedRect,
    required this.confidence,
    required this.estimatedDistanceMeters,
    required this.lastSeenAt,
    this.category = TrackTargetCategory.person,
    this.faceSignature,
    this.hasFace = false,
    this.faceRect,
  });

  double get centerX => normalizedRect.left + normalizedRect.width / 2.0;
  double get centerY => normalizedRect.top + normalizedRect.height / 2.0;

  DetectedBody copyWith({
    Rect? normalizedRect,
    double? confidence,
    double? estimatedDistanceMeters,
    DateTime? lastSeenAt,
    TrackTargetCategory? category,
    List<double>? faceSignature,
    bool? hasFace,
    Rect? faceRect,
  }) {
    return DetectedBody(
      id: id,
      normalizedRect: normalizedRect ?? this.normalizedRect,
      confidence: confidence ?? this.confidence,
      estimatedDistanceMeters:
          estimatedDistanceMeters ?? this.estimatedDistanceMeters,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      category: category ?? this.category,
      faceSignature: faceSignature ?? this.faceSignature,
      hasFace: hasFace ?? this.hasFace,
      faceRect: faceRect ?? this.faceRect,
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

  /// `true` quando o alvo está vindo na direção do drone (fechamento real) e o
  /// drone responde com ré para preservar a distância ajustada.
  final bool isBackingUp;

  const VisualTrackGuidance({
    this.command = const ControlInput(),
    this.isBraking = false,
    this.targetVisible = false,
    this.estimatedDistanceMeters,
    this.approachSpeedMs = 0.0,
    this.statusLabel = 'Aguardando alvo',
    this.isBackingUp = false,
  });
}

/// Rastreador visual de pessoas (com assinatura facial) e carros:
/// - Ponte nativa com Apple Vision + CoreML YOLOv3Tiny (iOS) e ML Kit Custom SSD + Face + Pose (Android)
/// - Reidentificação por rosto/aparência para não trocar de pessoa quando outros cruzam na frente
/// - Mantém a altitude atual do drone (throttle = 0) durante Follow Me e Órbita
/// - Follow Me em linha reta com freio ativo contra colisão quando o alvo para
class VisualBodyTracker {
  static const MethodChannel _channel =
      MethodChannel('com.skyfly.l900/body_tracker');

  static const double _assumedHumanHeightMeters = 1.68;
  static const double _assumedCarHeightMeters = 1.52;
  static const double _verticalFovRad = 60.0 * math.pi / 180.0;

  final List<DetectedBody> _tracks = [];
  int _nextTrackId = 1;
  int? _lockedTargetId;
  TrackTargetCategory? _lockedCategory;
  List<double>? _lockedSignature;

  DateTime? _lastTargetEvalAt;
  double? _prevTargetDistMeters;
  double _smoothedApproachMs = 0.0;
  DateTime? _brakeLatchUntil;
  double _lastForwardPitch = 0.0;
  int _backingAccumMs = 0;
  int? _backingCooldownUntilMs;
  int? _lastFollowEvalMs;

  // Estado do simulador (2 pessoas + 1 carro em movimento)
  double _simP1Cx = 0.44;
  double _simP1Dist = 9.5;
  double _simP2Cx = 0.72;
  double _simP2Dist = 11.5;
  double _simCarCx = 0.24;
  double _simCarDist = 14.0;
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

  static double estimateDistanceFromHeight(
    double normalizedHeight, {
    TrackTargetCategory category = TrackTargetCategory.person,
  }) {
    final h = normalizedHeight.clamp(0.05, 0.95);
    final refMeters = category == TrackTargetCategory.car
        ? _assumedCarHeightMeters
        : _assumedHumanHeightMeters;
    final dist = refMeters / (2.0 * math.tan(_verticalFovRad / 2.0) * h);
    return dist.clamp(1.2, 45.0);
  }

  static double heightForDistance(
    double distanceMeters, {
    TrackTargetCategory category = TrackTargetCategory.person,
  }) {
    final d = distanceMeters.clamp(1.2, 45.0);
    final refMeters = category == TrackTargetCategory.car
        ? _assumedCarHeightMeters
        : _assumedHumanHeightMeters;
    return (refMeters / (2.0 * math.tan(_verticalFovRad / 2.0) * d))
        .clamp(0.05, 0.85);
  }

  static double? cosineSimilarity(List<double>? a, List<double>? b) {
    if (a == null || b == null || a.isEmpty || a.length != b.length) {
      return null;
    }
    double dot = 0.0;
    double na = 0.0;
    double nb = 0.0;
    for (int i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    final denom = math.sqrt(na) * math.sqrt(nb);
    if (denom <= 1e-6) return null;
    return (dot / denom).clamp(-1.0, 1.0);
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
          final catStr = (item['category'] as String?) ?? 'person';
          final cat = catStr == 'car'
              ? TrackTargetCategory.car
              : TrackTargetCategory.person;
          final hasFace = item['hasFace'] == true;
          List<double>? sig;
          final rawSig = item['faceSig'];
          if (rawSig is List) {
            sig = rawSig
                .whereType<num>()
                .map((e) => e.toDouble())
                .toList(growable: false);
          }
          Rect? fRect;
          final fx = (item['fx'] as num?)?.toDouble();
          final fy = (item['fy'] as num?)?.toDouble();
          final fw = (item['fw'] as num?)?.toDouble();
          final fh = (item['fh'] as num?)?.toDouble();
          if (fx != null && fy != null && fw != null && fh != null) {
            fRect = Rect.fromLTWH(fx, fy, fw, fh);
          }
          if (x != null && y != null && w != null && h != null) {
            out.add(RawBodyBox(
              x: x.clamp(0.0, 0.96),
              y: y.clamp(0.0, 0.96),
              w: w.clamp(0.04, 1.0),
              h: h.clamp(0.06, 1.0),
              confidence: c,
              category: cat,
              faceSignature: sig,
              hasFace: hasFace,
              faceRect: fRect,
            ));
          }
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Gera 2 pessoas (com assinaturas faciais distintas) + 1 carro no modo Simulador
  /// para testar seleção verde -> vermelho, reidentificação facial, freio e órbita.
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

    // Pessoa 1: anda para frente por 5s, PARA subitamente por 3.5s (testa freio!)
    final cycle = elapsed % 8.5;
    if (cycle < 5.0) {
      _simP1Dist += 1.35 * dt;
      _simP1Cx =
          (_simP1Cx + math.sin(elapsed * 0.55) * 0.04 * dt).clamp(0.18, 0.82);
    }

    // Pessoa 2: cruza devagar para testar assinatura facial anti-troca
    _simP2Dist = (11.5 + math.sin(elapsed * 0.4) * 2.0 - droneCmd.pitch * 3.2 * dt)
        .clamp(2.2, 28.0);
    _simP2Cx = (0.72 + math.cos(elapsed * 0.35) * 0.14 - droneCmd.yaw * 0.45 * dt)
        .clamp(0.10, 0.92);

    // Carro: percorre a pista na faixa esquerda/central
    _simCarDist =
        (_simCarDist + math.sin(elapsed * 0.3) * 0.9 * dt - droneCmd.pitch * 3.8 * dt)
            .clamp(3.0, 32.0);
    _simCarCx = (_simCarCx + math.cos(elapsed * 0.25) * 0.06 * dt -
            droneCmd.yaw * 0.45 * dt -
            droneCmd.roll * 0.28 * dt)
        .clamp(0.08, 0.92);

    // Resposta física do drone simulado na imagem para Pessoa 1
    _simP1Dist = (_simP1Dist - droneCmd.pitch * 3.8 * dt).clamp(1.8, 28.0);
    _simP1Cx = (_simP1Cx - droneCmd.yaw * 0.45 * dt - droneCmd.roll * 0.28 * dt)
        .clamp(0.08, 0.92);

    RawBodyBox makePerson(double cx, double dist, List<double> sig) {
      final h = heightForDistance(dist, category: TrackTargetCategory.person);
      final w = (h * 0.38).clamp(0.06, 0.32);
      final left = (cx - w / 2.0).clamp(0.02, 0.98 - w);
      final top = (0.54 - h / 2.0).clamp(0.06, 0.94 - h);
      final fRect = Rect.fromLTWH(
        left + w * 0.24,
        top + h * 0.04,
        w * 0.52,
        h * 0.18,
      );
      return RawBodyBox(
        x: left,
        y: top,
        w: w,
        h: h,
        confidence: 0.96,
        category: TrackTargetCategory.person,
        faceSignature: sig,
        hasFace: true,
        faceRect: fRect,
      );
    }

    RawBodyBox makeCar(double cx, double dist) {
      final h = heightForDistance(dist, category: TrackTargetCategory.car);
      final w = (h * 1.45).clamp(0.12, 0.44);
      final left = (cx - w / 2.0).clamp(0.02, 0.98 - w);
      final top = (0.60 - h / 2.0).clamp(0.08, 0.92 - h);
      return RawBodyBox(
        x: left,
        y: top,
        w: w,
        h: h,
        confidence: 0.94,
        category: TrackTargetCategory.car,
        faceSignature: const [0.0, 0.0, 0.0, 0.2, 0.2, 0.25, 0.1, 0.45, 0.85, 0.15, 0.15, 0.18],
        hasFace: false,
      );
    }

    return [
      makePerson(
        _simP1Cx,
        _simP1Dist,
        const [0.44, 0.31, 0.82, 0.80, 0.62, 0.50, 0.15, 0.65, 0.90, 0.18, 0.22, 0.35],
      ),
      makePerson(
        _simP2Cx,
        _simP2Dist,
        const [0.36, 0.26, 0.74, 0.55, 0.40, 0.32, 0.85, 0.22, 0.20, 0.15, 0.15, 0.18],
      ),
      makeCar(_simCarCx, _simCarDist),
    ];
  }

  /// Atualiza os alvos detectados usando proximidade + similaridade facial/aparência
  /// para não perder o alvo travado mesmo quando outras pessoas passam perto.
  List<DetectedBody> updateDetections(List<RawBodyBox> rawBoxes, DateTime now) {
    const keepNormalWindow = Duration(milliseconds: 650);
    const keepLockedWindow = Duration(milliseconds: 1800);
    final usedRawIndices = <int>{};
    final updatedTrackIds = <int>{};

    // 1. Prioridade máxima: reidentificar o alvo travado pelo usuário (rosto/aparência + espaço)
    if (_lockedTargetId != null) {
      final lockedIdx = _tracks.indexWhere((t) => t.id == _lockedTargetId);
      if (lockedIdx >= 0) {
        final prev = _tracks[lockedIdx];
        int bestRawIdx = -1;
        double bestCost = double.infinity;
        double? bestSim;
        double bestDist = double.infinity;

        for (int r = 0; r < rawBoxes.length; r++) {
          final box = rawBoxes[r];
          if (_lockedCategory != null && box.category != _lockedCategory) {
            continue;
          }
          final bx = box.x + box.w / 2.0;
          final by = box.y + box.h / 2.0;
          final dist = math.sqrt(
            math.pow(prev.centerX - bx, 2) + math.pow(prev.centerY - by, 2),
          );
          final sim = cosineSimilarity(
            _lockedSignature ?? prev.faceSignature,
            box.faceSignature,
          );

          // Proteção anti-troca: rejeita outro rosto/roupa incompatível mesmo se passar exatamente na frente (oclusão)
          if (sim != null && sim < 0.72) {
            continue;
          }

          // Reidentificação: permite recuperar mesmo após salto espacial (até 0.48) se o rosto bater!
          final maxDist = (sim != null && sim >= 0.86) ? 0.48 : 0.24;
          if (dist > maxDist) continue;

          final cost = dist - (sim != null ? sim * 0.55 : 0.0);
          if (cost < bestCost) {
            bestCost = cost;
            bestRawIdx = r;
            bestSim = sim;
            bestDist = dist;
          }
        }

        if (bestRawIdx >= 0) {
          usedRawIndices.add(bestRawIdx);
          updatedTrackIds.add(prev.id);
          final box = rawBoxes[bestRawIdx];
          final alpha =
              (bestDist > 0.12 && bestSim != null && bestSim >= 0.86)
                  ? 0.75
                  : 0.44;
          final smoothed = Rect.fromLTWH(
            prev.normalizedRect.left * (1 - alpha) + box.x * alpha,
            prev.normalizedRect.top * (1 - alpha) + box.y * alpha,
            prev.normalizedRect.width * (1 - alpha) + box.w * alpha,
            prev.normalizedRect.height * (1 - alpha) + box.h * alpha,
          );
          final estDist = estimateDistanceFromHeight(box.h, category: box.category);
          _tracks[lockedIdx] = prev.copyWith(
            normalizedRect: smoothed,
            confidence: box.confidence,
            estimatedDistanceMeters:
                prev.estimatedDistanceMeters * (1 - alpha) + estDist * alpha,
            lastSeenAt: now,
            faceSignature: box.faceSignature ?? prev.faceSignature,
            hasFace: box.hasFace,
            faceRect: box.faceRect,
          );

          // Atualiza suavemente a assinatura salva apenas quando o match é confiável
          if (box.faceSignature != null &&
              _lockedSignature != null &&
              _lockedSignature!.length == box.faceSignature!.length &&
              bestDist < 0.10 &&
              (bestSim == null || bestSim >= 0.84)) {
            _lockedSignature = List<double>.generate(
              _lockedSignature!.length,
              (i) =>
                  _lockedSignature![i] * 0.88 + box.faceSignature![i] * 0.12,
              growable: false,
            );
          } else if (_lockedSignature == null && box.faceSignature != null) {
            _lockedSignature = List<double>.from(box.faceSignature!);
          }
        }
      }
    }

    // 2. Associa os demais alvos (pessoas e carros)
    for (int r = 0; r < rawBoxes.length; r++) {
      if (usedRawIndices.contains(r)) continue;
      final box = rawBoxes[r];
      final boxCx = box.x + box.w / 2.0;
      final boxCy = box.y + box.h / 2.0;

      int bestIdx = -1;
      double bestScore = 0.24;

      for (int i = 0; i < _tracks.length; i++) {
        final t = _tracks[i];
        if (updatedTrackIds.contains(t.id)) continue;
        if (t.id == _lockedTargetId) continue;
        if (t.category != box.category) continue;
        final dx = t.centerX - boxCx;
        final dy = t.centerY - boxCy;
        final dist = math.sqrt(dx * dx + dy * dy);
        if (dist < bestScore) {
          bestScore = dist;
          bestIdx = i;
        }
      }

      final estDist = estimateDistanceFromHeight(box.h, category: box.category);
      if (bestIdx >= 0) {
        final prev = _tracks[bestIdx];
        updatedTrackIds.add(prev.id);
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
          faceSignature: box.faceSignature ?? prev.faceSignature,
          hasFace: box.hasFace,
          faceRect: box.faceRect,
        );
      } else {
        final newId = _nextTrackId++;
        updatedTrackIds.add(newId);
        _tracks.add(DetectedBody(
          id: newId,
          normalizedRect: box.rect,
          confidence: box.confidence,
          estimatedDistanceMeters: estDist,
          lastSeenAt: now,
          category: box.category,
          faceSignature: box.faceSignature,
          hasFace: box.hasFace,
          faceRect: box.faceRect,
        ));
      }
    }

    _tracks.removeWhere((t) {
      final age = now.difference(t.lastSeenAt);
      if (t.id == _lockedTargetId) {
        return age > keepLockedWindow;
      }
      return age > keepNormalWindow;
    });

    if (_lockedTargetId != null &&
        !_tracks.any((t) => t.id == _lockedTargetId)) {
      _lockedTargetId = null;
      _lockedCategory = null;
      _lockedSignature = null;
    }
    return List.unmodifiable(_tracks);
  }

  /// Trava o alvo (pessoa ou carro) sob o toque longo e memoriza sua assinatura facial/aparência.
  DetectedBody? lockTargetAtNormalizedPoint(Offset normPos) {
    DetectedBody? best;
    double bestDist = double.infinity;

    for (final t in _tracks) {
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
      _setLockedTarget(best);
    }
    return best;
  }

  void lockTargetById(int id) {
    for (final t in _tracks) {
      if (t.id == id) {
        _setLockedTarget(t);
        return;
      }
    }
    _lockedTargetId = id;
  }

  void _setLockedTarget(DetectedBody target) {
    _lockedTargetId = target.id;
    _lockedCategory = target.category;
    _lockedSignature = target.faceSignature != null
        ? List<double>.from(target.faceSignature!)
        : null;
    _prevTargetDistMeters = target.estimatedDistanceMeters;
    _lastTargetEvalAt = null;
    _smoothedApproachMs = 0.0;
    _brakeLatchUntil = null;
  }

  void unlockTarget() {
    _lockedTargetId = null;
    _lockedCategory = null;
    _lockedSignature = null;
    _prevTargetDistMeters = null;
    _lastTargetEvalAt = null;
    _smoothedApproachMs = 0.0;
    _brakeLatchUntil = null;
    _lastForwardPitch = 0.0;
    _backingAccumMs = 0;
    _backingCooldownUntilMs = null;
    _lastFollowEvalMs = null;
  }

  void resetAll() {
    _tracks.clear();
    unlockTarget();
    _simLastStepAt = null;
  }

  /// Calcula comandos de voo para Follow Me (linha reta) ou Órbita visual.
  ///
  /// Regras do Follow Me (altitude sempre travada, `throttle = 0`):
  /// - **Distância mantida:** o drone NÃO avança nem recua por variações pequenas
  ///   (ruído de estimativa); ele só corrige quando a diferença passa da zona
  ///   morta (~0.75 m ou 22% da distância ajustada).
  /// - **Gira no eixo (yaw):** mantém a pessoa no centro da câmera, com o piso
  ///   mínimo para vencer a zona morta de guinada do L900.
  /// - **Ré quando ELA vem:** se a pessoa está se aproximando do drone, o drone
  ///   recua (pitch negativo) para devolver a distância ajustada — com o recuo
  ///   somado à guinada para continuar enquadrando.
  /// - **Freio somente em risco real:** distância menor que o piso de segurança.
  /// - **Ciclo de segurança da ré:** no máximo 5 s de ré a cada 8 s; depois o
  ///   drone trava a ré por 3 s (segura a distância) e avisa o piloto.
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
        statusLabel: 'Alvo fora de quadro — pairando na mesma altura',
      );
    }

    final currDist = target.estimatedDistanceMeters;

    if (_lastTargetEvalAt != null && _prevTargetDistMeters != null) {
      final dt = now.difference(_lastTargetEvalAt!).inMilliseconds / 1000.0;
      if (dt >= 0.03 && dt <= 1.0) {
        final instantApproach = (_prevTargetDistMeters! - currDist) / dt;
        _smoothedApproachMs =
            _smoothedApproachMs * 0.68 + instantApproach * 0.32;
      }
    }
    _lastTargetEvalAt = now;
    _prevTargetDistMeters = currDist;

    // 1. Giro no eixo (Yaw): mantém a pessoa centralizada no quadro.
    //    Piso mínimo de 0.20 para vencer a zona morta de guinada do L900.
    final errX = target.centerX - 0.5;
    final inYawDeadband = errX.abs() <= 0.03;
    double yawCmd = 0.0;
    if (!inYawDeadband) {
      final rawYaw = errX * 1.70;
      yawCmd = (errX.sign * math.max(0.20, rawYaw.abs())).clamp(-0.70, 0.70);
    }

    // 2. Altitude travada (throttle = 0): mantém a altura atual do drone.
    const double throttleCmd = 0.0;

    // 3. Controle longitudinal (Pitch) com zona morta real e ré quando ela vem.
    final safetyFloorMeters = math.min(1.35, targetDistanceMeters * 0.68);
    // Avançar exige afastamento real; recuar é mais sensível (segurança).
    final deadband = math.max(0.75, targetDistanceMeters * 0.22);
    final backwardDeadband = math.max(0.40, targetDistanceMeters * 0.10);
    final distErr = currDist - targetDistanceMeters;
    // "Vindo na direção do drone": fechamento forte OU já colou na distância.
    final closingTowardDrone = _smoothedApproachMs > 0.45;
    // Condição "pessoa vem na direção do drone".
    final wantsBackingUp = currDist >= safetyFloorMeters &&
        ((distErr < -backwardDeadband) ||
            (closingTowardDrone && distErr < 0.45) ||
            (_smoothedApproachMs > 0.90 && distErr < 0.75));

    final nowMs = now.millisecondsSinceEpoch;

    // Limite de ré (duty cycle): no máximo 5 s de ré a cada 8 s. Depois disso o
    // drone trava a ré por 3 s e só segura a distância — proteção contra recuar
    // sem fim se a pessoa continuar caminhando na direção dele.
    if (wantsBackingUp) {
      if (_backingAccumMs == 0 || _lastFollowEvalMs == null) {
        // inicio do ciclo
      }
      final elapsed = _lastFollowEvalMs == null
          ? 0
          : (nowMs - _lastFollowEvalMs!).clamp(0, 500);
      if (_backingCooldownUntilMs != null && nowMs < _backingCooldownUntilMs!) {
        // em cooldown: não recua
      } else {
        _backingCooldownUntilMs = null;
        _backingAccumMs += elapsed;
        if (_backingAccumMs >= 5000) {
          _backingAccumMs = 0;
          _backingCooldownUntilMs = nowMs + 3000;
        }
      }
    } else {
      // sem intenção de ré: esfria o acumulador (recupera 1s de ré por 2s livre)
      final elapsed = _lastFollowEvalMs == null
          ? 0
          : (nowMs - _lastFollowEvalMs!).clamp(0, 500);
      _backingAccumMs = math.max(0, _backingAccumMs - elapsed ~/ 2);
      if (_backingCooldownUntilMs != null && nowMs >= _backingCooldownUntilMs!) {
        _backingCooldownUntilMs = null;
      }
    }
    _lastFollowEvalMs = nowMs;

    final retreatBlocked = wantsBackingUp &&
        _backingCooldownUntilMs != null &&
        nowMs < _backingCooldownUntilMs!;
    final holdingAfterMaxRetreat = retreatBlocked && distErr < 0;
    final activeBacking = wantsBackingUp && !retreatBlocked;

    double pitchCmd = 0.0;
    bool braking = false;

    if (currDist < safetyFloorMeters) {
      // Proteção anticolisão: alvo praticamente encostando.
      braking = true;
      pitchCmd =
          ((currDist - safetyFloorMeters) * 0.45 - 0.22).clamp(-0.60, -0.24);
      _brakeLatchUntil = now.add(const Duration(milliseconds: 220));
    } else if (activeBacking) {
      // A pessoa veio na direção do drone: ré proporcional ao fechamento,
      // sempre somada à guinada para continuar com ela no centro do quadro.
      _brakeLatchUntil = null;
      final reserve = (targetDistanceMeters - distErr).clamp(
        deadband,
        targetDistanceMeters,
      );
      final proportional = ((currDist - reserve) * 0.42).abs();
      // Soma o embalo: se estávamos avançando, a ré precisa ser mais firme.
      final bySpeed =
          _smoothedApproachMs * 0.20 + (_lastForwardPitch > 0.14 ? 0.06 : 0.0);
      pitchCmd =
          -(math.max(0.22, math.max(proportional, bySpeed))).clamp(0.22, 0.60);
    } else if (distErr < -(backwardDeadband + 0.15) &&
        _smoothedApproachMs > 0.25) {
      // Colou no drone e continua vindo: ré curta para reabrir a distância.
      _brakeLatchUntil = null;
      pitchCmd = (-0.22 - _smoothedApproachMs * 0.12).clamp(-0.55, -0.22);
    } else if (_brakeLatchUntil != null &&
        now.isBefore(_brakeLatchUntil!) &&
        distErr <= 0.35) {
      braking = true;
      pitchCmd = -0.22;
    } else if (distErr > deadband) {
      // Pessoa se afastou de verdade: avança com piso para vencer a zona morta.
      _brakeLatchUntil = null;
      double forward =
          (0.24 + (distErr - deadband) * 0.16).clamp(0.24, 0.68);
      if (errX.abs() > 0.28) {
        forward = (forward * 0.65).clamp(0.18, 0.48);
      }
      if (_smoothedApproachMs > 0.50 && distErr < 2.2) {
        forward = (forward - _smoothedApproachMs * 0.15).clamp(0.0, 0.68);
      }
      pitchCmd = forward;
    } else {
      // Distância mantida dentro da zona morta: só enquadra (yaw), sem ré/avanço.
      _brakeLatchUntil = null;
      pitchCmd = 0.0;
    }

    _lastForwardPitch = pitchCmd > 0 ? pitchCmd : 0.0;

    final kindLabel = target.category == TrackTargetCategory.car ? 'carro' : 'alvo';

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
        isBackingUp: pitchCmd < 0 && !braking,
        targetVisible: true,
        estimatedDistanceMeters: currDist,
        approachSpeedMs: _smoothedApproachMs,
        statusLabel: braking
            ? 'Órbita ${targetDistanceMeters.round()}m • FREANDO!'
            : 'Orbitando $kindLabel a ${currDist.toStringAsFixed(1)}m (altura fixa)',
      );
    }

    return VisualTrackGuidance(
      command: ControlInput(
        roll: 0.0,
        pitch: pitchCmd,
        throttle: throttleCmd,
        yaw: yawCmd,
      ),
      isBraking: braking,
      isBackingUp: pitchCmd < 0 && !braking,
      targetVisible: true,
      estimatedDistanceMeters: currDist,
      approachSpeedMs: _smoothedApproachMs,
      statusLabel: braking
          ? 'FREANDO p/ não bater (${currDist.toStringAsFixed(1)}m)'
          : (pitchCmd < -0.05
              ? 'Dando ré: $kindLabel vindo (${currDist.toStringAsFixed(1)}m -> ${targetDistanceMeters.round()}m)'
              : (holdingAfterMaxRetreat
                  ? 'Ré máxima atingida — afaste-se do drone (${currDist.toStringAsFixed(1)}m)'
                  : (pitchCmd > 0.05
                      ? 'Seguindo $kindLabel em linha reta (${currDist.toStringAsFixed(1)}m -> ${targetDistanceMeters.round()}m)'
                      : (inYawDeadband
                          ? 'Centralizado em $kindLabel a ${currDist.toStringAsFixed(1)}m (altura fixa)'
                          : 'Centralizando $kindLabel a ${currDist.toStringAsFixed(1)}m (altura fixa)')))),
    );
  }
}

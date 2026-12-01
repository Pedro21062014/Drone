import 'visual_body_tracker.dart';

/// Ação que o drone está executando no Follow Me / Órbita visual.
enum FollowActionKind {
  seekingTarget, // procurando/aguardando o alvo aparecer
  centering, // alvo no centro: só enquadrando/segurando
  turningRight, // girando no eixo para a direita
  turningLeft, // girando no eixo para a esquerda
  following, // avançando atrás da pessoa
  backingUp, // dando ré: pessoa veio na direção do drone
  holding, // segurando a distância (sem avançar nem recuar)
  braking, // freio de proteção (alvo muito perto)
  pilotOverride, // piloto assumiu os sticks
  orbiting, // órbita em torno do alvo
  stopped, // follow encerrado / parado
}

extension FollowActionKindLabel on FollowActionKind {
  String get label {
    switch (this) {
      case FollowActionKind.seekingTarget:
        return 'Procurando alvo';
      case FollowActionKind.centering:
        return 'Centralizando alvo';
      case FollowActionKind.turningRight:
        return 'Girando à direita';
      case FollowActionKind.turningLeft:
        return 'Girando à esquerda';
      case FollowActionKind.following:
        return 'Seguindo a pessoa';
      case FollowActionKind.backingUp:
        return 'Dando ré (afastando da pessoa)';
      case FollowActionKind.holding:
        return 'Mantendo distância';
      case FollowActionKind.braking:
        return 'FREANDO (alvo muito perto)';
      case FollowActionKind.pilotOverride:
        return 'Piloto no controle (manual)';
      case FollowActionKind.orbiting:
        return 'Orbitando o alvo';
      case FollowActionKind.stopped:
        return 'Follow Me parado';
    }
  }

  String get shortLabel {
    switch (this) {
      case FollowActionKind.seekingTarget:
        return 'SEM ALVO';
      case FollowActionKind.centering:
        return 'CENTRALIZANDO';
      case FollowActionKind.turningRight:
        return 'GIRANDO →';
      case FollowActionKind.turningLeft:
        return 'GIRANDO ←';
      case FollowActionKind.following:
        return 'SEGUINDO';
      case FollowActionKind.backingUp:
        return 'RÉ';
      case FollowActionKind.holding:
        return 'MANTENDO';
      case FollowActionKind.braking:
        return 'FREANDO';
      case FollowActionKind.pilotOverride:
        return 'MANUAL';
      case FollowActionKind.orbiting:
        return 'ORBITANDO';
      case FollowActionKind.stopped:
        return 'PARADO';
    }
  }

  bool get isBacking => this == FollowActionKind.backingUp;
  bool get isFollowing => this == FollowActionKind.following;
  bool get isDanger =>
      this == FollowActionKind.braking || this == FollowActionKind.backingUp;
}

/// Uma linha do log de acompanhamento (aparece no app durante o Follow Me).
class FollowLogEntry {
  final DateTime at;
  final FollowActionKind kind;
  final double distanceMeters;
  final double targetDistanceMeters;
  final double yawCommand;
  final double pitchCommand;
  final double approachSpeedMs;
  final String message;

  const FollowLogEntry({
    required this.at,
    required this.kind,
    required this.distanceMeters,
    required this.targetDistanceMeters,
    required this.yawCommand,
    required this.pitchCommand,
    required this.approachSpeedMs,
    required this.message,
  });

  String get timeLabel {
    final h = at.hour.toString().padLeft(2, '0');
    final m = at.minute.toString().padLeft(2, '0');
    final s = at.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  Map<String, dynamic> toJson() => {
        'at': at.toIso8601String(),
        'kind': kind.name,
        'dist': distanceMeters,
        'target': targetDistanceMeters,
        'yaw': yawCommand,
        'pitch': pitchCommand,
        'approachMs': approachSpeedMs,
        'msg': message,
      };
}

/// Gera o "texto do que está fazendo" e mantém o histórico do acompanhamento.
///
/// Usado pelo [DroneController] a cada ciclo de controle (20 Hz), mas só grava
/// uma linha nova quando a AÇÃO muda, quando há um evento relevante (ré/freio) ou
/// a cada 3 s (heartbeat com a distância atual) — o log fica legível.
class FollowActivityLog {
  static const int maxEntries = 120;
  static const Duration heartbeat = Duration(seconds: 3);

  final List<FollowLogEntry> _entries = [];
  FollowActionKind? _currentKind;
  FollowLogEntry? _current;
  DateTime? _lastEntryAt;
  int _segments = 0;

  List<FollowLogEntry> get entries => List.unmodifiable(_entries);
  FollowLogEntry? get current => _current;
  FollowActionKind? get currentKind => _currentKind;
  /// Quantas ações diferentes já aconteceram nesta sessão de Follow.
  int get segmentCount => _segments;

  String get headline => _current?.message ?? 'Follow Me parado';

  void clear() {
    _entries.clear();
    _current = null;
    _currentKind = null;
    _lastEntryAt = null;
    _segments = 0;
  }

  /// Registra o estado atual do acompanhamento. Devolve `true` quando uma
  /// entrada NOVA entrou no log (para a UI avisar/notificar).
  bool record({
    required VisualTrackGuidance guidance,
    required double targetDistanceMeters,
    required DateTime now,
    bool pilotOverride = false,
    bool orbit = false,
    bool running = true,
    bool simulator = false,
  }) {
    if (!running) {
      _current = null;
      _currentKind = null;
      if (_entries.isNotEmpty &&
          _entries.last.kind != FollowActionKind.stopped) {
        _entries.add(
          FollowLogEntry(
            at: now,
            kind: FollowActionKind.stopped,
            distanceMeters: 0,
            targetDistanceMeters: 0,
            yawCommand: 0,
            pitchCommand: 0,
            approachSpeedMs: 0,
            message: 'Follow Me encerrado',
          ),
        );
        _trim();
      }
      return false;
    }

    final kind = classify(
      guidance: guidance,
      pilotOverride: pilotOverride,
      orbit: orbit,
    );
    final dist = guidance.estimatedDistanceMeters ?? 0.0;
    final target = targetDistanceMeters;
    final message = describe(
      kind: kind,
      distanceMeters: dist,
      targetDistanceMeters: target,
      approachSpeedMs: guidance.approachSpeedMs,
      simulator: simulator,
    );

    final entry = FollowLogEntry(
      at: now,
      kind: kind,
      distanceMeters: dist,
      targetDistanceMeters: target,
      yawCommand: guidance.command.yaw,
      pitchCommand: guidance.command.pitch,
      approachSpeedMs: guidance.approachSpeedMs,
      message: message,
    );
    _current = entry;

    final changed = kind != _currentKind;
    final heartbeatDue =
        _lastEntryAt == null || now.difference(_lastEntryAt!) >= heartbeat;
    // Ré e freio são eventos de segurança: sempre registram.
    final safetyEvent = kind.isBacking || kind == FollowActionKind.braking;

    if (changed || heartbeatDue || safetyEvent) {
      // Heartbeat só entra se algo mudou (ação ou distância > 0,15 m); ré e
      // freio são registrados sempre.
      final last = _entries.isEmpty ? null : _entries.last;
      final sameKindAsLast = last != null && last.kind == kind;
      final duplicate = sameKindAsLast &&
          !safetyEvent &&
          (last.distanceMeters - dist).abs() < 0.15;
      if (!duplicate) {
        _entries.add(entry);
        if (changed) _segments++;
        _trim();
      }
      _lastEntryAt = now;
      if (changed) _currentKind = kind;
      return changed || safetyEvent;
    }
    _currentKind = kind;
    return false;
  }

  void _trim() {
    while (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
  }

  /// Classifica a ação a partir do comando calculado.
  static FollowActionKind classify({
    required VisualTrackGuidance guidance,
    bool pilotOverride = false,
    bool orbit = false,
  }) {
    if (!guidance.targetVisible) return FollowActionKind.seekingTarget;
    if (pilotOverride) return FollowActionKind.pilotOverride;
    if (guidance.isBraking) return FollowActionKind.braking;
    if (guidance.isBackingUp) return FollowActionKind.backingUp;
    if (orbit) return FollowActionKind.orbiting;

    final yaw = guidance.command.yaw;
    final pitch = guidance.command.pitch;
    if (pitch > 0.05) return FollowActionKind.following;
    if (yaw.abs() > 0.05) {
      return yaw > 0
          ? FollowActionKind.turningRight
          : FollowActionKind.turningLeft;
    }
    return FollowActionKind.holding;
  }

  /// Texto em português do que o drone está fazendo AGORA.
  static String describe({
    required FollowActionKind kind,
    required double distanceMeters,
    required double targetDistanceMeters,
    required double approachSpeedMs,
    bool simulator = false,
  }) {
    final d = distanceMeters.toStringAsFixed(1);
    final t = targetDistanceMeters.toStringAsFixed(1);
    final closing = approachSpeedMs.toStringAsFixed(1);
    final sim = simulator ? ' [simulador]' : '';
    switch (kind) {
      case FollowActionKind.seekingTarget:
        return 'Não estou vendo o alvo — pairando e aguardando aparecer no quadro$sim';
      case FollowActionKind.centering:
      case FollowActionKind.holding:
        return 'Mantendo $d m (ajuste $t m) — sem avançar nem recuar, só girando se precisar$sim';
      case FollowActionKind.turningRight:
        return 'Girando à DIREITA para recolocar a pessoa no centro ($d m de $t m)$sim';
      case FollowActionKind.turningLeft:
        return 'Girando à ESQUERDA para recolocar a pessoa no centro ($d m de $t m)$sim';
      case FollowActionKind.following:
        return 'Seguindo a pessoa: avançando porque ela se afastou ($d m de $t m)$sim';
      case FollowActionKind.backingUp:
        return 'DANDO RÉ para me afastar da pessoa que veio na minha direção '
            '(fechando $closing m/s, $d m de $t m)$sim';
      case FollowActionKind.braking:
        return 'FREANDO: alvo muito perto ($d m). Recuando para não colidir$sim';
      case FollowActionKind.pilotOverride:
        return 'Você assumiu os comandos — Follow Me pausado enquanto os sticks estiverem em uso$sim';
      case FollowActionKind.orbiting:
        return 'Orbitando o alvo a $d m com altitude travada$sim';
      case FollowActionKind.stopped:
        return 'Follow Me parado$sim';
    }
  }

  /// Atalho: linha do tempo pronta para exportar/exibir (mais antiga primeiro).
  String toPlainText() {
    final buf = StringBuffer();
    for (final e in _entries) {
      buf.writeln('${e.timeLabel}  ${e.kind.shortLabel.padRight(12)} ${e.message}');
    }
    return buf.toString();
  }

  /// Distância média registrada nas últimas [count] entradas (para resumo).
  double averageDistance({int count = 20}) {
    final list = _entries.where((e) => e.distanceMeters > 0).toList();
    if (list.isEmpty) return 0.0;
    final slice = list.length <= count
        ? list
        : list.sublist(list.length - count);
    final sum = slice.fold<double>(0.0, (a, e) => a + e.distanceMeters);
    return sum / slice.length;
  }

  /// Percentual do tempo recente em ré (transparência para o piloto).
  double backingRatio({int count = 60}) {
    final list = _entries.length <= count
        ? _entries
        : _entries.sublist(_entries.length - count);
    if (list.isEmpty) return 0.0;
    final backing = list.where((e) => e.kind.isBacking).length;
    return backing / list.length;
  }
}

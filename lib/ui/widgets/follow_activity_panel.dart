import 'package:flutter/material.dart';

import '../../core/managers/follow_activity_log.dart';
import '../../core/theme/dji_theme.dart';

/// Painel ao vivo do Follow Me: mostra EM TEXTO o que o drone está fazendo
/// agora (dando ré, seguindo, girando, freando…) e o histórico de cada ação
/// registrada durante o acompanhamento.
class FollowActivityPanel extends StatelessWidget {
  final FollowActivityLog log;
  final bool running;
  final bool compact;
  final VoidCallback? onClose;

  const FollowActivityPanel({
    super.key,
    required this.log,
    required this.running,
    this.compact = false,
    this.onClose,
  });

  static Color colorFor(FollowActionKind kind) {
    switch (kind) {
      case FollowActionKind.backingUp:
        return DjiTheme.djiYellow;
      case FollowActionKind.braking:
        return DjiTheme.djiRed;
      case FollowActionKind.following:
        return DjiTheme.djiGreen;
      case FollowActionKind.turningLeft:
      case FollowActionKind.turningRight:
        return DjiTheme.primaryBlue;
      case FollowActionKind.holding:
      case FollowActionKind.centering:
        return const Color(0xFF8ED6FF);
      case FollowActionKind.pilotOverride:
        return DjiTheme.djiOrange;
      case FollowActionKind.seekingTarget:
        return Colors.white54;
      case FollowActionKind.orbiting:
        return const Color(0xFFB388FF);
      case FollowActionKind.stopped:
        return Colors.white38;
    }
  }

  static IconData iconFor(FollowActionKind kind) {
    switch (kind) {
      case FollowActionKind.seekingTarget:
        return Icons.search_off;
      case FollowActionKind.centering:
        return Icons.center_focus_strong;
      case FollowActionKind.turningRight:
        return Icons.turn_right;
      case FollowActionKind.turningLeft:
        return Icons.turn_left;
      case FollowActionKind.following:
        return Icons.arrow_forward;
      case FollowActionKind.backingUp:
        return Icons.keyboard_return;
      case FollowActionKind.holding:
        return Icons.pause_circle_outline;
      case FollowActionKind.braking:
        return Icons.front_hand;
      case FollowActionKind.pilotOverride:
        return Icons.pan_tool_alt;
      case FollowActionKind.orbiting:
        return Icons.threesixty;
      case FollowActionKind.stopped:
        return Icons.stop_circle;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = log.current;
    final entries = log.entries.reversed.take(compact ? 5 : 40).toList();
    final accent = current == null
        ? Colors.white54
        : colorFor(current.kind);

    return Container(
      width: compact ? 280 : 330,
      constraints: BoxConstraints(maxHeight: compact ? 218 : 320),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: DjiTheme.hudGlassStrong,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.65)),
        boxShadow: const [
          BoxShadow(color: Colors.black54, blurRadius: 12, offset: Offset(0, 4)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(iconFor(current?.kind ?? FollowActionKind.stopped),
                  size: 16, color: accent),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Follow Me — o que estou fazendo',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
              if (onClose != null)
                GestureDetector(
                  onTap: onClose,
                  child: const Icon(Icons.close, size: 15, color: Colors.white54),
                ),
            ],
          ),
          const SizedBox(height: 6),

          // Estado atual em destaque
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: accent.withValues(alpha: 0.5)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(iconFor(current?.kind ?? FollowActionKind.stopped),
                    size: 18, color: accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (current?.kind ?? FollowActionKind.stopped).shortLabel,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          color: accent,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        current?.message ??
                            (running
                                ? 'Iniciando acompanhamento…'
                                : 'Follow Me parado'),
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white, height: 1.3),
                      ),
                      if (current != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'dist ${current.distanceMeters.toStringAsFixed(1)} m • '
                          'ajuste ${current.targetDistanceMeters.toStringAsFixed(1)} m • '
                          'yaw ${current.yawCommand.toStringAsFixed(2)} • '
                          'pitch ${current.pitchCommand.toStringAsFixed(2)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 9, color: DjiTheme.textSecondary),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 8),
          Row(
            children: [
              const Text('LOG DO SEGUIMENTO',
                  style: TextStyle(
                      fontSize: 9.5,
                      letterSpacing: 0.6,
                      color: DjiTheme.textSecondary,
                      fontWeight: FontWeight.w700)),
              const Spacer(),
              Flexible(
                child: Text(
                  '${log.entries.length} registros • ${log.segmentCount} ações',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                      fontSize: 9, color: DjiTheme.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Flexible(
            child: entries.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Nenhum registro ainda. Inicie o Follow Me para ver cada ação.',
                      style: TextStyle(
                          fontSize: 10.5, color: DjiTheme.textSecondary),
                    ),
                  )
                : ListView.builder(
                    reverse: false,
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: entries.length,
                    itemBuilder: (ctx, i) {
                      final e = entries[i];
                      final c = colorFor(e.kind);
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.timeLabel,
                              style: const TextStyle(
                                  fontSize: 9.5, color: Colors.white38),
                            ),
                            const SizedBox(width: 6),
                            Icon(iconFor(e.kind), size: 11, color: c),
                            const SizedBox(width: 4),
                            SizedBox(
                              width: 74,
                              child: Text(
                                e.kind.shortLabel,
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: c,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                e.kind.isBacking || e.kind == FollowActionKind.braking
                                    ? e.message
                                    : '${e.distanceMeters.toStringAsFixed(1)} m '
                                        '(ajuste ${e.targetDistanceMeters.toStringAsFixed(1)} m)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 9.5,
                                    color: Colors.white70,
                                    height: 1.2),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Faixa fina exibida sempre que o Follow Me está ativo (sem abrir o painel).
class FollowStatusStrip extends StatelessWidget {
  final FollowActivityLog log;
  final VoidCallback? onTap;

  const FollowStatusStrip({super.key, required this.log, this.onTap});

  /// Versão curta do texto para caber na faixa do HUD.
  static String shortHeadline(FollowActivityLog log) {
    final e = log.current;
    if (e == null) return 'Follow Me';
    final d = e.distanceMeters.toStringAsFixed(1);
    switch (e.kind) {
      case FollowActionKind.backingUp:
        return 'RÉ — afastando da pessoa ($d m)';
      case FollowActionKind.following:
        return 'Seguindo a pessoa ($d m)';
      case FollowActionKind.braking:
        return 'FREANDO — muito perto ($d m)';
      case FollowActionKind.turningLeft:
        return 'Girando à esquerda ($d m)';
      case FollowActionKind.turningRight:
        return 'Girando à direita ($d m)';
      case FollowActionKind.holding:
      case FollowActionKind.centering:
        return 'Mantendo $d m';
      case FollowActionKind.pilotOverride:
        return 'Manual — Follow pausado';
      case FollowActionKind.seekingTarget:
        return 'Procurando alvo';
      case FollowActionKind.orbiting:
        return 'Orbitando ($d m)';
      case FollowActionKind.stopped:
        return 'Follow Me parado';
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = log.current;
    final kind = current?.kind ?? FollowActionKind.seekingTarget;
    final accent = FollowActivityPanel.colorFor(kind);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xE60D1119),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accent.withValues(alpha: 0.75)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(FollowActivityPanel.iconFor(kind), size: 13, color: accent),
            const SizedBox(width: 5),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150),
                child: Text(
                    shortHeadline(log),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: accent),
                ),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.list_alt, size: 11, color: Colors.white54),
          ],
        ),
      ),
    );
  }
}

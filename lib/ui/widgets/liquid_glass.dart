import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// "Liquid Glass" (estilo iOS 26): vidro líquido com desfoque real do fundo,
/// brilho especular no topo, borda interna luminosa e sombra suave.
///
/// Só é usado no iPhone (`Platform.isIOS`) — no Android o app continua com os
/// componentes Material escuros do DJI Fly.
class LiquidGlass extends StatelessWidget {
  final Widget child;
  final double blur;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color tint;
  final double opacity;
  final bool interactive;

  const LiquidGlass({
    super.key,
    required this.child,
    this.blur = 22,
    this.radius = 22,
    this.padding = EdgeInsets.zero,
    this.tint = const Color(0x1AFFFFFF),
    this.opacity = 0.32,
    this.interactive = false,
  });

  static bool get isAvailablePlatform => Platform.isIOS;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xF21A1E27),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: Colors.white12),
        ),
        child: Padding(padding: padding, child: child),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.white.withValues(alpha: opacity),
                Colors.white.withValues(alpha: opacity * 0.35),
                tint,
              ],
            ),
            border: Border.all(
              color: Colors.white.withValues(alpha: interactive ? 0.55 : 0.30),
              width: 1.0,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                blurRadius: 24,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Stack(
            children: [
              // Reflexo especular diagonal (a "assinatura" do Liquid Glass).
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(radius),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.center,
                        colors: [
                          Colors.white.withValues(alpha: 0.22),
                          Colors.white.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Padding(padding: padding, child: child),
            ],
          ),
        ),
      ),
    );
  }
}

/// Botão circular de vidro líquido, animação elástica ao tocar.
class LiquidGlassIconButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final Color iconColor;
  final String? tooltip;
  final bool active;

  const LiquidGlassIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.size = 46,
    this.iconColor = Colors.white,
    this.tooltip,
    this.active = false,
  });

  @override
  State<LiquidGlassIconButton> createState() => _LiquidGlassIconButtonState();
}

class _LiquidGlassIconButtonState extends State<LiquidGlassIconButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final btn = GestureDetector(
      onTapDown: widget.onPressed == null
          ? null
          : (_) => setState(() => _pressed = true),
      onTapCancel: widget.onPressed == null
          ? null
          : () => setState(() => _pressed = false),
      onTapUp: widget.onPressed == null
          ? null
          : (_) {
              setState(() => _pressed = false);
              widget.onPressed!();
            },
      child: AnimatedScale(
        scale: _pressed ? 0.90 : 1.0,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutBack,
        child: LiquidGlass(
          radius: widget.size / 2,
          blur: 18,
          opacity: widget.active ? 0.55 : 0.30,
          child: SizedBox(
            width: widget.size,
            height: widget.size,
            child: Icon(
              widget.icon,
              color: widget.active ? const Color(0xFF8ED6FF) : widget.iconColor,
              size: widget.size * 0.46,
            ),
          ),
        ),
      ),
    );
    if (widget.tooltip == null) return btn;
    return Tooltip(message: widget.tooltip!, child: btn);
  }
}

/// Barra segmentada de vidro líquido com indicador deslizante animado.
/// Usada no lugar do `SegmentedButton` Material apenas no iPhone.
class LiquidGlassSegmentedBar<T> extends StatelessWidget {
  /// Rótulo opcional exibido acima da barra (ex: título da seção).
  final String? header;
  final List<({T value, String label, IconData icon})> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  final double height;

  const LiquidGlassSegmentedBar({
    super.key,
    this.header,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.height = 62,
  });

  @override
  Widget build(BuildContext context) {
    final index = segments.indexWhere((s) => s.value == selected);
    return LayoutBuilder(
      builder: (context, constraints) {
        final segW = constraints.maxWidth / segments.length;
        return SizedBox(
          height: height,
          child: LiquidGlass(
            radius: height / 2,
            blur: 26,
            opacity: 0.30,
            child: Stack(
              children: [
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  left: segW * (index < 0 ? 0 : index) + 5,
                  top: 5,
                  bottom: 5,
                  width: segW - 10,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular((height - 10) / 2),
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x99FFFFFF), Color(0x33FFFFFF)],
                      ),
                      border: Border.all(color: const Color(0x8CFFFFFF)),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x40FFFFFF),
                          blurRadius: 12,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
                Row(
                  children: segments.map((s) {
                    final active = s.value == selected;
                    return Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onChanged(s.value),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              s.icon,
                              size: 18,
                              color: active
                                  ? const Color(0xFF0B1220)
                                  : Colors.white70,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              s.label,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight:
                                    active ? FontWeight.w700 : FontWeight.w500,
                                color: active
                                    ? const Color(0xFF0B1220)
                                    : Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

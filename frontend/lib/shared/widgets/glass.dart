import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart' hide Text;

import '../../app/theme.dart';

/// Soft colour backdrop behind every screen in the Glass theme: a gradient
/// with a few large, blurred colour glows for the frosted panels to show.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final glass = GlassStyle.of(context);
    if (!glass.enabled) return child;
    final b = glass.blobs;
    Widget glow(Alignment at, Color c, double size) => Align(
          alignment: at,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [c.withValues(alpha: glass.dark ? 0.45 : 0.55), c.withValues(alpha: 0)]),
            ),
          ),
        );
    return Stack(children: [
      Positioned.fill(
        child: ExcludeSemantics(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: glass.backdrop),
            ),
            child: Stack(children: [
              glow(const Alignment(-1.2, -0.75), b[0], 420),
              glow(const Alignment(1.3, -0.1), b[1], 380),
              glow(const Alignment(-0.6, 1.2), b[2], 440),
            ]),
          ),
        ),
      ),
      child,
    ]);
  }
}

/// A frosted pane: blurs what is behind it, with a light rim and a faint
/// sheen at the top. Plain [color] in the other themes.
class GlassPanel extends StatelessWidget {
  const GlassPanel({super.key, required this.child, required this.color, this.radius = BorderRadius.zero});

  final Widget child;

  /// The colour used outside the Glass theme.
  final Color color;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    final glass = GlassStyle.of(context);
    if (!glass.enabled) return Material(color: color, borderRadius: radius, child: child);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: glass.fill,
            border: Border.all(color: glass.edge, width: 1.2),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.white.withValues(alpha: glass.dark ? 0.08 : 0.35), Colors.white.withValues(alpha: 0)],
                stops: const [0, 0.6],
              ),
            ),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ),
    );
  }
}

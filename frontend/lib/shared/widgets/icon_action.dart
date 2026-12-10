import 'package:flutter/material.dart' hide Text;

import '../../core/l10n/l10n.dart';

/// A round icon-only button, like a phone camera's controls. The label is
/// not shown, but screen readers read it and a long press shows it.
class IconAction extends StatelessWidget {
  const IconAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.primary = false,
    this.size = 60,
    this.semanticHint,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  /// Filled, for the main action; otherwise outlined.
  final bool primary;
  final double size;
  final String? semanticHint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final style = IconButton.styleFrom(
      fixedSize: Size.square(size),
      minimumSize: Size.square(size),
      shape: const CircleBorder(),
      backgroundColor: primary ? scheme.primary : scheme.surface,
      foregroundColor: primary ? scheme.onPrimary : scheme.primary,
      disabledBackgroundColor: primary ? scheme.onSurface.withValues(alpha: 0.12) : scheme.surface,
      disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
      side: primary
          ? null
          : BorderSide(color: enabled ? scheme.primary : scheme.onSurface.withValues(alpha: 0.2), width: 2),
      elevation: primary && enabled ? 3 : 0,
      shadowColor: scheme.shadow,
    );
    final name = context.tr(label);
    return Semantics(
      hint: semanticHint == null ? null : context.tr(semanticHint!),
      // The name is the button's label for screen readers; the tooltip
      // (long press) only shows it.
      child: Tooltip(
        message: name,
        excludeFromSemantics: true,
        child: IconButton(
          onPressed: onPressed,
          style: style,
          iconSize: size * 0.48,
          icon: Icon(icon, semanticLabel: name),
        ),
      ),
    );
  }
}

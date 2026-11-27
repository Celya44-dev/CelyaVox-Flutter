import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/app_theme.dart';

// ============================================================================
// Mise en forme de l'appelant (mêmes règles que l'écran natif CallActivity)
// ============================================================================

/// "Jean (101)" → ("Jean", "101") ; "101" → ("101", "") ; "" → (fallback, "").
(String, String) splitCaller(String display, {String fallback = 'Appel entrant'}) {
  final value = display.trim();
  if (value.isEmpty) return (fallback, '');
  final match = RegExp(r'^(.*\S)\s*\(([^()]+)\)$').firstMatch(value);
  if (match != null) return (match.group(1)!, match.group(2)!);
  return (value, '');
}

/// Initiales du nom ("Jean Dupont" → "JD"), vide si le texte n'est qu'un numéro.
String initialsOf(String name) {
  if (!name.contains(RegExp(r'[A-Za-zÀ-ÿ]'))) return '';
  return name
      .trim()
      .split(RegExp(r'\s+'))
      .map((w) => w.characters.firstWhere(
            (c) => RegExp(r'[A-Za-zÀ-ÿ]').hasMatch(c),
            orElse: () => '',
          ))
      .where((c) => c.isNotEmpty)
      .take(2)
      .join()
      .toUpperCase();
}

// ============================================================================
// Fonds et bandeaux
// ============================================================================

/// Fond plein écran en dégradé, comme l'écran d'appel natif.
class CallGradientBackground extends StatelessWidget {
  const CallGradientBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: CelyaColors.of(context).callGradient),
        child: child,
      ),
    );
  }
}

/// AppBar aux couleurs de la marque (dégradé), identique dans toutes les pages.
class CelyaAppBar extends StatelessWidget implements PreferredSizeWidget {
  const CelyaAppBar({super.key, required this.title, this.actions, this.leading});

  final Widget title;
  final List<Widget>? actions;
  final Widget? leading;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      title: title,
      actions: actions,
      leading: leading,
      flexibleSpace: DecoratedBox(
        decoration: BoxDecoration(gradient: CelyaColors.of(context).headerGradient),
      ),
    );
  }
}

// ============================================================================
// Avatars
// ============================================================================

/// Avatar rond : initiales du nom, ou icône si l'appelant n'est qu'un numéro.
/// [pulsing] ajoute les anneaux animés de l'écran d'appel natif.
class CallerAvatar extends StatefulWidget {
  const CallerAvatar({
    super.key,
    required this.name,
    this.size = 124,
    this.pulsing = false,
    this.onDarkBackground = true,
    this.icon = Icons.person,
  });

  final String name;
  final double size;
  final bool pulsing;

  /// true sur les fonds en dégradé (pages d'appel) : bordure claire.
  final bool onDarkBackground;
  final IconData icon;

  @override
  State<CallerAvatar> createState() => _CallerAvatarState();
}

class _CallerAvatarState extends State<CallerAvatar> with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(CallerAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulsing != widget.pulsing) _syncAnimation();
  }

  void _syncAnimation() {
    if (widget.pulsing) {
      _controller ??= AnimationController(vsync: this, duration: const Duration(milliseconds: 2000));
      _controller!.repeat();
    } else {
      _controller?.stop();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final initials = initialsOf(widget.name);
    final avatar = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: CelyaColors.of(context).avatar,
        border: widget.onDarkBackground
            ? Border.all(color: Colors.white.withValues(alpha: 0.35), width: size * 0.025)
            : null,
        boxShadow: widget.onDarkBackground
            ? [BoxShadow(color: Colors.black.withValues(alpha: 0.25), blurRadius: 12, offset: const Offset(0, 4))]
            : null,
      ),
      alignment: Alignment.center,
      child: initials.isNotEmpty
          ? Text(
              initials,
              style: TextStyle(
                color: Colors.white,
                fontSize: size * 0.34,
                fontWeight: FontWeight.w500,
              ),
            )
          : Icon(widget.icon, color: Colors.white, size: size * 0.45),
    );

    final controller = _controller;
    if (!widget.pulsing || controller == null) return avatar;

    // Deux anneaux décalés d'une demi-période, comme sur l'écran natif.
    return SizedBox(
      width: size * 1.6,
      height: size * 1.6,
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, child) {
          return Stack(
            alignment: Alignment.center,
            children: [
              for (final offset in const [0.0, 0.5])
                _ring(size, Curves.easeOut.transform((controller.value + offset) % 1.0)),
              child!,
            ],
          );
        },
        child: avatar,
      ),
    );
  }

  Widget _ring(double size, double t) {
    return Transform.scale(
      scale: 1 + 0.55 * t,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: 0.45 * (1 - t)),
        ),
      ),
    );
  }
}

/// Avatar + nom + numéro centrés, sur fond dégradé (pages d'appel).
/// [status] : ligne sous le numéro (ex. durée de l'appel).
class CallerHeader extends StatelessWidget {
  const CallerHeader({
    super.key,
    required this.name,
    required this.number,
    this.savedContactName,
    this.pulsing = false,
    this.status,
    this.avatarSize = 124,
  });

  final String name;
  final String number;
  final String? savedContactName;
  final bool pulsing;
  final String? status;
  final double avatarSize;

  @override
  Widget build(BuildContext context) {
    final displayName = savedContactName ?? name;
    final secondary = [
      if (savedContactName != null && savedContactName != name) name,
      if (number.isNotEmpty) number,
    ].join(' · ');
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        CallerAvatar(name: displayName, pulsing: pulsing, size: avatarSize),
        const SizedBox(height: 20),
        Text(
          displayName,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w500),
        ),
        if (secondary.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            secondary,
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 18),
          ),
        ],
        if (status != null) ...[
          const SizedBox(height: 10),
          Text(
            status!,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.75),
              fontSize: 16,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ],
    );
  }
}

/// Petit avatar pour les listes (contacts, historique).
class ListAvatar extends StatelessWidget {
  const ListAvatar({super.key, required this.name, this.icon = Icons.person, this.color});

  final String name;
  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final initials = initialsOf(name);
    return CircleAvatar(
      radius: 22,
      backgroundColor: color ?? CelyaColors.of(context).avatar,
      foregroundColor: Colors.white,
      child: initials.isNotEmpty
          ? Text(initials, style: const TextStyle(fontWeight: FontWeight.w600))
          : Icon(icon, size: 22),
    );
  }
}

// ============================================================================
// Boutons
// ============================================================================

/// Bouton rond plein (Répondre / Refuser / Raccrocher / Appeler) avec libellé.
class RoundCallButton extends StatelessWidget {
  const RoundCallButton({
    super.key,
    required this.icon,
    required this.color,
    required this.onPressed,
    this.label,
    this.size = 76,
    this.labelColor = Colors.white,
  });

  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;
  final String? label;
  final double size;
  final Color labelColor;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final button = Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Material(
        color: color,
        shape: const CircleBorder(),
        elevation: 6,
        shadowColor: color.withValues(alpha: 0.5),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon, color: Colors.white, size: size * 0.42),
          ),
        ),
      ),
    );
    if (label == null) return Semantics(button: true, child: button);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        const SizedBox(height: 12),
        Text(label!, style: TextStyle(color: labelColor, fontSize: 15)),
      ],
    );
  }
}

/// Bouton de commande pendant l'appel (muet, haut-parleur...), sur fond dégradé :
/// cercle translucide, blanc plein quand l'option est active.
class CallControlButton extends StatelessWidget {
  const CallControlButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: active ? Colors.white : Colors.white.withValues(alpha: 0.14),
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: SizedBox(
                width: 68,
                height: 68,
                child: Icon(icon, size: 30, color: active ? CelyaPalette.navy : Colors.white),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 13),
          ),
        ],
      ),
    );
  }
}

/// Titre de section dans les listes.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              letterSpacing: 0.8,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    );
  }
}

/// Message centré avec icône (liste vide, info...).
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message});

  final IconData icon;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primary.withValues(alpha: 0.12),
              ),
              child: Icon(icon, size: 42, color: scheme.primary),
            ),
            const SizedBox(height: 16),
            Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

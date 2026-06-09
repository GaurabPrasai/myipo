import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

// ── Tag chip ──────────────────────────────────────────────────────────────────
class TagChip extends StatelessWidget {
  final String label;
  final Color? color;
  final Color? bgColor;
  const TagChip({super.key, required this.label, this.color, this.bgColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor ?? context.appAccentLight,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(label, style: TextStyle(
        fontSize: 11, fontWeight: FontWeight.w600,
        color: color ?? context.appAccent, letterSpacing: 0.3,
      )),
    );
  }
}

// ── Status badge ──────────────────────────────────────────────────────────────
class StatusBadge extends StatelessWidget {
  final String label;
  final StatusType type;
  const StatusBadge({super.key, required this.label, required this.type});

  @override
  Widget build(BuildContext context) {
    final (Color fg, Color bg) = switch (type) {
      StatusType.success => (context.appSuccess,  context.appSuccessLight),
      StatusType.error   => (context.appError,    context.appErrorLight),
      StatusType.warning => (context.appWarning,  context.appWarningLight),
      StatusType.info    => (context.appAccent,   context.appAccentLight),
      StatusType.neutral => (context.appInkMuted, context.appSurfaceAlt),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(5)),
      child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
    );
  }
}
enum StatusType { success, error, warning, info, neutral }

// ── Section header ────────────────────────────────────────────────────────────
class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;
  const SectionHeader({super.key, required this.title, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Text(title.toUpperCase(), style: TextStyle(
        fontSize: 11, fontWeight: FontWeight.w700,
        letterSpacing: 1.0, color: context.appInkMuted,
      )),
      if (trailing != null) ...[const Spacer(), trailing!],
    ]);
  }
}

// ── Empty state ───────────────────────────────────────────────────────────────
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  const EmptyState({super.key, required this.icon, required this.title, this.subtitle, this.action});

  @override
  Widget build(BuildContext context) {
    return Center(child: Padding(
      padding: const EdgeInsets.all(40),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: context.appSurfaceAlt, shape: BoxShape.circle),
          child: Icon(icon, size: 32, color: context.appInkLight),
        ),
        const SizedBox(height: 16),
        Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: context.appInk),
          textAlign: TextAlign.center),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(subtitle!, style: TextStyle(fontSize: 14, color: context.appInkMuted), textAlign: TextAlign.center),
        ],
        if (action != null) ...[const SizedBox(height: 20), action!],
      ]),
    ));
  }
}

// ── Flat divider ──────────────────────────────────────────────────────────────
class FlatDivider extends StatelessWidget {
  final double indent;
  const FlatDivider({super.key, this.indent = 0});

  @override
  Widget build(BuildContext context) =>
      Divider(height: 1, thickness: 1, indent: indent, color: context.appBorder);
}

// ── App spinner ───────────────────────────────────────────────────────────────
class AppSpinner extends StatelessWidget {
  final double size;
  const AppSpinner({super.key, this.size = 20});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size, height: size,
    child: CircularProgressIndicator(strokeWidth: 2, color: context.appAccent),
  );
}

// ── Surface card (theme-aware) ────────────────────────────────────────────────
class SurfaceCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets? padding;
  final VoidCallback? onTap;
  const SurfaceCard({super.key, required this.child, this.padding, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.appSurface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: padding ?? const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: context.appBorder),
          ),
          child: child,
        ),
      ),
    );
  }
}

// ── Settings row ──────────────────────────────────────────────────────────────
class SettingsRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? iconColor;

  const SettingsRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(children: [
          Container(
            width: 34, height: 34,
            decoration: BoxDecoration(
              color: (iconColor ?? context.appAccent).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 18, color: iconColor ?? context.appAccent),
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: context.appInk)),
              if (subtitle != null)
                Text(subtitle!, style: TextStyle(fontSize: 12, color: context.appInkMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
            ],
          )),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!]
          else if (onTap != null)
            Icon(Icons.chevron_right_rounded, size: 18, color: context.appInkLight),
        ]),
      ),
    );
  }
}

// ── Avatar ────────────────────────────────────────────────────────────────────
class AppAvatar extends StatelessWidget {
  final String name;
  final double size;
  const AppAvatar({super.key, required this.name, this.size = 36});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size, height: size,
      decoration: BoxDecoration(color: context.appSurfaceAlt, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text(
        name.isNotEmpty ? name[0].toUpperCase() : '?',
        style: TextStyle(fontSize: size * 0.4, fontWeight: FontWeight.w700, color: context.appInk),
      ),
    );
  }
}

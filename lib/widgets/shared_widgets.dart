import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Maps a raw issue type string to a human-friendly display label.
String issueTypeLabel(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final normalized = trimmed.toUpperCase().replaceAll(RegExp(r'[\s_]+'), '_');
  return switch (normalized) {
    'IPO' => 'IPO',
    'FPO' => 'FPO',
    'RIGHT' || 'RIGHT_SHARE' => 'Right share',
    'DEBENTURE' => 'Debenture',
    'MUTUAL_FUND' => 'Mutual fund',
    _ => trimmed,
  };
}

/// Returns a short upper-case ticker symbol (max 5 chars), or initials of up to
/// 4 words of [companyName] when [symbol] is blank, or '?' if both are empty.
String issueSymbol(String symbol, String companyName) {
  final cleaned = symbol.trim().toUpperCase();
  if (cleaned.isNotEmpty) {
    return cleaned.length > 5 ? cleaned.substring(0, 5) : cleaned;
  }
  final words = companyName
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .take(4);
  final initials = words.map((w) => w[0].toUpperCase()).join();
  return initials.isNotEmpty ? initials : '?';
}

// ── Tag chip ──────────────────────────────────────────────────────────────────
class TagChip extends StatelessWidget {
  final String label;
  final Color? color;
  final Color? bgColor;
  final IconData? icon;
  const TagChip({
    super.key,
    required this.label,
    this.color,
    this.bgColor,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final fg = color ?? context.appAccent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor ?? context.appSurfaceAlt,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: fg,
                height: 1.1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Status badge ──────────────────────────────────────────────────────────────
class StatusBadge extends StatelessWidget {
  final String label;
  final StatusType type;
  final IconData? icon;
  const StatusBadge({
    super.key,
    required this.label,
    required this.type,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final (Color fg, Color bg) = switch (type) {
      StatusType.success => (context.appSuccess, context.appSuccessLight),
      StatusType.error => (context.appError, context.appErrorLight),
      StatusType.warning => (context.appWarning, context.appWarningLight),
      StatusType.info => (context.appAccent, context.appSurfaceAlt),
      StatusType.neutral => (context.appInkMuted, context.appSurfaceAlt),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: fg,
                height: 1.1,
              ),
            ),
          ),
        ],
      ),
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
    return Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: context.appInk,
              ),
            ),
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      ],
    );
  }
}

// ── Empty state ───────────────────────────────────────────────────────────────
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  final bool compact;
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.all(compact ? 20 : 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: compact ? 52 : 64,
              height: compact ? 52 : 64,
              decoration: BoxDecoration(
                color: context.appSurfaceAlt,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(
                icon,
                size: compact ? 24 : 28,
                color: context.appAccent,
              ),
            ),
            SizedBox(height: compact ? 12 : 16),
            Text(
              title,
              style: TextStyle(
                fontSize: compact ? 14 : 16,
                fontWeight: FontWeight.w600,
                color: context.appInk,
              ),
              textAlign: TextAlign.center,
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: context.appInkMuted,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
            if (action != null) ...[
              SizedBox(height: compact ? 14 : 20),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

// ── Flat divider ──────────────────────────────────────────────────────────────
class FlatDivider extends StatelessWidget {
  final double indent;
  final double endIndent;
  const FlatDivider({super.key, this.indent = 0, this.endIndent = 0});

  @override
  Widget build(BuildContext context) => Divider(
    height: 1,
    thickness: 1,
    indent: indent,
    endIndent: endIndent,
    color: context.appBorder,
  );
}

// ── App spinner ───────────────────────────────────────────────────────────────
class AppSpinner extends StatelessWidget {
  final double size;
  final Color? color;
  const AppSpinner({super.key, this.size = 20, this.color});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CircularProgressIndicator(
      strokeWidth: 2,
      strokeCap: StrokeCap.round,
      color: color ?? context.appAccent,
    ),
  );
}

// ── Surface card (theme-aware) ────────────────────────────────────────────────
class SurfaceCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets? padding;
  final VoidCallback? onTap;
  final Color? color;
  final Color? borderColor;
  final double radius;
  final bool elevated;

  const SurfaceCard({
    super.key,
    required this.child,
    this.padding,
    this.onTap,
    this.color,
    this.borderColor,
    this.radius = 18,
    this.elevated = false,
  });

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    return Container(
      decoration: BoxDecoration(
        color: color ?? context.appSurface,
        borderRadius: br,
        border: Border.all(color: borderColor ?? context.appBorder),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: br,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: br,
          child: Padding(
            padding: padding ?? const EdgeInsets.all(16),
            child: child,
          ),
        ),
      ),
    );
  }
}

// ── Hero card ─────────────────────────────────────────────────────────────────
class HeroCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets? padding;
  final VoidCallback? onTap;
  final double radius;

  const HeroCard({
    super.key,
    required this.child,
    this.padding,
    this.onTap,
    this.radius = 22,
  });

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    return Material(
      color: context.appHero,
      borderRadius: br,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: br,
        splashColor: context.appHeroInk.withValues(alpha: 0.12),
        highlightColor: context.appHeroInk.withValues(alpha: 0.06),
        child: Padding(
          padding: padding ?? const EdgeInsets.all(18),
          child: child,
        ),
      ),
    );
  }
}

// ── Symbol tile ───────────────────────────────────────────────────────────────
class SymbolTile extends StatelessWidget {
  final String text;
  final double size;

  const SymbolTile({super.key, required this.text, this.size = 38});

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: context.appSurfaceAlt,
          borderRadius: BorderRadius.circular(12),
        ),
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            text,
            maxLines: 1,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: context.appAccent,
              height: 1.0,
            ),
          ),
        ),
      ),
    );
  }
}

// ── Check mark ────────────────────────────────────────────────────────────────
class CheckMark extends StatelessWidget {
  final bool selected;
  final bool enabled;
  final double size;

  const CheckMark({
    super.key,
    required this.selected,
    this.enabled = true,
    this.size = 22,
  });

  @override
  Widget build(BuildContext context) {
    final isSelected = selected && enabled;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: isSelected ? context.appButton : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: isSelected
              ? null
              : Border.all(
                  color: enabled
                      ? context.appControlOutline
                      : context.appControlOutline.withValues(alpha: 0.45),
                  width: 1.6,
                ),
        ),
        alignment: Alignment.center,
        child: isSelected
            ? Icon(
                Icons.check_rounded,
                size: size * 0.68,
                color: context.appOnButton,
              )
            : null,
      ),
    );
  }
}

// ── Soft button ───────────────────────────────────────────────────────────────
class SoftButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;

  const SoftButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final fg = enabled
        ? context.appAccent
        : context.appAccent.withValues(alpha: 0.45);
    return SizedBox(
      width: double.infinity,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Material(
          color: context.appSurfaceAlt,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: fg),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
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
    final tint = iconColor ?? context.appAccent;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: context.appSurfaceAlt,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 19, color: tint),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 1),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.3,
                          color: context.appInkMuted,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing!,
              ] else if (onTap != null)
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: context.appInkLight,
                ),
            ],
          ),
        ),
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
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: context.appSurfaceAlt,
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: Text(
        name.isNotEmpty ? name[0].toUpperCase() : '?',
        style: TextStyle(
          fontSize: size * 0.38,
          fontWeight: FontWeight.w700,
          color: context.appAccent,
        ),
      ),
    );
  }
}

// ── Bottom sheet drag handle ──────────────────────────────────────────────────
class BottomSheetHandle extends StatelessWidget {
  const BottomSheetHandle({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 12),
        width: 38,
        height: 4,
        decoration: BoxDecoration(
          color: context.appBorder,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

// ── Inline notice banner ──────────────────────────────────────────────────────
class NoticeBanner extends StatelessWidget {
  final String message;
  final String? title;
  final IconData? icon;
  final Color? color;
  final Color? background;
  final Widget? action;

  const NoticeBanner({
    super.key,
    this.message = '',
    this.title,
    this.icon,
    this.color,
    this.background,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final fg = color ?? context.appAccent;
    final bg = background ?? context.appAccentLight;
    final hasMessage = message.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: fg.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: action != null && !hasMessage
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          Icon(icon ?? Icons.info_outline_rounded, size: 17, color: fg),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (title != null) ...[
                  Text(
                    title!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                  if (hasMessage) const SizedBox(height: 2),
                ],
                if (hasMessage)
                  Text(
                    message,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                      color: fg,
                    ),
                  ),
              ],
            ),
          ),
          if (action != null) ...[const SizedBox(width: 8), action!],
        ],
      ),
    );
  }
}

// ── Bottom action bar wrapper ─────────────────────────────────────────────────
class BottomActionBar extends StatelessWidget {
  final Widget child;
  const BottomActionBar({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).padding.bottom;
    return Container(
      color: context.appBg,
      padding: EdgeInsets.fromLTRB(20, 10, 20, 10 + bottom),
      child: child,
    );
  }
}

// ── Segmented tabs ────────────────────────────────────────────────────────────
class SegmentedTabs extends StatelessWidget {
  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  const SegmentedTabs({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: context.appSurfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.appBorder),
      ),
      child: Row(
        children: labels.asMap().entries.map((e) {
          final active = e.key == selectedIndex;
          return Expanded(
            child: Semantics(
              button: true,
              selected: active,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(e.key),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  constraints: const BoxConstraints(minHeight: 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: active ? context.appButton : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    e.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? context.appOnButton : context.appInkMuted,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

// ── Collapsible account picker card ───────────────────────────────────────────
class AccountPick {
  final String id;
  final String name;
  final bool selected;
  final String? problem;
  final String? note;

  /// Shown in the warning color without blocking selection.
  final String? warning;

  const AccountPick({
    required this.id,
    required this.name,
    required this.selected,
    this.problem,
    this.note,
    this.warning,
  });
}

class AccountsDropdownCard extends StatelessWidget {
  final int selectedCount;
  final int totalCount;
  final String summary;
  final bool summaryIsWarning;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final String? selectAllLabel;
  final VoidCallback? onSelectAll;
  final List<AccountPick> picks;
  final void Function(String id)? onToggleAccount;
  final Widget? footer;

  const AccountsDropdownCard({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    required this.summary,
    this.summaryIsWarning = false,
    required this.expanded,
    required this.onToggleExpanded,
    this.selectAllLabel,
    this.onSelectAll,
    required this.picks,
    this.onToggleAccount,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(18);
    final countLabel =
        '$selectedCount of $totalCount ${totalCount == 1 ? 'account' : 'accounts'}';
    final subtext = expanded ? 'Tap to add or remove' : summary;
    final subtextColor = !expanded && summaryIsWarning
        ? context.appWarning
        : context.appInkMuted;

    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: br,
        border: Border.all(color: context.appBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              key: const ValueKey('accounts_dropdown'),
              button: true,
              expanded: expanded,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onToggleExpanded,
                  borderRadius: expanded
                      ? const BorderRadius.vertical(top: Radius.circular(18))
                      : br,
                  child: Padding(
                    padding: expanded
                        ? const EdgeInsets.fromLTRB(14, 14, 14, 12)
                        : const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                countLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: context.appInk,
                                ),
                              ),
                              if (subtext.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  subtext,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.3,
                                    color: subtextColor,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (expanded &&
                            selectAllLabel != null &&
                            onSelectAll != null) ...[
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: onSelectAll,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              minimumSize: const Size(44, 44),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text(selectAllLabel!),
                          ),
                        ],
                        const SizedBox(width: 4),
                        Icon(
                          expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 22,
                          color: context.appInkLight,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (picks.isNotEmpty)
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final textScale = MediaQuery.textScalerOf(
                            context,
                          ).scale(1.0);
                          final singleColumn =
                              constraints.maxWidth < 300 || textScale > 1.3;
                          if (singleColumn) {
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var i = 0; i < picks.length; i++) ...[
                                  if (i > 0) const SizedBox(height: 8),
                                  _AccountPickCard(
                                    pick: picks[i],
                                    onTap: onToggleAccount == null
                                        ? null
                                        : () => onToggleAccount!(picks[i].id),
                                  ),
                                ],
                              ],
                            );
                          }
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < picks.length; i += 2) ...[
                                if (i > 0) const SizedBox(height: 8),
                                IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(
                                        child: _AccountPickCard(
                                          pick: picks[i],
                                          onTap: onToggleAccount == null
                                              ? null
                                              : () => onToggleAccount!(
                                                  picks[i].id,
                                                ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: i + 1 < picks.length
                                            ? _AccountPickCard(
                                                pick: picks[i + 1],
                                                onTap: onToggleAccount == null
                                                    ? null
                                                    : () => onToggleAccount!(
                                                        picks[i + 1].id,
                                                      ),
                                              )
                                            : const SizedBox.shrink(),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    if (footer != null) ...[
                      if (picks.isNotEmpty) const SizedBox(height: 12),
                      footer!,
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AccountPickCard extends StatelessWidget {
  final AccountPick pick;
  final VoidCallback? onTap;

  const _AccountPickCard({required this.pick, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final problem = pick.problem?.trim();
    final hasProblem = problem != null && problem.isNotEmpty;
    final warning = pick.warning?.trim() ?? '';
    final hasWarning = warning.isNotEmpty;
    final note = [?pick.note?.trim(), if (hasWarning) warning].join(' · ');
    final hasNote = !hasProblem && note.isNotEmpty;
    final selected = !hasProblem && pick.selected;
    final br = BorderRadius.circular(14);
    final semanticsLabel = hasProblem
        ? '${pick.name}, $problem'
        : hasNote
        ? '${pick.name}, $note'
        : pick.name;

    return Semantics(
      key: ValueKey('account_pick_${pick.id}'),
      button: true,
      enabled: !hasProblem,
      checked: selected,
      label: semanticsLabel,
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: br,
          border: Border.all(
            color: selected ? context.appSelected : context.appBorder,
            width: selected ? 1.2 : 1,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: br,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: hasProblem ? null : onTap,
            borderRadius: br,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Row(
                children: [
                  CheckMark(selected: selected, enabled: !hasProblem),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          pick.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: hasProblem
                                ? context.appInkMuted
                                : context.appInk,
                          ),
                        ),
                        if (hasProblem) ...[
                          const SizedBox(height: 1),
                          Text(
                            problem,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.25,
                              color: context.appWarning,
                            ),
                          ),
                        ] else if (hasNote) ...[
                          const SizedBox(height: 1),
                          Text(
                            note,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.25,
                              color: hasWarning
                                  ? context.appWarning
                                  : context.appInkMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

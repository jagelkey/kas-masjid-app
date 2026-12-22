import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

/// Colour meaning, shared by badges, icon tiles, avatars and banners.
enum AppTone {
  ok(AppColors.primary, AppColors.primarySoft),
  teal(AppColors.teal, AppColors.tealSoft),
  warning(AppColors.warning, AppColors.warningSoft),
  danger(AppColors.danger, AppColors.dangerSoft),
  expense(AppColors.expense, AppColors.expenseSoft),
  neutral(AppColors.muted, AppColors.neutralSoft);

  const AppTone(this.foreground, this.background);

  final Color foreground;
  final Color background;
}

// ---------------------------------------------------------------------------
// Containers

class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.surface,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadii.lg),
      side: const BorderSide(color: AppColors.line),
    ),
    child: Padding(padding: padding, child: child),
  );
}

/// The fields of a form: in a card where there is room around it, directly on
/// the page on phones.
class AppFormCard extends StatelessWidget {
  const AppFormCard({super.key, required this.children, this.padding = 24});

  final List<Widget> children;
  final double padding;

  @override
  Widget build(BuildContext context) => AppSize.of(context).isCompact
      ? AppStack(gap: 20, children: children)
      : AppCard(
          padding: EdgeInsets.all(padding),
          child: AppStack(gap: 22, children: children),
        );
}

/// One row of a card that is split over many lazily built children, so a long
/// list or table still reads as a single rounded card.
class AppCardRow extends StatelessWidget {
  const AppCardRow({
    super.key,
    required this.child,
    required this.first,
    required this.last,
    this.onTap,
    this.color = AppColors.surface,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    this.minHeight = 60,
  });

  final Widget child;
  final bool first;
  final bool last;
  final VoidCallback? onTap;
  final Color color;
  final EdgeInsetsGeometry padding;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    BorderRadius radius(double r) => BorderRadius.vertical(
      top: first ? Radius.circular(r) : Radius.zero,
      bottom: last ? Radius.circular(r) : Radius.zero,
    );
    // The line colour shows through a 1 px padding: borders with rounded
    // corners on some sides only cannot be painted by BoxDecoration.
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.line,
        borderRadius: radius(AppRadii.lg),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(1, first ? 1 : 0, 1, 1),
        child: Material(
          color: color,
          clipBehavior: Clip.antiAlias,
          borderRadius: radius(AppRadii.lg - 1),
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Padding(
                padding: padding,
                child: Align(
                  alignment: Alignment.centerLeft,
                  heightFactor: 1,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A short list that is always built whole.
class AppCardList extends StatelessWidget {
  const AppCardList({super.key, required this.children});

  final List<AppCardListItem> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < children.length; i++)
        AppCardRow(
          first: i == 0,
          last: i == children.length - 1,
          onTap: children[i].onTap,
          child: children[i].child,
        ),
    ],
  );
}

class AppCardListItem {
  const AppCardListItem({required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;
}

// ---------------------------------------------------------------------------
// Small pieces

class AppBadge extends StatelessWidget {
  const AppBadge(this.label, {super.key, this.tone = AppTone.ok, this.icon});

  final String label;
  final AppTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: tone.background,
      borderRadius: BorderRadius.circular(AppRadii.sm),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 15, color: tone.foreground),
          const SizedBox(width: 5),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.body(
              13,
              weight: FontWeight.w600,
              color: tone.foreground,
              height: 1.3,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Marks data that is only on this device so far.
class AppPendingBadge extends StatelessWidget {
  const AppPendingBadge({super.key});

  @override
  Widget build(BuildContext context) => const AppBadge(
    'Antre',
    tone: AppTone.warning,
    icon: Icons.cloud_upload_outlined,
  );
}

class AppIconTile extends StatelessWidget {
  const AppIconTile(
    this.icon, {
    super.key,
    this.tone = AppTone.ok,
    this.size = 40,
  });

  final IconData icon;
  final AppTone tone;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: tone.background,
      borderRadius: BorderRadius.circular(AppRadii.md),
    ),
    child: Icon(icon, size: size * 0.52, color: tone.foreground),
  );
}

class AppAvatar extends StatelessWidget {
  const AppAvatar(
    this.name, {
    super.key,
    this.size = 40,
    this.tone = AppTone.ok,
  });

  final String name;
  final double size;
  final AppTone tone;

  static String initials(String name) {
    final words = name
        .replaceFirst(RegExp(r'^(H|Hj|Ust|Dr)\.\s*', caseSensitive: false), '')
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2);
    final text = words.map((w) => w.characters.first.toUpperCase()).join();
    return text.isEmpty ? '?' : text;
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: tone.background, shape: BoxShape.circle),
      child: Text(
        initials(name),
        textScaler: TextScaler.noScaling,
        style: AppFonts.heading(size * 0.38, color: tone.foreground),
      ),
    ),
  );
}

/// "+ 1.250.000" / "− 750.000": the sign and the colour both say which way
/// the money went.
class AppAmount extends StatelessWidget {
  const AppAmount(
    this.amount, {
    super.key,
    required this.income,
    this.size = 16,
    this.rupiah = false,
  });

  final double amount;
  final bool income;
  final double size;
  final bool rupiah;

  @override
  Widget build(BuildContext context) => Text(
    '${income ? '+' : '−'} '
    '${rupiah ? formatRupiah(amount) : formatNumber(amount)}',
    maxLines: 1,
    style: AppFonts.body(
      size,
      weight: FontWeight.w600,
      color: income ? AppColors.primary : AppColors.expense,
    ),
  );
}

/// Title and secondary line of a list row.
class AppRowText extends StatelessWidget {
  const AppRowText(
    this.title, {
    super.key,
    this.subtitle,
    this.titleSize = 16,
    this.titleWeight = FontWeight.w600,
    this.subtitleLines = 2,
    this.suffix,
  });

  final String title;
  final String? subtitle;
  final double titleSize;
  final FontWeight titleWeight;
  final int subtitleLines;

  /// Muted text right after the title, e.g. "(Anda)".
  final String? suffix;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text.rich(
        TextSpan(
          text: title,
          children: [
            if (suffix != null)
              TextSpan(
                text: ' $suffix',
                style: AppFonts.body(titleSize, color: AppColors.muted),
              ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppFonts.body(titleSize, weight: titleWeight),
      ),
      if (subtitle != null && subtitle!.isNotEmpty)
        Text(
          subtitle!,
          maxLines: subtitleLines,
          overflow: TextOverflow.ellipsis,
          style: AppFonts.body(14, color: AppColors.muted),
        ),
    ],
  );
}

/// Label left, value right; wraps instead of overflowing.
class AppKeyValue extends StatelessWidget {
  const AppKeyValue(
    this.label,
    this.value, {
    super.key,
    this.strong = false,
    this.last = false,
  });

  final String label;
  final String value;
  final bool strong;
  final bool last;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.fromLTRB(0, 10, 0, last ? 0 : 10),
    decoration: last
        ? null
        : const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.line)),
          ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 4,
          child: Text(label, style: AppFonts.body(15, color: AppColors.muted)),
        ),
        const SizedBox(width: 16),
        Expanded(
          flex: 5,
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: AppFonts.body(
              15,
              weight: strong ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ],
    ),
  );
}

class AppSectionTitle extends StatelessWidget {
  const AppSectionTitle({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: AppFonts.heading(17)),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Small heading above a group of rows: a day, a week, a month.
class AppGroupLabel extends StatelessWidget {
  const AppGroupLabel(this.label, {super.key, this.first = false});

  final String label;
  final bool first;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(2, first ? 4 : 18, 2, 6),
    child: Semantics(
      header: true,
      child: Text(
        label,
        style: AppFonts.body(
          14,
          weight: FontWeight.w600,
          color: AppColors.muted,
        ),
      ),
    ),
  );
}

/// "Semua >" next to a section title.
class AppLink extends StatelessWidget {
  const AppLink(this.label, {super.key, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 8),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label),
        const Icon(Icons.chevron_right_rounded, size: 20),
      ],
    ),
  );
}

/// Horizontal bar for a share of a whole.
class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    super.key,
    required this.value,
    this.color = AppColors.primary,
    this.track = const Color(0xFFDCE7E0),
    this.height = 8,
  });

  final double value;
  final Color color;
  final Color track;
  final double height;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
        value: value.isFinite ? value.clamp(0.0, 1.0) : 0,
        minHeight: height,
        color: color,
        backgroundColor: track,
      ),
    ),
  );
}

class AppDeleteButton extends StatelessWidget {
  const AppDeleteButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
    icon: const Icon(Icons.delete_outline_rounded, size: 20),
    label: const Text('Hapus'),
  );
}

// ---------------------------------------------------------------------------
// Banner and page states

enum AppBannerTone { info, success, warning, danger }

class AppStatusBanner extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final AppBannerTone tone;
  final VoidCallback? onClose;
  final VoidCallback? onTap;

  const AppStatusBanner({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.tone = AppBannerTone.info,
    this.onClose,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = switch (tone) {
      AppBannerTone.success => AppTone.ok,
      AppBannerTone.warning => AppTone.warning,
      AppBannerTone.danger => AppTone.danger,
      AppBannerTone.info => AppTone.teal,
    };
    return Semantics(
      container: true,
      liveRegion: true,
      child: Material(
        color: colors.background,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.fromLTRB(14, 14, onClose == null ? 14 : 4, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 22, color: colors.foreground),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AppFonts.body(
                          15,
                          weight: FontWeight.w600,
                          color: colors.foreground,
                        ),
                      ),
                      if (message != null && message!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(message!, style: AppFonts.body(14, height: 1.5)),
                      ],
                    ],
                  ),
                ),
                if (onClose != null)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 44,
                    ),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: colors.foreground,
                    ),
                    onPressed: onClose,
                    tooltip: 'Tutup',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Nothing to show, and what to do about it.
class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.tone = AppTone.ok,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  final AppTone tone;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIconTile(icon, tone: tone, size: 64),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppFonts.heading(18),
            ),
            if (message != null && message!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: AppFonts.body(15, color: AppColors.muted, height: 1.5),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    ),
  );
}

class AppErrorState extends StatelessWidget {
  const AppErrorState({
    super.key,
    required this.title,
    this.message,
    required this.onRetry,
  });

  final String title;
  final String? message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => AppEmptyState(
    icon: Icons.error_outline_rounded,
    tone: AppTone.danger,
    title: title,
    message: message,
    action: FilledButton.icon(
      onPressed: onRetry,
      icon: const Icon(Icons.refresh_rounded, size: 20),
      label: const Text('Muat ulang'),
    ),
  );
}

/// Placeholder rows while a list loads.
class AppSkeleton extends StatelessWidget {
  const AppSkeleton({super.key, this.rows = 6});

  final int rows;

  @override
  Widget build(BuildContext context) {
    Widget block(double width, double height, [double radius = 6]) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppColors.track,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
    return Semantics(
      label: 'Memuat data',
      child: Column(
        children: [
          for (var i = 0; i < rows; i++)
            AppCardRow(
              first: i == 0,
              last: i == rows - 1,
              child: Row(
                children: [
                  block(40, 40, AppRadii.md),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        block(i.isEven ? 140 : 110, 14),
                        const SizedBox(height: 8),
                        block(i.isEven ? 90 : 120, 12),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  block(64, 14),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Settings-style row that stands on its own: icon, title, explanation.
class AppActionTile extends StatelessWidget {
  const AppActionTile({
    super.key,
    required this.icon,
    this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.tone = AppTone.ok,
    this.first = true,
    this.last = true,
  });

  final IconData icon;

  /// Replaces the icon, e.g. with a logo.
  final Widget? leading;
  final String title;
  final String? subtitle;

  /// Shown before the chevron; the chevron itself follows from [onTap].
  final Widget? trailing;
  final VoidCallback? onTap;
  final AppTone tone;

  /// Position in a group of tiles that together form one card.
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) => AppCardRow(
    first: first,
    last: last,
    onTap: onTap,
    minHeight: 68,
    child: Row(
      children: [
        leading ?? AppIconTile(icon, tone: tone),
        const SizedBox(width: 12),
        Expanded(child: AppRowText(title, subtitle: subtitle)),
        if (trailing != null) ...[const SizedBox(width: 10), trailing!],
        if (onTap != null) ...[
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
        ],
      ],
    ),
  );
}

// ---------------------------------------------------------------------------
// Choices

class AppOption<T> {
  const AppOption(this.value, this.label, {this.icon});

  final T value;
  final String label;
  final IconData? icon;
}

class AppSegmented<T> extends StatelessWidget {
  const AppSegmented({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.expand = true,
  });

  final List<AppOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;

  /// Fill the available width with equal segments; otherwise hug the labels.
  final bool expand;

  @override
  Widget build(BuildContext context) {
    Widget segment(AppOption<T> option) {
      final selected = option.value == value;
      final color = selected ? AppColors.ink : AppColors.muted;
      return Semantics(
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: Material(
          color: selected ? AppColors.surface : Colors.transparent,
          elevation: selected ? 1 : 0,
          shadowColor: const Color(0x66143F30),
          borderRadius: BorderRadius.circular(7),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onChanged == null ? null : () => onChanged!(option.value),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (option.icon != null) ...[
                      Icon(option.icon, size: 18, color: color),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        option.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.body(
                          15,
                          weight: FontWeight.w600,
                          color: color,
                          height: 1.2,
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

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.track,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 4),
            if (expand)
              Expanded(child: segment(options[i]))
            else
              segment(options[i]),
          ],
        ],
      ),
    );
  }
}

class AppChoiceChip extends StatelessWidget {
  const AppChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    enabled: onTap != null,
    child: Material(
      color: selected ? AppColors.primary : AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        side: BorderSide(color: selected ? AppColors.primary : AppColors.field),
      ),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Align(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: AppFonts.body(
                  14,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? Colors.white : AppColors.ink,
                  height: 1.25,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class AppChoiceChips<T> extends StatelessWidget {
  const AppChoiceChips({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.scroll = false,
  });

  final List<AppOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;

  /// One horizontally scrolling line instead of wrapping.
  final bool scroll;

  @override
  Widget build(BuildContext context) {
    final chips = [
      for (final option in options)
        AppChoiceChip(
          label: option.label,
          selected: option.value == value,
          onTap: onChanged == null ? null : () => onChanged!(option.value),
        ),
    ];
    if (!scroll) return Wrap(spacing: 8, runSpacing: 8, children: chips);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          for (var i = 0; i < chips.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            chips[i],
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Fields

/// A label above any control. The label stays visible while the field has
/// content, unlike a placeholder.
class AppLabeled extends StatelessWidget {
  const AppLabeled({
    super.key,
    required this.label,
    required this.child,
    this.optional = false,
    this.note,
    this.gap = 6,
  });

  final String label;
  final bool optional;

  /// Muted text after the label; replaces "(opsional)".
  final String? note;
  final Widget child;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final extra = note ?? (optional ? '(opsional)' : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text.rich(
          TextSpan(
            text: label,
            children: [
              if (extra != null)
                TextSpan(
                  text: ' $extra',
                  style: AppFonts.body(14, color: AppColors.muted),
                ),
            ],
          ),
          style: AppFonts.body(14, weight: FontWeight.w600),
        ),
        SizedBox(height: gap),
        child,
      ],
    );
  }
}

class AppTextField extends StatefulWidget {
  const AppTextField({
    super.key,
    required this.label,
    required this.controller,
    this.optional = false,
    this.hint,
    this.help,
    this.icon,
    this.prefixText,
    this.validator,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
    this.autofillHints,
    this.password = false,
    this.enabled = true,
    this.autofocus = false,
    this.big = false,
    this.maxLines = 1,
  });

  final String label;
  final TextEditingController controller;
  final bool optional;
  final String? hint;
  final String? help;
  final IconData? icon;
  final String? prefixText;
  final FormFieldValidator<String>? validator;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Iterable<String>? autofillHints;

  /// Hidden text with a button to show it.
  final bool password;
  final bool enabled;
  final bool autofocus;

  /// The main amount of a form.
  final bool big;
  final int maxLines;

  @override
  State<AppTextField> createState() => _AppTextFieldState();
}

class _AppTextFieldState extends State<AppTextField> {
  bool _obscured = true;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final prefix = w.prefixText;
    return AppLabeled(
      label: w.label,
      optional: w.optional,
      child: Semantics(
        label: w.label,
        child: TextFormField(
          controller: w.controller,
          enabled: w.enabled,
          autofocus: w.autofocus,
          validator: w.validator,
          // An error goes away as soon as it is fixed, not at the next save.
          autovalidateMode: AutovalidateMode.onUserInteractionIfError,
          keyboardType: w.keyboardType,
          textInputAction: w.textInputAction,
          textCapitalization: w.textCapitalization,
          inputFormatters: w.inputFormatters,
          onChanged: w.onChanged,
          onFieldSubmitted: w.onSubmitted,
          autofillHints: w.autofillHints,
          obscureText: w.password && _obscured,
          minLines: w.maxLines > 1 ? w.maxLines : null,
          // Long text keeps growing instead of scrolling in a tiny box.
          maxLines: w.maxLines > 1 ? w.maxLines + 4 : 1,
          style: w.big ? AppFonts.heading(26) : AppFonts.body(16),
          decoration: InputDecoration(
            hintText: w.hint,
            helperText: w.help,
            prefixIcon: w.icon != null
                ? Icon(w.icon, size: 20)
                : prefix == null
                ? null
                // Not `prefixText`: that one disappears while the field is
                // empty and unfocused.
                : Padding(
                    padding: const EdgeInsets.only(left: 14, right: 8),
                    child: Text(
                      prefix,
                      style: AppFonts.body(
                        w.big ? 20 : 16,
                        weight: FontWeight.w600,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
            prefixIconConstraints: prefix == null
                ? null
                : const BoxConstraints(),
            suffixIcon: !w.password
                ? null
                : IconButton(
                    tooltip: _obscured
                        ? 'Tampilkan kata sandi'
                        : 'Sembunyikan kata sandi',
                    icon: Icon(
                      _obscured
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 22,
                      color: AppColors.muted,
                    ),
                    onPressed: () => setState(() => _obscured = !_obscured),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Looks like a field, opens a picker.
class AppPickerField extends StatelessWidget {
  const AppPickerField({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.icon = Icons.calendar_today_outlined,
    this.help,
  });

  final String label;
  final String value;
  final VoidCallback onTap;
  final IconData icon;
  final String? help;

  @override
  Widget build(BuildContext context) => AppLabeled(
    label: label,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          label: label,
          child: Material(
            color: AppColors.surface,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadii.md),
              side: const BorderSide(color: AppColors.field),
            ),
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppFonts.body(16),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(icon, size: 20, color: AppColors.muted),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (help != null) ...[
          const SizedBox(height: 6),
          Text(help!, style: AppFonts.body(13, color: AppColors.muted)),
        ],
      ],
    ),
  );
}

/// Chips behave like a dropdown in a [Form]: with a validator and an error
/// line underneath.
class AppChipsField<T> extends StatelessWidget {
  const AppChipsField({
    super.key,
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    this.validator,
    this.help,
  });

  final String label;
  final List<AppOption<T>> options;
  final T? value;
  final ValueChanged<T>? onChanged;
  final String? Function(T?)? validator;
  final String? help;

  @override
  Widget build(BuildContext context) => FormField<T>(
    // The parent owns the value; the validator must not see a stale copy.
    validator: (_) => validator?.call(value),
    builder: (field) => AppLabeled(
      label: label,
      gap: 8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppChoiceChips<T?>(
            options: [for (final o in options) AppOption<T?>(o.value, o.label)],
            value: value,
            onChanged: onChanged == null
                ? null
                : (v) {
                    if (v is T) onChanged!(v);
                    if (field.hasError) field.reset();
                  },
          ),
          if (field.hasError || help != null) ...[
            const SizedBox(height: 8),
            Text(
              field.errorText ?? help!,
              style: AppFonts.body(
                13,
                color: field.hasError ? AppColors.danger : AppColors.muted,
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class AppSearchField extends StatelessWidget {
  const AppSearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: controller,
    builder: (context, value, _) => TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      style: AppFonts.body(16),
      decoration: InputDecoration(
        hintText: hint,
        hintMaxLines: 1,
        isDense: true,
        constraints: const BoxConstraints(minHeight: 48),
        prefixIcon: const Icon(Icons.search_rounded, size: 22),
        suffixIcon: value.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Bersihkan',
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
              ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Table

class AppColumn {
  const AppColumn(this.label, {required this.flex, this.end = false});

  final String label;
  final int flex;

  /// Right-aligned, for amounts.
  final bool end;
}

/// A table drawn as rows of one card. Rows are built lazily, so it goes into
/// the page's slivers directly.
class AppTableSliver extends StatelessWidget {
  const AppTableSliver({
    super.key,
    required this.columns,
    required this.rowCount,
    required this.cells,
    this.onTap,
    this.footer,
    this.rowPadding = 12,
  });

  final List<AppColumn> columns;
  final int rowCount;
  final List<Widget> Function(BuildContext context, int index) cells;
  final void Function(int index)? onTap;
  final List<String>? footer;
  final double rowPadding;

  Widget _row(List<Widget> cells) => Row(
    children: [
      for (var i = 0; i < columns.length; i++) ...[
        if (i > 0) const SizedBox(width: 16),
        Expanded(
          flex: columns[i].flex,
          child: Align(
            alignment: columns[i].end
                ? Alignment.centerRight
                : Alignment.centerLeft,
            heightFactor: 1,
            child: cells[i],
          ),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final hasFooter = footer != null;
    final total = rowCount + 1 + (hasFooter ? 1 : 0);
    return SliverList.builder(
      itemCount: total,
      itemBuilder: (context, index) {
        final last = index == total - 1;
        if (index == 0) {
          return AppCardRow(
            first: true,
            last: last,
            color: AppColors.tableHead,
            minHeight: 42,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: _row([
              for (final c in columns)
                Text(
                  c.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.body(
                    13,
                    weight: FontWeight.w600,
                    color: AppColors.muted,
                  ),
                ),
            ]),
          );
        }
        if (hasFooter && last) {
          return AppCardRow(
            first: false,
            last: true,
            minHeight: 48,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: _row([
              for (final text in footer!)
                Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.body(15, weight: FontWeight.w700),
                ),
            ]),
          );
        }
        return AppCardRow(
          first: false,
          last: last,
          minHeight: 48,
          onTap: onTap == null ? null : () => onTap!(index - 1),
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: rowPadding),
          child: _row(cells(context, index - 1)),
        );
      },
    );
  }
}

/// Text in a table cell.
class AppCell extends StatelessWidget {
  const AppCell(
    this.text, {
    super.key,
    this.color = AppColors.ink,
    this.weight = FontWeight.w400,
    this.maxLines = 2,
  });

  final String text;
  final Color color;
  final FontWeight weight;
  final int maxLines;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    style: AppFonts.body(15, color: color, weight: weight),
  );
}

// ---------------------------------------------------------------------------
// Decoration

/// Eight-point star lattice behind the balance panel and the sign-in screen.
class AppLattice extends StatelessWidget {
  const AppLattice({super.key, this.opacity = 0.12});

  final double opacity;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        painter: _LatticePainter(opacity),
        size: Size.infinite,
      ),
    ),
  );
}

class _LatticePainter extends CustomPainter {
  const _LatticePainter(this.opacity);

  final double opacity;

  static final Path _cell = Path()
    ..addPolygon(const [
      Offset(28, 6),
      Offset(34.4, 12.6),
      Offset(43.4, 12.6),
      Offset(43.4, 21.6),
      Offset(50, 28),
      Offset(43.4, 34.4),
      Offset(43.4, 43.4),
      Offset(34.4, 43.4),
      Offset(28, 50),
      Offset(21.6, 43.4),
      Offset(12.6, 43.4),
      Offset(12.6, 34.4),
      Offset(6, 28),
      Offset(12.6, 21.6),
      Offset(12.6, 12.6),
      Offset(21.6, 12.6),
    ], true)
    ..addPolygon(const [Offset(28, 0), Offset(28, 6)], false)
    ..addPolygon(const [Offset(28, 50), Offset(28, 56)], false)
    ..addPolygon(const [Offset(0, 28), Offset(6, 28)], false)
    ..addPolygon(const [Offset(50, 28), Offset(56, 28)], false)
    ..addPolygon(const [Offset(0, 0), Offset(12.6, 12.6)], false)
    ..addPolygon(const [Offset(56, 0), Offset(43.4, 12.6)], false)
    ..addPolygon(const [Offset(0, 56), Offset(12.6, 43.4)], false)
    ..addPolygon(const [Offset(56, 56), Offset(43.4, 43.4)], false);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: opacity);
    canvas.clipRect(Offset.zero & size);
    for (var y = 0.0; y < size.height; y += 56) {
      for (var x = 0.0; x < size.width; x += 56) {
        canvas.drawPath(_cell.shift(Offset(x, y)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_LatticePainter old) => old.opacity != opacity;
}

/// One of a few options that need more than a chip: a name and an amount.
class AppRadioTile extends StatelessWidget {
  const AppRadioTile({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailing,
  });

  final String label;
  final String? trailing;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    inMutuallyExclusiveGroup: true,
    checked: selected,
    child: Material(
      color: selected ? AppColors.primarySoft : AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        side: BorderSide(
          color: selected ? AppColors.primary : AppColors.field,
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 22,
                  color: selected ? AppColors.primary : AppColors.field,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: AppFonts.body(16, weight: FontWeight.w600),
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 10),
                  Text(trailing!, style: AppFonts.body(15)),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

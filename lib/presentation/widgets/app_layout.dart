import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';

/// compact: bottom navigation (phones). medium: icon rail (tablets, phones in
/// landscape). expanded: sidebar (desktop, large tablets in landscape).
enum AppSize {
  compact,
  medium,
  expanded;

  static AppSize of(BuildContext context) =>
      forWidth(MediaQuery.sizeOf(context).width);

  static AppSize forWidth(double width) => width < 600
      ? compact
      : width < 1024
      ? medium
      : expanded;

  bool get isCompact => this == compact;
  bool get isExpanded => this == expanded;
}

/// Phones in landscape: too little height for a tall header or a rail logo.
bool isShortScreen(BuildContext context) =>
    MediaQuery.sizeOf(context).height < 480;

double pagePadding(double width) => width < 360
    ? 12
    : switch (AppSize.forWidth(width)) {
        AppSize.compact => 16,
        AppSize.medium => 24,
        AppSize.expanded => 32,
      };

/// From this content width up, lists become tables...
const kTableWidth = 620.0;

/// ...and from this one the tables carry every column.
const kFullTableWidth = 860.0;

/// The frame every signed-in page is drawn in: title, actions, scrolling
/// content with a maximum width, and an optional sticky bar at the bottom.
///
/// The header, the content and the bar share one maximum width so their edges
/// line up, and all of them stay clear of notches and the system bars. The
/// menu around the page belongs to the app shell, not to the page.
class AppPage extends StatelessWidget {
  const AppPage({
    super.key,
    required this.title,
    required this.slivers,
    this.compactTitle,
    this.subtitle,
    this.backTo,
    this.showBack,
    this.actions = const [],
    this.compactActions = const [],
    this.fab,
    this.bottomBar,
    this.maxWidth = 1280,
    this.onRefresh,
  });

  final String title;

  /// Shorter title for phones, where actions leave little room.
  final String? compactTitle;

  /// Only shown where there is room for it (not on phones).
  final String? subtitle;

  /// Where the back button leads when there is nothing to pop (e.g. after a
  /// reload on web). Giving it makes the back button appear.
  final String? backTo;

  /// Overrides whether the back button shows, for pages that are reached from
  /// the sidebar on desktop but from Pengaturan elsewhere.
  final bool? showBack;

  /// Labelled buttons for tablet and desktop.
  final List<Widget> actions;

  /// Icon buttons for phones.
  final List<Widget> compactActions;

  /// Phones only; larger screens have the same action in [actions].
  final Widget? fab;
  final Widget? bottomBar;
  final double maxWidth;
  final Future<void> Function()? onRefresh;

  /// Gets the width available to the content, so a page can choose between a
  /// list and a table, or between one and two columns.
  final List<Widget> Function(BuildContext context, double width) slivers;

  static void goBack(BuildContext context, String fallback) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.maybePop();
    } else {
      GoRouter.maybeOf(context)?.go(fallback);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = AppSize.of(context);
    final short = isShortScreen(context);
    final safe = MediaQuery.paddingOf(context);
    final pad = pagePadding(MediaQuery.sizeOf(context).width);
    final fab = size.isCompact ? this.fab : null;
    // Landscape phone with the keyboard up: keep what is left for the field.
    final squeezed =
        short &&
        View.of(context).viewInsets.bottom > 0 &&
        size == AppSize.medium;

    return AnnotatedRegion(
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: _scaffold(context, size, short, squeezed, safe, pad, fab),
    );
  }

  Widget _scaffold(
    BuildContext context,
    AppSize size,
    bool short,
    bool squeezed,
    EdgeInsets safe,
    double pad,
    Widget? fab,
  ) {
    return Scaffold(
      floatingActionButton: fab,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final usable = constraints.maxWidth - safe.horizontal - pad * 2;
          final width = math.min(usable, maxWidth);
          final gutter = (usable - width) / 2;
          final inset = EdgeInsets.only(
            left: safe.left + pad + gutter,
            right: safe.right + pad + gutter,
          );

          Widget content = CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            physics: onRefresh == null
                ? null
                : const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: inset.copyWith(
                  top: 4,
                  bottom: fab != null
                      ? 96
                      : bottomBar != null
                      ? 24
                      : 24 + safe.bottom,
                ),
                sliver: SliverMainAxisGroup(slivers: slivers(context, width)),
              ),
            ],
          );
          if (onRefresh != null) {
            content = RefreshIndicator(onRefresh: onRefresh!, child: content);
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (squeezed)
                SizedBox(height: safe.top)
              else
                _Header(
                  page: this,
                  size: size,
                  short: short,
                  width: width,
                  padding: inset.copyWith(top: safe.top),
                ),
              // The header already consumed the top inset; scrollables must
              // not add it a second time.
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  child: content,
                ),
              ),
              if (bottomBar != null && !squeezed)
                Material(
                  color: AppColors.surface,
                  shape: const Border(top: BorderSide(color: AppColors.line)),
                  child: Padding(
                    padding: inset.copyWith(
                      top: size.isCompact || short ? 10 : 14,
                      bottom: (size.isCompact || short ? 10 : 14) + safe.bottom,
                    ),
                    child: bottomBar,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.page,
    required this.size,
    required this.short,
    required this.width,
    required this.padding,
  });

  final AppPage page;
  final AppSize size;
  final bool short;
  final double width;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final hasBack = page.showBack ?? page.backTo != null;
    final compact = size.isCompact;
    final heading = Semantics(
      header: true,
      child: Text(
        compact ? page.compactTitle ?? page.title : page.title,
        // Two lines: the title on phones can be the name of the mosque.
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: AppFonts.heading(
          compact
              ? (hasBack ? 19 : 22)
              : short
              ? 20
              : size.isExpanded
              ? 28
              : 25,
        ),
      ),
    );

    final back = hasBack
        ? IconButton(
            tooltip: 'Kembali',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => AppPage.goBack(context, page.backTo ?? '/'),
          )
        : null;

    if (compact) {
      return Padding(
        // The 48 px buttons carry their own visual padding.
        padding: padding.copyWith(
          left: padding.left - (hasBack ? 10 : 0),
          right: padding.right - (page.compactActions.isEmpty ? 0 : 10),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: short ? 52 : 60),
          child: Row(
            children: [
              ?back,
              if (hasBack) const SizedBox(width: 2),
              Expanded(child: heading),
              ...page.compactActions,
            ],
          ),
        ),
      );
    }

    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading,
        if (page.subtitle != null && !short)
          Text(
            page.subtitle!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.body(15, color: AppColors.muted),
          ),
      ],
    );

    return Padding(
      padding: padding.copyWith(
        top:
            padding.top +
            (short
                ? 6
                : size.isExpanded
                ? 28
                : 16),
        bottom: short ? 6 : 16,
        left: padding.left - (hasBack ? 12 : 0),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            ?back,
            if (hasBack) const SizedBox(width: 4),
            Expanded(child: text),
            if (page.actions.isNotEmpty) ...[
              const SizedBox(width: 16),
              // The buttons wrap before the title is squeezed out.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: width * 0.65),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: page.actions,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The save bar of a form: one full-width button on phones, "Batal" plus the
/// main button on the right elsewhere.
class AppFormBar extends StatelessWidget {
  const AppFormBar({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.busyLabel = 'Menyimpan...',
    this.icon = Icons.check_rounded,
    this.onCancel,
  });

  final String label;
  final String busyLabel;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData icon;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final compact = AppSize.of(context).isCompact;
    final button = FilledButton.icon(
      onPressed: busy ? null : onPressed,
      style: compact
          ? FilledButton.styleFrom(minimumSize: const Size(64, 52))
          : null,
      icon: busy
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(icon, size: 20),
      label: Text(busy ? busyLabel : label),
    );
    if (compact) return SizedBox(width: double.infinity, child: button);
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (onCancel != null) ...[
          OutlinedButton(
            onPressed: busy ? null : onCancel,
            child: const Text('Batal'),
          ),
          const SizedBox(width: 12),
        ],
        button,
      ],
    );
  }
}

/// Side-by-side columns that stack when [width] is below [breakpoint].
class AppColumns extends StatelessWidget {
  const AppColumns({
    super.key,
    required this.width,
    required this.left,
    required this.right,
    this.breakpoint = 640,
    this.leftFlex = 1,
    this.rightFlex = 1,
    this.gap = 20,
  });

  final double width;
  final double breakpoint;
  final int leftFlex;
  final int rightFlex;
  final double gap;
  final List<Widget> left;
  final List<Widget> right;

  @override
  Widget build(BuildContext context) {
    if (width < breakpoint) {
      return AppStack(gap: gap, children: [...left, ...right]);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: leftFlex,
          child: AppStack(gap: gap, children: left),
        ),
        SizedBox(width: gap),
        Expanded(
          flex: rightFlex,
          child: AppStack(gap: gap, children: right),
        ),
      ],
    );
  }
}

/// A column of full-width children with an even gap.
class AppStack extends StatelessWidget {
  const AppStack({super.key, required this.children, this.gap = 16});

  final List<Widget> children;
  final double gap;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) SizedBox(height: gap),
        children[i],
      ],
    ],
  );
}

/// Shorthand for a box inside [AppPage.slivers].
Widget sliverBox(Widget child, {double bottom = 0}) => SliverToBoxAdapter(
  child: bottom == 0
      ? child
      : Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: child,
        ),
);

/// Fills what is left of the page: loading, empty and error states.
///
/// Not a SliverFillRemaining: that one asks the child for its intrinsic height,
/// which is too small once text wraps inside a maximum width.
Widget sliverFill(Widget child) => SliverLayoutBuilder(
  builder: (context, constraints) => SliverToBoxAdapter(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: math.max(
          0,
          constraints.viewportMainAxisExtent -
              constraints.precedingScrollExtent,
        ),
      ),
      child: Center(heightFactor: 1, child: child),
    ),
  ),
);

/// Opens details, filters and short forms: a bottom sheet on phones, a dialog
/// on tablets, and on desktop a dialog or (with [side]) a panel on the right
/// that leaves the list visible.
Future<T?> showAppOverlay<T>(
  BuildContext context, {
  required String title,
  required WidgetBuilder body,
  WidgetBuilder? footer,
  bool side = false,
  double maxWidth = 560,
}) {
  final size = AppSize.of(context);
  if (size.isCompact) {
    return showModalBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: _OverlayFrame(
          title: title,
          body: body,
          footer: footer,
          handle: true,
        ),
      ),
    );
  }

  if (side && size.isExpanded) {
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Tutup',
      barrierColor: Colors.black38,
      transitionDuration: const Duration(milliseconds: 200),
      transitionBuilder: (context, animation, _, child) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        ),
        child: child,
      ),
      pageBuilder: (context, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: AppColors.surface,
          child: SizedBox(
            width: math.min(460, MediaQuery.sizeOf(context).width),
            height: double.infinity,
            child: SafeArea(
              left: false,
              bottom: false,
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: _OverlayFrame(
                  title: title,
                  body: body,
                  footer: footer,
                  fill: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  return showDialog<T>(
    context: context,
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: EdgeInsets.symmetric(
        horizontal: 24,
        vertical: isShortScreen(context) ? 8 : 24,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        // A dialog floats: the system bar inset does not apply to its footer.
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          removeBottom: true,
          child: _OverlayFrame(title: title, body: body, footer: footer),
        ),
      ),
    ),
  );
}

class _OverlayFrame extends StatelessWidget {
  const _OverlayFrame({
    required this.title,
    required this.body,
    this.footer,
    this.handle = false,
    this.fill = false,
  });

  final String title;
  final WidgetBuilder body;
  final WidgetBuilder? footer;
  final bool handle;
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final compact = AppSize.of(context).isCompact;
    final pad = compact ? 16.0 : 24.0;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final scroll = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        pad,
        4,
        pad,
        20 + (footer == null ? bottom : 0),
      ),
      child: SizedBox(width: double.infinity, child: body(context)),
    );
    return Column(
      mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (handle)
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(top: 10),
              decoration: BoxDecoration(
                color: AppColors.field,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad, handle ? 4 : 12, pad - 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(title, style: AppFonts.heading(19)),
                ),
              ),
              IconButton(
                tooltip: 'Tutup',
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
        if (fill) Expanded(child: scroll) else Flexible(child: scroll),
        if (footer != null)
          DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: AppColors.line)),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, 12, pad, 12 + bottom),
              child: footer!(context),
            ),
          ),
      ],
    );
  }
}

/// Footer of an overlay: the secondary button keeps its own width, the main
/// one takes the rest (phones and side panels) or sits next to it on the
/// right (dialogs).
class AppOverlayActions extends StatelessWidget {
  const AppOverlayActions({
    super.key,
    this.secondary,
    required this.primary,
    this.stretch,
  });

  final Widget? secondary;
  final Widget primary;

  /// Defaults to stretching on phones only.
  final bool? stretch;

  @override
  Widget build(BuildContext context) {
    final stretch = this.stretch ?? AppSize.of(context).isCompact;
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (secondary != null) ...[secondary!, const SizedBox(width: 12)],
        if (stretch) Expanded(child: primary) else Flexible(child: primary),
      ],
    );
  }
}

/// Asks before something that cannot be undone. [item] shows exactly what is
/// affected. Resolves to true only when the user confirms.
Future<bool> showAppConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  IconData? icon,
  String cancelLabel = 'Batal',
  bool danger = true,
  Widget? item,
}) async {
  final result = await showAppOverlay<bool>(
    context,
    title: title,
    maxWidth: 460,
    body: (context) => AppStack(
      gap: 14,
      children: [
        Text(message, style: AppFonts.body(16, height: 1.5)),
        ?item,
      ],
    ),
    footer: (context) {
      final style = danger
          ? FilledButton.styleFrom(backgroundColor: AppColors.danger)
          : null;
      void confirm() => Navigator.of(context).pop(true);
      return AppOverlayActions(
        secondary: OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(cancelLabel),
        ),
        primary: icon == null
            ? FilledButton(
                onPressed: confirm,
                style: style,
                child: Text(confirmLabel, textAlign: TextAlign.center),
              )
            : FilledButton.icon(
                onPressed: confirm,
                style: style,
                icon: Icon(icon, size: 20),
                label: Text(confirmLabel, textAlign: TextAlign.center),
              ),
      );
    },
  );
  return result ?? false;
}

void showAppMessage(
  BuildContext context,
  String message, {
  bool error = false,
}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      backgroundColor: error ? AppColors.danger : null,
    ),
  );
}

/// Validates and, when something is wrong, scrolls to the first field that
/// needs attention: on a long form it is often off screen.
bool validateForm(GlobalKey<FormState> key) {
  final invalid = key.currentState!.validateGranularly();
  if (invalid.isEmpty) return true;
  Scrollable.ensureVisible(
    invalid.first.context,
    alignment: 0.2,
    duration: const Duration(milliseconds: 200),
  );
  return false;
}

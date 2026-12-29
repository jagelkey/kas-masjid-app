import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/pending_changes_builder.dart';
import 'package:masjid_app/presentation/widgets/update_widgets.dart';

/// The menu around every signed-in page: bottom navigation on phones, an icon
/// rail on tablets, a sidebar on desktop.
///
/// Sub-pages (forms, details) live inside the shell too, so the menu stays in
/// place on larger screens. On phones they take the whole screen instead: the
/// bottom navigation only shows on the five main pages.
class MainPage extends StatelessWidget {
  const MainPage({super.key, required this.child, required this.path});

  final Widget child;

  /// Path of the page on top, including pushed ones.
  final String path;

  @override
  Widget build(BuildContext context) {
    final size = AppSize.of(context);
    final side = (MediaQuery.sizeOf(context).width - 520) / 2;

    final Widget scaffold;
    if (size.isCompact) {
      final items = [..._main, _settings];
      final isMain = items.any((d) => d.path == path);
      scaffold = Scaffold(
        body: child,
        bottomNavigationBar: isMain
            ? _BottomNav(items: items, active: _activeOf(path, items))
            : null,
      );
    } else {
      // The menu covers the left inset (notch in landscape), so the page
      // beside it must not add it again.
      final page = Expanded(
        child: MediaQuery.removePadding(
          context: context,
          removeLeft: true,
          child: child,
        ),
      );
      scaffold = Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (size.isExpanded) _Sidebar(path: path) else _Rail(path: path),
            page,
          ],
        ),
      );
    }

    return BlocListener<SyncCubit, SyncState>(
      listener: (context, state) {
        if (!state.isSyncing && state.isSuccess && state.userInitiated) {
          showAppMessage(context, 'Sinkronisasi berhasil');
        } else if (!state.isSyncing &&
            !state.isSuccess &&
            state.errorMessages.isNotEmpty &&
            // A background sync that only lost the connection retries by
            // itself; the banner on the home page is enough.
            (state.userInitiated || !state.networkOnly)) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Sinkronisasi gagal: ${state.errorMessages.first}'),
              backgroundColor: AppColors.danger,
              action: SnackBarAction(
                label: 'Tutup',
                textColor: Colors.white,
                onPressed: () => context.read<SyncCubit>().clearError(),
              ),
            ),
          );
        }
      },
      child: UpdateAnnouncer(
        child: size.isCompact
            ? scaffold
            // A message across a whole desktop window is hard to notice and
            // hard to read; keep it the size of a phone's.
            : Theme(
                data: Theme.of(context).copyWith(
                  snackBarTheme: Theme.of(context).snackBarTheme.copyWith(
                    insetPadding: EdgeInsets.fromLTRB(side, 0, side, 92),
                  ),
                ),
                child: scaffold,
              ),
      ),
    );
  }
}

class _Destination {
  const _Destination(this.path, this.label, this.icon, this.selectedIcon);

  final String path;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

const _main = [
  _Destination('/', 'Beranda', Icons.home_outlined, Icons.home_rounded),
  _Destination(
    '/transactions',
    'Kas',
    Icons.account_balance_wallet_outlined,
    Icons.account_balance_wallet_rounded,
  ),
  _Destination(
    '/activities',
    'Kegiatan',
    Icons.calendar_today_outlined,
    Icons.calendar_today_rounded,
  ),
  _Destination(
    '/qurban',
    'Qurban',
    Icons.volunteer_activism_outlined,
    Icons.volunteer_activism_rounded,
  ),
];
const _settings = _Destination(
  '/settings',
  'Pengaturan',
  Icons.tune_outlined,
  Icons.tune_rounded,
);
const _users = _Destination(
  '/settings/users',
  'Pengguna',
  Icons.group_outlined,
  Icons.group_rounded,
);
const _logs = _Destination(
  '/settings/audit-logs',
  'Log aktivitas',
  Icons.history_rounded,
  Icons.history_rounded,
);
const _sync = _Destination(
  '/settings/sync',
  'Sinkronisasi',
  Icons.sync_rounded,
  Icons.sync_rounded,
);

/// The destination [path] belongs to: the longest one it starts with.
_Destination _activeOf(String path, List<_Destination> items) {
  var active = items.first;
  for (final item in items) {
    final matches = path == item.path || path.startsWith('${item.path}/');
    if (matches && item.path.length > active.path.length) active = item;
  }
  return active;
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.items, required this.active});

  final List<_Destination> items;
  final _Destination active;

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final narrow = MediaQuery.sizeOf(context).width < 360;
    return Material(
      color: AppColors.surface,
      shape: const Border(top: BorderSide(color: AppColors.line)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          4 + safe.left,
          6,
          4 + safe.right,
          6 + safe.bottom,
        ),
        child: Row(
          children: [
            for (final item in items)
              Expanded(
                child: _NavIcon(
                  item: item,
                  selected: item == active,
                  height: 54,
                  fontSize: narrow ? 11 : 12,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Rail extends StatelessWidget {
  const _Rail({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final short = isShortScreen(context);
    final items = [..._main, _settings];
    final active = _activeOf(path, items);
    return Material(
      color: AppColors.surface,
      shape: const Border(right: BorderSide(color: AppColors.line)),
      child: SizedBox(
        width: 88 + safe.left,
        child: Padding(
          padding: EdgeInsets.only(left: safe.left),
          child: Column(
            children: [
              SizedBox(height: safe.top + (short ? 6 : 16)),
              if (!short) ...[
                const _Logo(size: 48),
                const SizedBox(height: 14),
              ],
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Column(
                    children: [
                      for (final item in items)
                        Padding(
                          padding: EdgeInsets.only(bottom: short ? 0 : 6),
                          child: _NavIcon(
                            item: item,
                            selected: item == active,
                            height: short ? 56 : 62,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (!short)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: BlocBuilder<AuthBloc, AuthState>(
                    buildWhen: isSettledAuthState,
                    builder: (context, state) {
                      final session = sessionOf(state);
                      if (session == null) return const SizedBox.shrink();
                      return IconButton(
                        tooltip: 'Profil saya',
                        padding: EdgeInsets.zero,
                        icon: AppAvatar(session.name, size: 44),
                        onPressed: () => context.go('/settings/edit-profile'),
                      );
                    },
                  ),
                ),
              SizedBox(height: safe.bottom),
            ],
          ),
        ),
      ),
    );
  }
}

/// Icon over label, for the bottom navigation and the rail.
class _NavIcon extends StatelessWidget {
  const _NavIcon({
    required this.item,
    required this.selected,
    required this.height,
    required this.fontSize,
  });

  final _Destination item;
  final bool selected;
  final double height;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.primary : AppColors.muted;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => context.go(item.path),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: selected ? AppColors.primarySoft : null,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  selected ? item.selectedIcon : item.icon,
                  size: 23,
                  color: color,
                ),
              ),
              const SizedBox(height: 3),
              // Five labels share the width of a phone: shrink rather than
              // cut "Pengaturan" off when the user enlarges the system font.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  item.label,
                  maxLines: 1,
                  style: AppFonts.body(
                    fontSize,
                    weight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: color,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: AppColors.primaryDark,
      borderRadius: BorderRadius.circular(size / 4),
    ),
    child: Icon(Icons.mosque_rounded, size: size * 0.54, color: Colors.white),
  );
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    return BlocBuilder<AuthBloc, AuthState>(
      buildWhen: isSettledAuthState,
      builder: (context, authState) {
        final session = sessionOf(authState);
        final canManage = session?.role.canManageSettings ?? false;
        final secondary = [
          if (canManage) ...[_users, _logs],
          _sync,
          _settings,
        ];
        final active = _activeOf(path, [..._main, ...secondary]);

        return Material(
          color: AppColors.surface,
          shape: const Border(right: BorderSide(color: AppColors.line)),
          child: SizedBox(
            width: 256 + safe.left,
            child: Padding(
              padding: EdgeInsets.fromLTRB(safe.left, safe.top, 0, safe.bottom),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _Brand(),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        for (final item in _main)
                          _SideItem(item: item, selected: item == active),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 18, 12, 6),
                          child: Text(
                            'Pengelolaan',
                            style: AppFonts.body(
                              13,
                              weight: FontWeight.w600,
                              color: AppColors.muted,
                            ),
                          ),
                        ),
                        for (final item in secondary)
                          _SideItem(
                            item: item,
                            selected: item == active,
                            trailing: item == _sync
                                ? const PendingBadge()
                                : null,
                          ),
                      ],
                    ),
                  ),
                  if (session != null) _SideUser(session: session),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 24, 16, 20),
    child: Row(
      children: [
        const _Logo(size: 44),
        const SizedBox(width: 12),
        Expanded(
          child: BlocBuilder<ProfileBloc, ProfileState>(
            builder: (context, state) {
              final profile = state is ProfileLoaded ? state.profile : null;
              final name = profile == null || profile.isPlaceholder
                  ? null
                  : profile.name;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name ?? 'Masjid App',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.heading(16),
                  ),
                  if (name != null)
                    Text(
                      'Masjid App',
                      style: AppFonts.body(13, color: AppColors.muted),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );
}

class _SideItem extends StatelessWidget {
  const _SideItem({required this.item, required this.selected, this.trailing});

  final _Destination item;
  final bool selected;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.primary : AppColors.ink;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? AppColors.primarySoft : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadii.md),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => context.go(item.path),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 46),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(
                      selected ? item.selectedIcon : item.icon,
                      size: 22,
                      color: selected ? AppColors.primary : AppColors.muted,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        item.label,
                        style: AppFonts.body(
                          15,
                          weight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: color,
                        ),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SideUser extends StatelessWidget {
  const _SideUser({required this.session});

  final SessionInfo session;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    shape: const Border(top: BorderSide(color: AppColors.line)),
    child: InkWell(
      onTap: () => context.go('/settings/edit-profile'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 16, 14),
        child: Row(
          children: [
            AppAvatar(session.name),
            const SizedBox(width: 12),
            Expanded(
              child: AppRowText(
                session.name,
                titleSize: 15,
                subtitle:
                    '${roleLabel(session.role.name)}'
                    '${session.offline ? ', offline' : ''}',
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

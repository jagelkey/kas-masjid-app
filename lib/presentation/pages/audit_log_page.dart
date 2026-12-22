import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/audit_log.dart';
import 'package:masjid_app/domain/repositories/audit_log_repository.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

/// What happened, in the words of the app. The stored text is partly English
/// ("Updated Transaction: Infak - 50000.0") and repeats the action, which is
/// shown separately.
@visibleForTesting
String auditText(AuditLog log) {
  final text = log.description?.trim() ?? '';
  if (text.isEmpty) return 'Tanpa rincian';
  final match = RegExp(
    r'^(?:(?:Created|Updated|Deleted|Update|Hapus) )?'
    r'(Transaction|Activity|Profile|User|paket qurban|peserta qurban|'
    r'pembayaran qurban): (.*)$',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(text);
  if (match == null) return text;
  final subject = switch (match[1]!.toLowerCase()) {
    'transaction' => 'Transaksi kas',
    'activity' => 'Kegiatan',
    'profile' => 'Profil masjid',
    'user' => 'Pengguna',
    'paket qurban' => 'Paket qurban',
    'peserta qurban' => 'Peserta qurban',
    _ => 'Pembayaran qurban',
  };
  final detail = match[2]!.replaceFirstMapped(
    RegExp(r'(^| - )(\d+(?:\.\d+)?)$'),
    (m) => '${m[1]!.isEmpty ? '' : ', '}${formatRupiah(double.parse(m[2]!))}',
  );
  return '$subject: $detail';
}

String _actorOf(AuditLog log) => log.userName ?? log.userId;

(String, AppTone, IconData) _actionInfo(String action) => switch (action) {
  'CREATE' => ('Tambah', AppTone.ok, Icons.add_rounded),
  'UPDATE' => ('Ubah', AppTone.teal, Icons.edit_outlined),
  'DELETE' => ('Hapus', AppTone.danger, Icons.delete_outline_rounded),
  _ => (action, AppTone.neutral, Icons.history_rounded),
};

class AuditLogPage extends StatefulWidget {
  const AuditLogPage({super.key});

  @override
  State<AuditLogPage> createState() => _AuditLogPageState();
}

class _AuditLogPageState extends State<AuditLogPage> {
  // watchLogs() is newest-first; cap how many we render so the list can't grow
  // unbounded on a long-lived mosque install.
  static const _displayCap = 300;

  // Created ONCE: building it inside build() resubscribed on every keystroke,
  // filter tap and AuthBloc rebuild, flashing a spinner and re-running the
  // whole audit-log query each time.
  late Stream<List<AuditLog>> _logs = GetIt.I<AuditLogRepository>().watchLogs();

  final _searchController = TextEditingController();
  String _query = '';
  String? _action; // null = all actions

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<AuditLog> _filter(List<AuditLog> logs) {
    final q = _query.trim().toLowerCase();
    return logs.where((l) {
      if (_action != null && l.action != _action) return false;
      if (q.isEmpty) return true;
      return auditText(l).toLowerCase().contains(q) ||
          _actorOf(l).toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<AuthBloc, AuthState>(
      buildWhen: isSettledAuthState,
      builder: (context, authState) {
        final allowed = sessionOf(authState)?.role.canManageSettings ?? false;
        return StreamBuilder<List<AuditLog>>(
          stream: allowed ? _logs : null,
          builder: (context, snapshot) => AppPage(
            title: 'Log aktivitas',
            subtitle: 'Catatan perubahan oleh setiap pengguna',
            backTo: '/settings',
            showBack: !AppSize.of(context).isExpanded,
            slivers: (context, width) {
              if (!allowed) {
                return [
                  sliverFill(
                    const AppEmptyState(
                      icon: Icons.lock_outline_rounded,
                      title: 'Akses ditolak',
                      message: 'Hanya admin dan ketua yang bisa membuka ini.',
                    ),
                  ),
                ];
              }
              if (snapshot.hasError) {
                return [
                  sliverFill(
                    AppErrorState(
                      title: 'Log aktivitas belum bisa dimuat',
                      onRetry: () => setState(
                        () => _logs = GetIt.I<AuditLogRepository>().watchLogs(),
                      ),
                    ),
                  ),
                ];
              }
              final logs = snapshot.data;
              if (logs == null) return [sliverBox(const AppSkeleton())];
              if (logs.isEmpty) {
                return [
                  sliverFill(
                    const AppEmptyState(
                      icon: Icons.history_rounded,
                      title: 'Belum ada aktivitas',
                      message:
                          'Setiap data yang ditambah, diubah, atau dihapus '
                          'akan tercatat di sini.',
                    ),
                  ),
                ];
              }
              return _content(logs, width);
            },
          ),
        );
      },
    );
  }

  List<Widget> _content(List<AuditLog> all, double width) {
    final table = width >= kTableWidth;
    final search = AppSearchField(
      controller: _searchController,
      hint: 'Cari rincian atau nama',
      onChanged: (value) => setState(() => _query = value),
    );
    final chips = AppChoiceChips<String?>(
      scroll: !table,
      options: const [
        AppOption(null, 'Semua'),
        AppOption('CREATE', 'Tambah'),
        AppOption('UPDATE', 'Ubah'),
        AppOption('DELETE', 'Hapus'),
      ],
      value: _action,
      onChanged: (value) => setState(() => _action = value),
    );
    final filtered = _filter(all);
    final rows = filtered.take(_displayCap).toList();
    return [
      if (table)
        sliverBox(
          Row(
            children: [
              Expanded(child: search),
              const SizedBox(width: 12),
              chips,
            ],
          ),
          bottom: 16,
        )
      else ...[
        sliverBox(search, bottom: 12),
        sliverBox(chips, bottom: 8),
      ],
      if (rows.isEmpty)
        sliverFill(
          AppEmptyState(
            icon: Icons.search_off_rounded,
            title: 'Tidak ada aktivitas yang cocok',
            message: 'Coba kata lain atau hapus filter.',
            action: OutlinedButton(
              onPressed: () {
                _searchController.clear();
                setState(() {
                  _query = '';
                  _action = null;
                });
              },
              child: const Text('Hapus filter'),
            ),
          ),
        )
      else if (table)
        _table(rows)
      else
        _list(rows),
      if (filtered.length > rows.length)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              'Menampilkan $_displayCap aktivitas terbaru dari '
              '${filtered.length}. Persempit dengan pencarian atau filter.',
              textAlign: TextAlign.center,
              style: AppFonts.body(14, color: AppColors.muted),
            ),
          ),
        ),
    ];
  }

  Widget _table(List<AuditLog> rows) => AppTableSliver(
    columns: const [
      AppColumn('Waktu', flex: 22),
      AppColumn('Tindakan', flex: 16),
      AppColumn('Rincian', flex: 40),
      AppColumn('Oleh', flex: 22),
    ],
    rowCount: rows.length,
    cells: (context, index) {
      final log = rows[index];
      final (label, tone, icon) = _actionInfo(log.action);
      return [
        AppCell('${shortDate(log.createdAt)}, ${clock(log.createdAt)}'),
        AppBadge(label, tone: tone, icon: icon),
        AppCell(auditText(log), maxLines: 3),
        AppCell(_actorOf(log), color: AppColors.muted),
      ];
    },
  );

  Widget _list(List<AuditLog> rows) => SliverList.builder(
    itemCount: rows.length,
    itemBuilder: (context, index) {
      final log = rows[index];
      final day = log.createdAt;
      final first = index == 0 || !sameDay(rows[index - 1].createdAt, day);
      final last =
          index == rows.length - 1 || !sameDay(rows[index + 1].createdAt, day);
      final (label, tone, icon) = _actionInfo(log.action);
      final row = AppCardRow(
        first: first,
        last: last,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              label: label,
              child: AppIconTile(icon, tone: tone, size: 36),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: AppRowText(
                auditText(log),
                titleSize: 15,
                titleWeight: FontWeight.w500,
                subtitle: '${_actorOf(log)}, ${clock(log.createdAt)}',
              ),
            ),
          ],
        ),
      );
      if (!first) return row;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppGroupLabel(relativeDay(day), first: index == 0),
          row,
        ],
      );
    },
  );
}

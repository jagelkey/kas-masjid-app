import 'package:drift/drift.dart' show TableInfo, Variable;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/remote/row_version.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

class SyncCenterPage extends StatefulWidget {
  const SyncCenterPage({super.key});

  @override
  State<SyncCenterPage> createState() => _SyncCenterPageState();
}

class _SyncCenterPageState extends State<SyncCenterPage> {
  late Future<_SyncSnapshot> _snapshotFuture;

  @override
  void initState() {
    super.initState();
    _snapshotFuture = _loadSnapshot();
  }

  Future<_SyncSnapshot> _loadSnapshot() async {
    final db = GetIt.I<AppDatabase>();
    final pendingStatuses = [
      SyncStatus.pendingCreate.index,
      SyncStatus.pendingUpdate.index,
      SyncStatus.pendingDelete.index,
    ];

    final transactionCount = (await (db.select(
      db.transactions,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;
    final activityCount = (await (db.select(
      db.activities,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;
    final profileCount = (await (db.select(
      db.mosqueProfiles,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;
    final userCount = (await (db.select(
      db.users,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;
    final auditCount = (await (db.select(
      db.auditLogs,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;
    final qurbanPackageCount = (await (db.select(
      db.qurbanPackages,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;
    final qurbanParticipantCount = (await (db.select(
      db.qurbanParticipants,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;
    final qurbanPaymentCount = (await (db.select(
      db.qurbanPayments,
    )..where((t) => t.syncStatus.isIn(pendingStatuses))).get()).length;

    // Rows the server permanently rejected (RLS / constraint). They are not
    // retried automatically until edited, so they must be visible here.
    final rejected = <_RejectedItem>[
      for (final r in await (db.select(
        db.transactions,
      )..where((t) => t.syncError.isNotNull())).get())
        _RejectedItem(
          table: db.transactions,
          route: '/transactions',
          id: r.id,
          label: 'Transaksi: ${r.category}',
          message: r.syncError!,
        ),
      for (final r in await (db.select(
        db.activities,
      )..where((t) => t.syncError.isNotNull())).get())
        _RejectedItem(
          table: db.activities,
          route: '/activities',
          id: r.id,
          label: 'Kegiatan: ${r.title}',
          message: r.syncError!,
        ),
      for (final r in await (db.select(
        db.qurbanPackages,
      )..where((t) => t.syncError.isNotNull())).get())
        _RejectedItem(
          table: db.qurbanPackages,
          route: '/qurban/packages',
          id: r.id,
          label: 'Paket qurban: ${r.name}',
          message: r.syncError!,
        ),
      for (final r in await (db.select(
        db.qurbanParticipants,
      )..where((t) => t.syncError.isNotNull())).get())
        _RejectedItem(
          table: db.qurbanParticipants,
          route: '/qurban',
          id: r.id,
          label: 'Peserta qurban: ${r.name}',
          message: r.syncError!,
        ),
      for (final r in await (db.select(
        db.qurbanPayments,
      )..where((t) => t.syncError.isNotNull())).get())
        _RejectedItem(
          table: db.qurbanPayments,
          route: '/qurban',
          id: r.id,
          label: 'Pembayaran qurban #${r.id}',
          message: r.syncError!,
        ),
      for (final r in await (db.select(
        db.mosqueProfiles,
      )..where((t) => t.syncError.isNotNull())).get())
        _RejectedItem(
          table: db.mosqueProfiles,
          route: '/settings',
          id: r.id,
          label: 'Profil masjid',
          message: r.syncError!,
        ),
      for (final r in await (db.select(
        db.users,
      )..where((t) => t.syncError.isNotNull())).get())
        _RejectedItem(
          table: db.users,
          route: '/settings/users',
          id: r.id,
          label: 'Pengguna: ${r.fullName ?? r.email}',
          message: r.syncError!,
        ),
    ];

    return _SyncSnapshot(
      rejected: rejected,
      transactionCount: transactionCount,
      activityCount: activityCount,
      profileCount: profileCount,
      userCount: userCount,
      auditCount: auditCount,
      qurbanPackageCount: qurbanPackageCount,
      qurbanParticipantCount: qurbanParticipantCount,
      qurbanPaymentCount: qurbanPaymentCount,
    );
  }

  void _refresh() {
    setState(() {
      _snapshotFuture = _loadSnapshot();
    });
  }

  /// Clears the rejection so the next sync pushes the row again (e.g. after
  /// an admin fixed the user's role or the conflicting data on the server).
  Future<void> _retryRejected(_RejectedItem item) async {
    final db = GetIt.I<AppDatabase>();
    await db.customUpdate(
      'UPDATE ${item.table.actualTableName} '
      'SET sync_error = NULL, sync_error_revision = NULL WHERE id = ?',
      variables: [Variable.withInt(item.id)],
      updates: {item.table},
    );
    if (!mounted) return;
    _refresh();
    await context.read<SyncCubit>().forceSync();
  }

  Future<void> _resolveConflict(
    _RejectedItem item, {
    required bool keepMine,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final cubit = context.read<SyncCubit>();
    try {
      await GetIt.I<SyncService>().resolveConflict(
        item.table.actualTableName,
        item.id,
        keepMine: keepMine,
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Belum bisa: $e')));
      if (mounted) _refresh();
      return;
    }
    if (!mounted) return;
    _refresh();
    await cubit.forceSync();
  }

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<SyncCubit, SyncState>(
      listener: (context, state) {
        if (!state.isSyncing) _refresh();
      },
      builder: (context, sync) {
        final button = FilledButton.icon(
          onPressed: sync.isSyncing
              ? null
              : () => context.read<SyncCubit>().forceSync(),
          style: AppSize.of(context).isCompact
              ? FilledButton.styleFrom(minimumSize: const Size(64, 52))
              : null,
          icon: sync.isSyncing
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.sync_rounded, size: 20),
          label: Text(
            sync.isSyncing ? 'Menyinkronkan...' : 'Sinkronkan sekarang',
          ),
        );
        return FutureBuilder<_SyncSnapshot>(
          future: _snapshotFuture,
          builder: (context, snapshot) => AppPage(
            title: 'Sinkronisasi',
            backTo: '/settings',
            showBack: !AppSize.of(context).isExpanded,
            maxWidth: 1040,
            actions: [button],
            bottomBar: AppSize.of(context).isCompact
                ? SizedBox(width: double.infinity, child: button)
                : null,
            onRefresh: () async {
              _refresh();
              await _snapshotFuture;
            },
            slivers: (context, width) => [
              if (snapshot.hasError)
                sliverFill(
                  AppErrorState(
                    title: 'Antrean belum bisa dimuat',
                    message: '${snapshot.error}',
                    onRetry: _refresh,
                  ),
                )
              else if (!snapshot.hasData)
                sliverBox(const AppSkeleton())
              else ...[
                sliverBox(_banner(sync, snapshot.data!), bottom: 12),
                sliverBox(
                  snapshot.data!.rejected.isEmpty
                      ? _queue(snapshot.data!)
                      : AppColumns(
                          width: width,
                          gap: width < 640 ? 12 : 24,
                          leftFlex: width < 640 ? 1 : 8,
                          rightFlex: width < 640 ? 1 : 7,
                          // What needs a decision comes first on phones.
                          left: [
                            if (width < 640)
                              _rejected(snapshot.data!)
                            else
                              _queue(snapshot.data!),
                          ],
                          right: [
                            if (width < 640)
                              _queue(snapshot.data!)
                            else
                              _rejected(snapshot.data!),
                          ],
                        ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _banner(SyncState sync, _SyncSnapshot data) {
    final count = data.totalPending;
    if (sync.isSyncing) {
      return const AppStatusBanner(
        icon: Icons.sync_rounded,
        title: 'Sinkronisasi sedang berjalan',
        message: 'Anda tetap bisa memakai aplikasi.',
      );
    }
    if (!sync.isSuccess) {
      return AppStatusBanner(
        icon: Icons.cloud_off_rounded,
        tone: AppBannerTone.danger,
        title: 'Sinkronisasi gagal',
        message: sync.errorMessages.isEmpty
            ? 'Data tetap tersimpan aman di perangkat ini.'
            : sync.errorMessages.first,
      );
    }
    if (count == 0) {
      return const AppStatusBanner(
        icon: Icons.cloud_done_outlined,
        tone: AppBannerTone.success,
        title: 'Semua perubahan sudah terkirim',
      );
    }
    return AppStatusBanner(
      icon: Icons.cloud_upload_outlined,
      tone: AppBannerTone.warning,
      title: '$count perubahan menunggu dikirim',
      message:
          'Data tersimpan aman di perangkat ini dan dikirim otomatis saat ada '
          'internet.',
    );
  }

  Widget _rejected(_SyncSnapshot data) => AppStack(
    gap: 10,
    children: [
      AppStack(
        gap: 0,
        children: [
          AppSectionTitle(title: 'Ditolak server (${data.rejected.length})'),
          Text(
            'Tidak dikirim ulang otomatis. Perbaiki datanya, atau minta admin '
            'memeriksa hak akses, lalu kirim lagi.',
            style: AppFonts.body(14, color: AppColors.muted, height: 1.5),
          ),
        ],
      ),
      for (final item in data.rejected)
        AppCard(
          padding: const EdgeInsets.all(16),
          child: AppStack(
            gap: 12,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AppIconTile(
                    Icons.error_outline_rounded,
                    tone: AppTone.danger,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppRowText(
                      item.label,
                      subtitle: item.message,
                      subtitleLines: 6,
                    ),
                  ),
                ],
              ),
              if (item.message.startsWith(syncConflictPrefix))
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () =>
                            _resolveConflict(item, keepMine: false),
                        child: const Text('Pakai versi server'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _resolveConflict(item, keepMine: true),
                        child: const Text('Kirim versi saya'),
                      ),
                    ),
                  ],
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => context.go(item.route),
                        child: const Text('Buka data'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _retryRejected(item),
                        child: const Text('Kirim lagi'),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
    ],
  );

  Widget _queue(_SyncSnapshot data) {
    final rows = [
      (
        Icons.account_balance_wallet_outlined,
        'Transaksi kas',
        data.transactionCount,
        '/transactions',
      ),
      (
        Icons.calendar_today_outlined,
        'Kegiatan',
        data.activityCount,
        '/activities',
      ),
      (
        Icons.volunteer_activism_outlined,
        'Qurban',
        data.qurbanCount,
        '/qurban',
      ),
      (Icons.mosque_outlined, 'Profil masjid', data.profileCount, '/settings'),
      (Icons.group_outlined, 'Pengguna', data.userCount, '/settings/users'),
      (
        Icons.history_rounded,
        'Log aktivitas',
        data.auditCount,
        '/settings/audit-logs',
      ),
    ];
    return AppStack(
      gap: 0,
      children: [
        const AppSectionTitle(title: 'Antrean di perangkat ini'),
        for (final (i, (icon, title, count, route)) in rows.indexed)
          AppActionTile(
            icon: icon,
            title: title,
            tone: count > 0 ? AppTone.warning : AppTone.ok,
            first: i == 0,
            last: i == rows.length - 1,
            onTap: () => context.go(route),
            trailing: count > 0
                ? AppBadge('$count antre', tone: AppTone.warning)
                : Text(
                    'Terkirim',
                    style: AppFonts.body(14, color: AppColors.muted),
                  ),
          ),
      ],
    );
  }
}

class _RejectedItem {
  final TableInfo table;

  /// Where the record can be corrected.
  final String route;
  final int id;
  final String label;
  final String message;

  const _RejectedItem({
    required this.table,
    required this.route,
    required this.id,
    required this.label,
    required this.message,
  });
}

class _SyncSnapshot {
  final List<_RejectedItem> rejected;
  final int transactionCount;
  final int activityCount;
  final int profileCount;
  final int userCount;
  final int auditCount;
  final int qurbanPackageCount;
  final int qurbanParticipantCount;
  final int qurbanPaymentCount;

  const _SyncSnapshot({
    this.rejected = const [],
    required this.transactionCount,
    required this.activityCount,
    required this.profileCount,
    required this.userCount,
    required this.auditCount,
    required this.qurbanPackageCount,
    required this.qurbanParticipantCount,
    required this.qurbanPaymentCount,
  });

  int get qurbanCount =>
      qurbanPackageCount + qurbanParticipantCount + qurbanPaymentCount;

  int get totalPending =>
      transactionCount +
      activityCount +
      profileCount +
      userCount +
      auditCount +
      qurbanCount;
}

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/di/injection.dart';
import 'package:masjid_app/core/services/pdf_service.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/qurban_widgets.dart';

export 'package:masjid_app/presentation/pages/qurban_participant_detail_page.dart';

class QurbanPage extends StatefulWidget {
  const QurbanPage({super.key});

  @override
  State<QurbanPage> createState() => _QurbanPageState();
}

class _QurbanPageState extends State<QurbanPage> {
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    // The filter outlives this page (it is in the bloc): show the text that is
    // still narrowing the list.
    final state = context.read<QurbanBloc>().state;
    _searchController = TextEditingController(
      text: state is QurbanLoaded ? state.query : '',
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _filter(String query, QurbanProgressStatus? status) => context
      .read<QurbanBloc>()
      .add(ApplyQurbanFilter(query: query, status: status));

  void _open(QurbanParticipantProgress progress) =>
      context.push('/qurban/participant/detail', extra: progress);

  Future<void> _exportPdf(QurbanLoaded state) async {
    final profileState = context.read<ProfileBloc>().state;
    final loaded = profileState is ProfileLoaded ? profileState.profile : null;
    // The pre-sync placeholder must not head an official report.
    final profile = loaded == null || loaded.isPlaceholder ? null : loaded;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Menyiapkan laporan PDF...'),
        duration: Duration(seconds: 2),
      ),
    );
    try {
      await getIt<PdfService>().generateQurbanReport(
        progress: state.filteredProgress,
        summary: QurbanSummary.fromProgress(state.filteredProgress),
        profile: profile,
        period: 'Progress Iuran Qurban',
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Gagal membuat PDF: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    }
  }

  static String _subtitle(QurbanState state) {
    if (state is! QurbanLoaded || state.progress.isEmpty) {
      return 'Cicilan qurban peserta';
    }
    final participants = state.progress.map((p) => p.participant);
    final start = participants
        .map((p) => p.startMonth)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final end = participants
        .map((p) => qurbanMonthAt(p, p.totalMonths - 1))
        .reduce((a, b) => a.isAfter(b) ? a : b);
    return 'Cicilan qurban, ${monthYear(start)} sampai ${monthYear(end)}';
  }

  @override
  Widget build(BuildContext context) {
    final canManage = context.select<AuthBloc, bool>(
      (bloc) => sessionOf(bloc.state)?.role.canManageQurban ?? false,
    );
    final expanded = AppSize.of(context).isExpanded;
    void add() => context.push('/qurban/participant/add');
    void openPackages() => context.push('/qurban/packages');

    return BlocListener<QurbanBloc, QurbanState>(
      listener: showQurbanResult,
      child: BlocBuilder<QurbanBloc, QurbanState>(
        builder: (context, state) {
          final export = state is QurbanLoaded ? () => _exportPdf(state) : null;
          return AppPage(
            title: 'Iuran qurban',
            subtitle: _subtitle(state),
            compactActions: [
              IconButton(
                tooltip: 'Unduh laporan PDF',
                icon: const Icon(Icons.picture_as_pdf_outlined),
                onPressed: export,
              ),
              if (canManage)
                IconButton(
                  tooltip: 'Paket cicilan',
                  icon: const Icon(Icons.sell_outlined),
                  onPressed: openPackages,
                ),
            ],
            actions: [
              OutlinedButton.icon(
                onPressed: export,
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 20),
                label: Text(expanded ? 'Laporan PDF' : 'PDF'),
              ),
              if (canManage) ...[
                OutlinedButton.icon(
                  onPressed: openPackages,
                  icon: const Icon(Icons.sell_outlined, size: 20),
                  label: Text(expanded ? 'Paket cicilan' : 'Paket'),
                ),
                FilledButton.icon(
                  onPressed: add,
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 20),
                  label: const Text('Tambah peserta'),
                ),
              ],
            ],
            fab: canManage
                ? FloatingActionButton.extended(
                    onPressed: add,
                    icon: const Icon(Icons.person_add_alt_1_rounded),
                    label: const Text('Peserta'),
                  )
                : null,
            slivers: (context, width) => switch (state) {
              QurbanLoaded() when state.progress.isEmpty => [
                sliverFill(
                  AppEmptyState(
                    icon: Icons.group_add_outlined,
                    title: 'Belum ada peserta qurban',
                    message: canManage
                        ? 'Tambahkan peserta untuk mulai mencatat cicilan.'
                        : 'Peserta yang didaftarkan pengurus akan tampil di '
                              'sini.',
                    action: canManage
                        ? FilledButton.icon(
                            onPressed: add,
                            icon: const Icon(
                              Icons.person_add_alt_1_rounded,
                              size: 20,
                            ),
                            label: const Text('Tambah peserta'),
                          )
                        : null,
                  ),
                ),
              ],
              QurbanLoaded() => _content(state, width),
              QurbanError() => [
                sliverFill(
                  AppErrorState(
                    title: 'Data qurban belum bisa dimuat',
                    message: state.message,
                    onRetry: () => context.read<QurbanBloc>().add(LoadQurban()),
                  ),
                ),
              ],
              _ => [sliverBox(const AppSkeleton())],
            },
          );
        },
      ),
    );
  }

  List<Widget> _content(QurbanLoaded state, double width) {
    final table = width >= kTableWidth;
    final rows = state.filteredProgress;
    final search = AppSearchField(
      controller: _searchController,
      hint: 'Cari peserta',
      onChanged: (query) => _filter(query, state.statusFilter),
    );
    int count(QurbanProgressStatus status) =>
        state.progress.where((p) => p.status == status).length;
    final chips = AppChoiceChips<QurbanProgressStatus?>(
      scroll: !table,
      options: [
        AppOption(null, 'Semua ${state.progress.length}'),
        for (final status in const [
          QurbanProgressStatus.overdue,
          QurbanProgressStatus.current,
          QurbanProgressStatus.paidOff,
          QurbanProgressStatus.notStarted,
          QurbanProgressStatus.overpaid,
        ])
          // Overpayment is rare; its filter only takes up room when needed.
          if (status != QurbanProgressStatus.overpaid ||
              count(status) > 0 ||
              state.statusFilter == status)
            AppOption(
              status,
              '${qurbanStatusInfo(status).$1} ${count(status)}',
            ),
      ],
      value: state.statusFilter,
      onChanged: (status) => _filter(state.query, status),
    );

    return [
      sliverBox(
        _Summary(summary: state.summary, wide: table),
        bottom: table ? 16 : 12,
      ),
      if (width >= kFullTableWidth)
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
        sliverBox(chips, bottom: 12),
      ],
      if (rows.isEmpty)
        sliverFill(
          AppEmptyState(
            icon: Icons.search_off_rounded,
            title: 'Tidak ada peserta yang cocok',
            message: 'Coba nama lain atau hapus filter.',
            action: OutlinedButton(
              onPressed: () {
                _searchController.clear();
                _filter('', null);
              },
              child: const Text('Hapus filter'),
            ),
          ),
        )
      else ...[
        if (table)
          _table(state, rows, width >= kFullTableWidth)
        else
          SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) => AppCardRow(
              first: index == 0,
              last: index == rows.length - 1,
              padding: const EdgeInsets.all(14),
              onTap: () => _open(rows[index]),
              child: _ParticipantRow(
                progress: rows[index],
                plan: qurbanPlanName(rows[index].participant, state.packages),
              ),
            ),
          ),
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: 14),
            child: QurbanMonthLegend(),
          ),
        ),
      ],
    ];
  }

  Widget _table(
    QurbanLoaded state,
    List<QurbanParticipantProgress> rows,
    bool full,
  ) {
    Widget amount(double value) => FittedBox(
      fit: BoxFit.scaleDown,
      child: AppCell(formatNumber(value), weight: FontWeight.w500),
    );
    return AppTableSliver(
      columns: full
          ? const [
              AppColumn('Peserta', flex: 25),
              AppColumn('Cicilan', flex: 23),
              AppColumn('Per bulan (Rp)', flex: 13, end: true),
              AppColumn('Terbayar (Rp)', flex: 13, end: true),
              AppColumn('Sisa (Rp)', flex: 12, end: true),
              AppColumn('Status', flex: 14),
            ]
          : const [
              AppColumn('Peserta', flex: 36),
              AppColumn('Cicilan', flex: 24),
              AppColumn('Terbayar (Rp)', flex: 19, end: true),
              AppColumn('Status', flex: 21),
            ],
      rowCount: rows.length,
      onTap: (index) => _open(rows[index]),
      cells: (context, index) {
        final p = rows[index];
        final months = qurbanMonths(p);
        final paid = months.where((m) => m == QurbanMonth.paid).length;
        final name = Row(
          children: [
            AppAvatar(
              p.participant.name,
              size: 38,
              tone: qurbanStatusInfo(p.status).$2,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: AppRowText(
                p.participant.name,
                titleSize: 15,
                subtitle: qurbanPlanName(p.participant, state.packages),
                subtitleLines: 1,
              ),
            ),
            if (p.participant.syncStatus != SyncStatus.synced)
              const _PendingIcon(),
          ],
        );
        final installments = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            QurbanMonthStrip(p, height: 10),
            const SizedBox(height: 5),
            Text(
              '$paid dari ${months.length} bulan',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFonts.body(14, color: AppColors.muted),
            ),
          ],
        );
        final status = QurbanStatusBadge(p.status);
        return full
            ? [
                name,
                installments,
                amount(p.participant.monthlyAmount),
                amount(p.paidAmount),
                amount(p.remainingAmount),
                status,
              ]
            : [name, installments, amount(p.paidAmount), status];
      },
    );
  }
}

class _PendingIcon extends StatelessWidget {
  const _PendingIcon();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.only(left: 8),
    child: Tooltip(
      message: 'Menunggu dikirim',
      child: Icon(
        Icons.cloud_upload_outlined,
        size: 18,
        color: AppColors.warning,
      ),
    ),
  );
}

class _ParticipantRow extends StatelessWidget {
  const _ParticipantRow({required this.progress, required this.plan});

  final QurbanParticipantProgress progress;
  final String plan;

  @override
  Widget build(BuildContext context) => AppStack(
    gap: 8,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              progress.participant.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFonts.body(16, weight: FontWeight.w600),
            ),
          ),
          if (progress.participant.syncStatus != SyncStatus.synced)
            const _PendingIcon(),
          const SizedBox(width: 8),
          QurbanStatusBadge(progress.status),
        ],
      ),
      QurbanMonthStrip(progress),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 8,
        children: [
          Text(plan, style: AppFonts.body(14, color: AppColors.muted)),
          Text(
            '${formatNumber(progress.paidAmount)} / '
            '${formatNumber(progress.targetAmount)}',
            style: AppFonts.body(14, weight: FontWeight.w500),
          ),
        ],
      ),
    ],
  );
}

class _Summary extends StatelessWidget {
  const _Summary({required this.summary, required this.wide});

  final QurbanSummary summary;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final s = summary;
    final ratio = s.totalTarget <= 0 ? 0.0 : s.totalCollected / s.totalTarget;
    final money = AppStack(
      gap: 8,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 12,
          runSpacing: 2,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                formatRupiah(s.totalCollected),
                style: AppFonts.heading(wide ? 26 : 22),
              ),
            ),
            Text(
              'dari target ${formatRupiah(s.totalTarget)}',
              style: AppFonts.body(14, color: AppColors.muted),
            ),
          ],
        ),
        AppProgressBar(value: ratio, height: 10),
        Text(
          'Terkumpul ${(ratio * 100).floor()}%, '
          'sisa ${formatRupiah(s.totalRemaining)}',
          style: AppFonts.body(14, color: AppColors.muted),
        ),
      ],
    );
    final counts = Wrap(
      spacing: 28,
      runSpacing: 8,
      children: [
        for (final (value, label, color) in [
          (s.participantCount, 'Peserta', AppColors.ink),
          (s.paidOffCount, 'Lunas', AppColors.primary),
          (s.overdueCount, 'Menunggak', AppColors.warning),
        ])
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$value', style: AppFonts.heading(20, color: color)),
              Text(label, style: AppFonts.body(14, color: AppColors.muted)),
            ],
          ),
      ],
    );
    return AppCard(
      padding: EdgeInsets.all(wide ? 22 : 16),
      child: wide
          ? Row(
              children: [
                Expanded(child: money),
                const SizedBox(width: 40),
                counts,
              ],
            )
          : AppStack(children: [money, counts]),
    );
  }
}

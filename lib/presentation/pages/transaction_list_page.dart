import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:masjid_app/core/di/injection.dart';
import 'package:masjid_app/core/services/pdf_service.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/transaction_widgets.dart';

const _typeOptions = [
  AppOption<TransactionType?>(null, 'Semua'),
  AppOption<TransactionType?>(TransactionType.income, 'Masuk'),
  AppOption<TransactionType?>(TransactionType.expense, 'Keluar'),
];

/// The month [range] covers exactly, or null when it is some other period.
DateTime? _monthOf(DateTimeRange? range) =>
    range != null && range == monthRange(range.start) ? range.start : null;

String _periodLabel(DateTimeRange? range) {
  if (range == null) return 'Semua waktu';
  final month = _monthOf(range);
  if (month != null) return monthYear(month);
  return '${shortDate(range.start)} – ${shortDate(range.end)}';
}

class TransactionListPage extends StatefulWidget {
  const TransactionListPage({super.key});

  @override
  State<TransactionListPage> createState() => _TransactionListPageState();
}

class _TransactionListPageState extends State<TransactionListPage> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<Transaction> _search(List<Transaction> transactions) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return transactions;
    final digits = q.replaceAll('.', '');
    return transactions.where((t) {
      return t.category.toLowerCase().contains(q) ||
          (t.description ?? '').toLowerCase().contains(q) ||
          t.amount.toStringAsFixed(0).contains(digits);
    }).toList();
  }

  void _setFilter(
    TransactionLoaded state, {
    required DateTimeRange? range,
    required TransactionType? type,
    required String? category,
  }) {
    // A category that only exists on the other side would leave an empty list
    // the user did not ask for.
    final keepCategory =
        category != null &&
        state.transactions.any(
          (t) => t.category == category && (type == null || t.type == type),
        );
    context.read<TransactionBloc>().add(
      ApplyFilterEvent(
        dateRange: range,
        type: type,
        category: keepCategory ? category : null,
      ),
    );
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  Future<void> _openFilter(TransactionLoaded state) async {
    final draft = ValueNotifier(
      _FilterDraft(
        range: state.filterDateRange,
        type: state.filterType,
        category: state.filterCategory,
      ),
    );
    final result = await showAppOverlay<_FilterDraft>(
      context,
      title: 'Filter transaksi',
      body: (_) => _FilterForm(draft: draft, transactions: state.transactions),
      footer: (overlay) => ValueListenableBuilder(
        valueListenable: draft,
        builder: (context, value, _) {
          final count = _search(
            TransactionBloc.filter(
              state.transactions,
              value.range,
              value.type,
              value.category,
            ),
          ).length;
          return AppOverlayActions(
            secondary: OutlinedButton(
              onPressed: () =>
                  draft.value = _FilterDraft(range: monthRange(DateTime.now())),
              child: const Text('Atur ulang'),
            ),
            primary: FilledButton(
              onPressed: () => Navigator.of(overlay).pop(value),
              child: Text(
                'Tampilkan ${formatNumber(count)} transaksi',
                textAlign: TextAlign.center,
              ),
            ),
          );
        },
      ),
    );
    if (result == null || !mounted) return;
    _setFilter(
      state,
      range: result.range,
      type: result.type,
      category: result.category,
    );
  }

  Future<void> _exportPdf() async {
    final state = context.read<TransactionBloc>().state;
    if (state is! TransactionLoaded) return;
    // Exactly the rows on screen, search included.
    final transactions = _search(state.filteredTransactions);

    final range = state.filterDateRange;
    final type = state.filterType;
    final category = state.filterCategory;
    final query = _query.trim();
    final date = DateFormat('dd MMM yyyy', 'id');
    final parts = [
      if (range != null)
        '${date.format(range.start)} - ${date.format(range.end)}',
      if (type != null)
        type == TransactionType.income ? 'Pemasukan' : 'Pengeluaran',
      if (category != null && category.isNotEmpty) 'Kategori: $category',
      if (query.isNotEmpty) 'Pencarian: $query',
    ];

    final profileState = context.read<ProfileBloc>().state;
    final loaded = profileState is ProfileLoaded ? profileState.profile : null;
    // The pre-sync placeholder must not head an official report.
    final profile = loaded == null || loaded.isPlaceholder ? null : loaded;

    // Say something right away, and say so when it fails: a font or logo fetch
    // can hang, and some devices have no print service.
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Menyiapkan laporan PDF...'),
        duration: Duration(seconds: 2),
      ),
    );
    final totals = _Totals.of(transactions);
    try {
      await getIt<PdfService>().generateReport(
        transactions: transactions,
        period: parts.isEmpty ? 'Semua Transaksi' : parts.join(' | '),
        totalIncome: totals.income,
        totalExpense: totals.expense,
        profile: profile,
        title: 'Laporan Transaksi',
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

  @override
  Widget build(BuildContext context) {
    final canAdd = context.select<AuthBloc, bool>(
      (bloc) => sessionOf(bloc.state)?.role.canManageTransactions ?? false,
    );
    void add() => context.push('/transactions/add');

    // Delete is dispatched from this page (no form is open), so its failure
    // must be surfaced here -- a failed delete used to fail silently.
    // Guarded by isCurrent so add/edit failures, which the form page on top
    // already reports, don't show a second snackbar.
    return BlocListener<TransactionBloc, TransactionState>(
      listenWhen: (previous, current) => current is TransactionOperationFailure,
      listener: (context, state) {
        if (state is! TransactionOperationFailure) return;
        if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
        showAppMessage(context, state.operationMessage, error: true);
      },
      child: BlocBuilder<TransactionBloc, TransactionState>(
        builder: (context, state) => AppPage(
          title: 'Riwayat kas',
          subtitle: 'Pemasukan dan pengeluaran masjid',
          compactActions: [
            IconButton(
              tooltip: 'Unduh laporan PDF',
              icon: const Icon(Icons.picture_as_pdf_outlined),
              onPressed: _exportPdf,
            ),
          ],
          actions: [
            OutlinedButton.icon(
              onPressed: _exportPdf,
              icon: const Icon(Icons.picture_as_pdf_outlined, size: 20),
              label: const Text('Laporan PDF'),
            ),
            if (canAdd)
              FilledButton.icon(
                onPressed: add,
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('Catat transaksi'),
              ),
          ],
          fab: canAdd
              ? FloatingActionButton.extended(
                  onPressed: add,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Catat'),
                )
              : null,
          slivers: (context, width) => switch (state) {
            TransactionLoaded() => _content(state, width, canAdd),
            TransactionError() => [
              sliverFill(
                AppErrorState(
                  title: 'Transaksi belum bisa dimuat',
                  message: state.message,
                  onRetry: () =>
                      context.read<TransactionBloc>().add(LoadTransactions()),
                ),
              ),
            ],
            _ => [sliverBox(const AppSkeleton(rows: 8))],
          },
        ),
      ),
    );
  }

  List<Widget> _content(TransactionLoaded state, double width, bool canAdd) {
    if (state.transactions.isEmpty) {
      return [
        sliverFill(
          AppEmptyState(
            icon: Icons.receipt_long_outlined,
            title: 'Belum ada transaksi',
            message: canAdd
                ? 'Catat pemasukan atau pengeluaran pertama masjid.'
                : 'Transaksi yang dicatat bendahara akan tampil di sini.',
            action: canAdd
                ? FilledButton.icon(
                    onPressed: () => context.push('/transactions/add'),
                    icon: const Icon(Icons.add_rounded, size: 20),
                    label: const Text('Catat transaksi'),
                  )
                : null,
          ),
        ),
      ];
    }

    final rows = _search(state.filteredTransactions);
    final table = width >= kTableWidth;
    void setType(TransactionType? type) => _setFilter(
      state,
      range: state.filterDateRange,
      type: type,
      category: state.filterCategory,
    );
    final period = _PeriodSwitcher(
      range: state.filterDateRange,
      onChanged: (range) => _setFilter(
        state,
        range: range,
        type: state.filterType,
        category: state.filterCategory,
      ),
    );
    final search = AppSearchField(
      controller: _searchController,
      hint: table ? 'Cari kategori atau keterangan' : 'Cari transaksi',
      onChanged: (value) => setState(() => _query = value),
    );
    final summary = _Summary(
      totals: _Totals.of(rows),
      wide: width >= kFullTableWidth,
    );

    return [
      if (table) ...[
        sliverBox(
          Row(
            children: [
              period,
              const SizedBox(width: 20),
              Expanded(child: summary),
            ],
          ),
          bottom: 16,
        ),
        sliverBox(
          Row(
            children: [
              Expanded(child: search),
              const SizedBox(width: 12),
              AppSegmented(
                expand: false,
                options: _typeOptions,
                value: state.filterType,
                onChanged: setType,
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: () => _openFilter(state),
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.ink),
                icon: const Icon(Icons.tune_rounded, size: 20),
                label: const Text('Filter'),
              ),
            ],
          ),
          bottom: 16,
        ),
      ] else ...[
        sliverBox(
          Row(
            children: [
              Expanded(child: search),
              const SizedBox(width: 8),
              IconButton.outlined(
                tooltip: 'Filter lanjutan',
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.surface,
                  side: const BorderSide(color: AppColors.field),
                ),
                icon: const Icon(Icons.tune_rounded),
                onPressed: () => _openFilter(state),
              ),
            ],
          ),
          bottom: 4,
        ),
        sliverBox(Center(child: period), bottom: 4),
        sliverBox(summary, bottom: 12),
        sliverBox(
          AppSegmented(
            options: _typeOptions,
            value: state.filterType,
            onChanged: setType,
          ),
          bottom: 8,
        ),
      ],
      if (state.filterCategory != null)
        sliverBox(
          Align(
            alignment: Alignment.centerLeft,
            child: InputChip(
              label: Text('Kategori: ${state.filterCategory}'),
              labelStyle: AppFonts.body(14, weight: FontWeight.w500),
              backgroundColor: AppColors.primarySoft,
              side: BorderSide.none,
              deleteButtonTooltipMessage: 'Hapus filter kategori',
              onDeleted: () => _setFilter(
                state,
                range: state.filterDateRange,
                type: state.filterType,
                category: null,
              ),
            ),
          ),
          bottom: 8,
        ),
      if (rows.isEmpty)
        sliverFill(_noMatch(state))
      else if (table)
        _table(rows, width >= kFullTableWidth)
      else
        _list(rows),
    ];
  }

  Widget _noMatch(TransactionLoaded state) {
    final narrowed =
        _query.trim().isNotEmpty ||
        state.filterType != null ||
        state.filterCategory != null;
    if (narrowed) {
      return AppEmptyState(
        icon: Icons.search_off_rounded,
        title: 'Tidak ada transaksi yang cocok',
        message:
            'Periode: ${_periodLabel(state.filterDateRange)}. '
            'Coba kata lain atau hapus filter.',
        action: OutlinedButton(
          onPressed: () {
            _clearSearch();
            _setFilter(
              state,
              range: state.filterDateRange,
              type: null,
              category: null,
            );
          },
          child: const Text('Hapus filter'),
        ),
      );
    }
    return AppEmptyState(
      icon: Icons.receipt_long_outlined,
      title: 'Belum ada transaksi di periode ini',
      message: _periodLabel(state.filterDateRange),
      action: OutlinedButton(
        onPressed: () =>
            _setFilter(state, range: null, type: null, category: null),
        child: const Text('Lihat semua waktu'),
      ),
    );
  }

  Widget _list(List<Transaction> rows) => SliverList.builder(
    itemCount: rows.length,
    itemBuilder: (context, index) {
      final t = rows[index];
      final first = index == 0 || !sameDay(rows[index - 1].date, t.date);
      final last =
          index == rows.length - 1 || !sameDay(rows[index + 1].date, t.date);
      final row = AppCardRow(
        first: first,
        last: last,
        onTap: () => showTransactionDetail(context, t),
        child: TransactionRow(t),
      );
      if (!first) return row;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppGroupLabel(relativeDay(t.date), first: index == 0),
          row,
        ],
      );
    },
  );

  Widget _table(List<Transaction> rows, bool full) {
    final totals = _Totals.of(rows);
    final income = formatNumber(totals.income);
    final expense = formatNumber(totals.expense);

    Widget amount(Transaction t, TransactionType type) => t.type != type
        ? const SizedBox.shrink()
        : FittedBox(
            fit: BoxFit.scaleDown,
            child: AppCell(
              formatNumber(t.amount),
              weight: FontWeight.w600,
              color: type == TransactionType.income
                  ? AppColors.primary
                  : AppColors.expense,
            ),
          );
    Widget? flag(Transaction t) => t.syncStatus != SyncStatus.synced
        ? const AppPendingBadge()
        : t.source == TransactionSource.qurban
        ? const AppBadge('Qurban', tone: AppTone.teal)
        : null;
    Widget photos(Transaction t) {
      final count = proofsOf(t).length;
      if (count == 0) return const SizedBox.shrink();
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.image_outlined, size: 18, color: AppColors.muted),
          const SizedBox(width: 6),
          Flexible(child: AppCell('$count foto', maxLines: 1)),
        ],
      );
    }

    return AppTableSliver(
      columns: full
          ? const [
              AppColumn('Tanggal', flex: 11),
              AppColumn('Kategori', flex: 15),
              AppColumn('Keterangan', flex: 28),
              AppColumn('Bukti', flex: 9),
              AppColumn('Masuk (Rp)', flex: 13, end: true),
              AppColumn('Keluar (Rp)', flex: 13, end: true),
              AppColumn('Status', flex: 11),
            ]
          : const [
              AppColumn('Tanggal', flex: 17),
              AppColumn('Transaksi', flex: 45),
              AppColumn('Masuk (Rp)', flex: 19, end: true),
              AppColumn('Keluar (Rp)', flex: 19, end: true),
            ],
      rowCount: rows.length,
      onTap: (index) => showTransactionDetail(context, rows[index]),
      cells: (context, index) {
        final t = rows[index];
        final note = t.description?.trim() ?? '';
        final date = AppCell(shortDate(t.date), maxLines: 2);
        if (full) {
          return [
            date,
            AppCell(t.category, weight: FontWeight.w600),
            AppCell(note),
            photos(t),
            amount(t, TransactionType.income),
            amount(t, TransactionType.expense),
            flag(t) ?? const SizedBox.shrink(),
          ];
        }
        return [
          date,
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: AppCell(
                      t.category,
                      weight: FontWeight.w600,
                      maxLines: 1,
                    ),
                  ),
                  if (flag(t) case final badge?) ...[
                    const SizedBox(width: 8),
                    badge,
                  ],
                ],
              ),
              if (note.isNotEmpty)
                Text(
                  note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.body(14, color: AppColors.muted),
                ),
            ],
          ),
          amount(t, TransactionType.income),
          amount(t, TransactionType.expense),
        ];
      },
      footer: full
          ? ['Jumlah', '', '', '', income, expense, '']
          : ['Jumlah', '', income, expense],
    );
  }
}

class _Totals {
  const _Totals(this.income, this.expense);

  factory _Totals.of(List<Transaction> transactions) {
    var income = 0.0;
    var expense = 0.0;
    for (final t in transactions) {
      if (t.type == TransactionType.income) {
        income += t.amount;
      } else {
        expense += t.amount;
      }
    }
    return _Totals(income, expense);
  }

  final double income;
  final double expense;
}

/// Totals of exactly the rows listed below it.
class _Summary extends StatelessWidget {
  const _Summary({required this.totals, required this.wide});

  final _Totals totals;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final difference = totals.income - totals.expense;
    final format = wide ? formatRupiah : formatNumber;
    Widget part(String label, String value, Color color, bool first) =>
        Expanded(
          child: Container(
            padding: wide
                ? const EdgeInsets.symmetric(horizontal: 18, vertical: 14)
                : const EdgeInsets.fromLTRB(12, 12, 8, 12),
            decoration: first
                ? null
                : const BoxDecoration(
                    border: Border(left: BorderSide(color: AppColors.line)),
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: AppFonts.body(14, color: AppColors.muted)),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    value,
                    // Without this IntrinsicHeight reserves room for wrapping.
                    maxLines: 1,
                    softWrap: false,
                    style: AppFonts.body(
                      wide ? 20 : 15,
                      weight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
    return AppCard(
      padding: EdgeInsets.zero,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            part('Masuk', format(totals.income), AppColors.primary, true),
            part('Keluar', format(totals.expense), AppColors.expense, false),
            part(
              'Selisih',
              '${difference < 0 ? '−' : '+'}${format(difference.abs())}',
              AppColors.ink,
              false,
            ),
          ],
        ),
      ),
    );
  }
}

/// ‹ Desember 2026 ›. For any other period it shows the dates with a button
/// back to the current month.
class _PeriodSwitcher extends StatelessWidget {
  const _PeriodSwitcher({required this.range, required this.onChanged});

  final DateTimeRange? range;
  final ValueChanged<DateTimeRange?> onChanged;

  @override
  Widget build(BuildContext context) {
    final month = _monthOf(range);
    final now = DateTime.now();
    final label = Text(
      _periodLabel(range),
      textAlign: TextAlign.center,
      style: AppFonts.body(16, weight: FontWeight.w600),
    );
    if (month == null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: label),
          IconButton(
            tooltip: 'Kembali ke bulan ini',
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () => onChanged(monthRange(now)),
          ),
        ],
      );
    }
    final isLatest = !month.isBefore(DateTime(now.year, now.month));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Bulan sebelumnya',
          icon: const Icon(Icons.chevron_left_rounded),
          onPressed: () =>
              onChanged(monthRange(DateTime(month.year, month.month - 1))),
        ),
        // Fixed minimum so the arrows stay put while stepping.
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 136),
          child: label,
        ),
        IconButton(
          tooltip: 'Bulan berikutnya',
          icon: const Icon(Icons.chevron_right_rounded),
          onPressed: isLatest
              ? null
              : () => onChanged(
                  monthRange(DateTime(month.year, month.month + 1)),
                ),
        ),
      ],
    );
  }
}

class _FilterDraft {
  const _FilterDraft({this.range, this.type, this.category});

  final DateTimeRange? range;
  final TransactionType? type;
  final String? category;
}

class _FilterForm extends StatelessWidget {
  const _FilterForm({required this.draft, required this.transactions});

  final ValueNotifier<_FilterDraft> draft;
  final List<Transaction> transactions;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: draft,
    builder: (context, value, _) {
      final now = DateTime.now();
      final presets = [
        AppOption<DateTimeRange?>(monthRange(now), 'Bulan ini'),
        AppOption<DateTimeRange?>(
          monthRange(DateTime(now.year, now.month - 1)),
          'Bulan lalu',
        ),
        AppOption<DateTimeRange?>(
          DateTimeRange(
            start: DateTime(now.year, now.month - 2),
            end: monthRange(now).end,
          ),
          '3 bulan',
        ),
        AppOption<DateTimeRange?>(
          DateTimeRange(
            start: DateTime(now.year),
            end: DateTime(now.year, 12, 31),
          ),
          'Tahun ini',
        ),
        const AppOption<DateTimeRange?>(null, 'Semua waktu'),
      ];
      final categories =
          transactions
              .where((t) => value.type == null || t.type == value.type)
              .map((t) => t.category)
              .toSet()
              .toList()
            ..sort();

      void update({
        DateTimeRange? range,
        TransactionType? type,
        String? category,
      }) => draft.value = _FilterDraft(
        range: range,
        type: type,
        category: category,
      );

      Future<void> pick({required bool start}) async {
        final range = value.range;
        final first = DateTime(2020);
        final last = DateTime(now.year + 1, 12, 31);
        final current = (start ? range?.start : range?.end) ?? now;
        final picked = await showDatePicker(
          context: context,
          initialDate: current.isBefore(first)
              ? first
              : current.isAfter(last)
              ? last
              : current,
          firstDate: first,
          lastDate: last,
        );
        if (picked == null) return;
        // The other end follows when the choice would cross it.
        var from = start ? picked : range?.start ?? picked;
        var to = start ? range?.end ?? dateOnly(now) : picked;
        if (from.isAfter(to)) start ? to = from : from = to;
        update(
          range: DateTimeRange(start: from, end: to),
          type: value.type,
          category: value.category,
        );
      }

      final range = value.range;
      return AppStack(
        gap: 18,
        children: [
          AppLabeled(
            label: 'Periode',
            gap: 8,
            child: AppChoiceChips<DateTimeRange?>(
              options: presets,
              value: range,
              onChanged: (r) =>
                  update(range: r, type: value.type, category: value.category),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: AppPickerField(
                  label: 'Dari',
                  value: range == null ? 'Awal' : shortDate(range.start),
                  onTap: () => pick(start: true),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AppPickerField(
                  label: 'Sampai',
                  value: range == null ? 'Sekarang' : shortDate(range.end),
                  onTap: () => pick(start: false),
                ),
              ),
            ],
          ),
          AppLabeled(
            label: 'Jenis',
            gap: 8,
            child: AppSegmented(
              options: _typeOptions,
              value: value.type,
              onChanged: (type) => update(
                range: range,
                type: type,
                category:
                    transactions.any(
                      (t) =>
                          t.category == value.category &&
                          (type == null || t.type == type),
                    )
                    ? value.category
                    : null,
              ),
            ),
          ),
          if (categories.isNotEmpty)
            AppLabeled(
              label: 'Kategori',
              gap: 8,
              child: AppChoiceChips<String?>(
                options: [
                  const AppOption<String?>(null, 'Semua'),
                  for (final c in categories) AppOption<String?>(c, c),
                ],
                value: value.category,
                onChanged: (category) =>
                    update(range: range, type: value.type, category: category),
              ),
            ),
        ],
      );
    },
  );
}

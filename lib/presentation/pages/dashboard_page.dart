import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/activity/activity_bloc.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/activity_widgets.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/pending_changes_builder.dart';
import 'package:masjid_app/presentation/widgets/transaction_widgets.dart';

class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context) {
    final canAdd = context.select<AuthBloc, bool>(
      (bloc) => sessionOf(bloc.state)?.role.canManageTransactions ?? false,
    );
    final mosqueName = context.select<ProfileBloc, String?>((bloc) {
      final state = bloc.state;
      if (state is! ProfileLoaded) return null;
      final profile = state.profile;
      return profile.isPlaceholder ? null : profile.name;
    });
    void add() => context.push('/transactions/add');

    return BlocBuilder<TransactionBloc, TransactionState>(
      builder: (context, state) => AppPage(
        title: 'Beranda',
        compactTitle: mosqueName ?? 'Beranda',
        subtitle: fullDate(DateTime.now()),
        actions: [
          const _SyncButton(),
          if (canAdd)
            FilledButton.icon(
              onPressed: add,
              icon: const Icon(Icons.add_rounded, size: 20),
              label: const Text('Catat transaksi'),
            ),
        ],
        compactActions: const [_SyncButton(iconOnly: true)],
        fab: canAdd
            ? FloatingActionButton.extended(
                onPressed: add,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Catat'),
              )
            : null,
        onRefresh: () => context.read<SyncCubit>().forceSync(),
        slivers: (context, width) => [
          const SliverToBoxAdapter(child: _ConnectionBanners()),
          switch (state) {
            TransactionLoaded() => sliverBox(
              _Content(state: state, width: width, canAdd: canAdd),
            ),
            TransactionError() => sliverFill(
              AppErrorState(
                title: 'Data kas belum bisa dimuat',
                message: state.message,
                onRetry: () =>
                    context.read<TransactionBloc>().add(LoadTransactions()),
              ),
            ),
            _ => sliverBox(const _Loading()),
          },
        ],
      ),
    );
  }
}

class _SyncButton extends StatelessWidget {
  const _SyncButton({this.iconOnly = false});

  final bool iconOnly;

  @override
  Widget build(BuildContext context) => BlocBuilder<SyncCubit, SyncState>(
    builder: (context, state) {
      final icon = state.isSyncing
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.sync_rounded);
      final onPressed = state.isSyncing
          ? null
          : () => context.read<SyncCubit>().forceSync();
      return iconOnly
          ? IconButton(
              icon: icon,
              tooltip: 'Sinkronkan data',
              onPressed: onPressed,
            )
          : OutlinedButton.icon(
              onPressed: onPressed,
              icon: icon,
              label: Text(state.isSyncing ? 'Menyinkronkan...' : 'Sinkronkan'),
            );
    },
  );
}

class _ConnectionBanners extends StatelessWidget {
  const _ConnectionBanners();

  @override
  Widget build(BuildContext context) => Column(
    children: [
      BlocBuilder<AuthBloc, AuthState>(
        buildWhen: isSettledAuthState,
        builder: (context, authState) {
          if (authState is! AuthOffline) return const SizedBox.shrink();
          return const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: AppStatusBanner(
              icon: Icons.wifi_off_rounded,
              title: 'Sedang offline',
              message:
                  'Anda tetap bisa mencatat. Data tersimpan di perangkat dan '
                  'dikirim saat koneksi tersedia.',
              tone: AppBannerTone.warning,
            ),
          );
        },
      ),
      BlocBuilder<SyncCubit, SyncState>(
        builder: (context, syncState) {
          if (syncState.isSuccess || syncState.errorMessages.isEmpty) {
            return const SizedBox.shrink();
          }
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppStatusBanner(
              icon: Icons.cloud_off_rounded,
              title: 'Sinkronisasi tertunda',
              message: syncState.errorMessages.first,
              tone: AppBannerTone.danger,
              onClose: () => context.read<SyncCubit>().clearError(),
              onTap: () => context.go('/settings/sync'),
            ),
          );
        },
      ),
    ],
  );
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => AppStack(
    children: [
      Container(
        height: 176,
        decoration: BoxDecoration(
          color: AppColors.track,
          borderRadius: BorderRadius.circular(14),
        ),
      ),
      const AppSkeleton(rows: 5),
    ],
  );
}

class _Content extends StatelessWidget {
  const _Content({
    required this.state,
    required this.width,
    required this.canAdd,
  });

  final TransactionLoaded state;
  final double width;
  final bool canAdd;

  @override
  Widget build(BuildContext context) {
    final balance = _BalancePanel(state: state);
    final chart = _CashFlowChart(transactions: state.transactions);
    final spending = _Spending(transactions: state.transactions);
    const events = _NextActivities();

    if (width >= 900) {
      return AppColumns(
        width: width,
        leftFlex: 2,
        gap: 24,
        left: [balance, _recent(context, 6)],
        right: [chart, spending, events],
      );
    }
    if (width >= 560) {
      return AppStack(
        gap: 18,
        children: [
          balance,
          AppColumns(
            width: width,
            breakpoint: 560,
            leftFlex: 7,
            rightFlex: 6,
            gap: 18,
            left: [chart],
            right: [spending],
          ),
          AppColumns(
            width: width,
            breakpoint: 560,
            leftFlex: 7,
            rightFlex: 6,
            gap: 18,
            left: [_recent(context, 5)],
            right: const [events],
          ),
        ],
      );
    }
    return AppStack(
      children: [balance, chart, spending, _recent(context, 4), events],
    );
  }

  Widget _recent(BuildContext context, int count) {
    final recent = state.transactions.take(count).toList();
    return AppStack(
      gap: 4,
      children: [
        AppSectionTitle(
          title: 'Transaksi terakhir',
          trailing: recent.isEmpty
              ? null
              : AppLink('Semua', onTap: () => context.go('/transactions')),
        ),
        if (recent.isEmpty)
          AppCard(
            padding: EdgeInsets.zero,
            child: AppEmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'Belum ada transaksi',
              message: canAdd
                  ? 'Catat pemasukan atau pengeluaran pertama.'
                  : 'Transaksi yang dicatat bendahara akan tampil di sini.',
              action: canAdd
                  ? FilledButton.icon(
                      onPressed: () => context.push('/transactions/add'),
                      icon: const Icon(Icons.add_rounded, size: 20),
                      label: const Text('Catat transaksi'),
                    )
                  : null,
            ),
          )
        else
          AppCardList(
            children: [
              for (final t in recent)
                AppCardListItem(
                  onTap: () => showTransactionDetail(context, t),
                  child: TransactionRow(t, showDate: true),
                ),
            ],
          ),
      ],
    );
  }
}

class _BalancePanel extends StatelessWidget {
  const _BalancePanel({required this.state});

  final TransactionLoaded state;

  @override
  Widget build(BuildContext context) {
    final compact = AppSize.of(context).isCompact;
    final month = monthName(DateTime.now());
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: ColoredBox(
        color: AppColors.primaryDark,
        child: Stack(
          children: [
            const Positioned.fill(child: AppLattice()),
            Padding(
              padding: compact
                  ? const EdgeInsets.all(18)
                  : const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
              child: AppStack(
                gap: 6,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text(
                        'Saldo kas',
                        style: AppFonts.body(
                          15,
                          weight: FontWeight.w500,
                          color: AppColors.onDarkMuted,
                        ),
                      ),
                      const _SyncStatus(),
                    ],
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      formatRupiah(state.totalBalance),
                      style: AppFonts.heading(
                        compact ? 32 : 42,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Divider(color: Colors.white.withValues(alpha: 0.22)),
                  const SizedBox(height: 4),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final half = (constraints.maxWidth - 24) / 2;
                      return Wrap(
                        spacing: 24,
                        runSpacing: 12,
                        children: [
                          for (final (label, amount, icon) in [
                            (
                              'Masuk $month',
                              state.incomeThisMonth,
                              Icons.south_west_rounded,
                            ),
                            (
                              'Keluar $month',
                              state.expenseThisMonth,
                              Icons.north_east_rounded,
                            ),
                          ])
                            SizedBox(
                              width: half < 120 ? constraints.maxWidth : half,
                              child: _part(label, amount, icon, compact),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _part(String label, double amount, IconData icon, bool compact) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: AppColors.onDarkMuted),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.body(14, color: AppColors.onDarkMuted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              formatRupiah(amount),
              style: AppFonts.body(
                compact ? 17 : 20,
                weight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ],
      );
}

class _SyncStatus extends StatelessWidget {
  const _SyncStatus();

  @override
  Widget build(BuildContext context) => BlocBuilder<SyncCubit, SyncState>(
    builder: (context, sync) => PendingChangesBuilder(
      builder: (context, count) {
        final (icon, label) = sync.isSyncing
            ? (Icons.sync_rounded, 'Mengirim data...')
            : count > 0
            ? (
                Icons.cloud_upload_outlined,
                '${formatNumber(count)} menunggu dikirim',
              )
            : (Icons.cloud_done_outlined, 'Semua data terkirim');
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: AppColors.onDarkMuted),
            const SizedBox(width: 6),
            Text(
              label,
              style: AppFonts.body(
                14,
                weight: FontWeight.w500,
                color: AppColors.onDarkMuted,
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Money in and out for the current month and the five before it.
class _CashFlowChart extends StatelessWidget {
  const _CashFlowChart({required this.transactions});

  final List<Transaction> transactions;

  static const _months = 6;
  static const _plotHeight = 150.0;
  static const _labelSpace = 24.0;
  static const _axisWidth = 34.0;
  static const _bottomSpace = 30.0;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final months = [
      for (var i = _months - 1; i >= 0; i--) DateTime(now.year, now.month - i),
    ];
    final income = List.filled(_months, 0.0);
    final expense = List.filled(_months, 0.0);
    for (final t in transactions) {
      final index =
          _months -
          1 -
          ((now.year - t.date.year) * 12 + now.month - t.date.month);
      if (index < 0 || index >= _months) continue;
      (t.type == TransactionType.income ? income : expense)[index] += t.amount;
    }

    final highest = [...income, ...expense].reduce(math.max);
    // A small mosque handles hundreds of thousands a month; "0,3 juta" on
    // every bar says less than "300 ribu".
    final (unit, unitLabel) = highest < 1000000
        ? (1000.0, 'ribu')
        : (1000000.0, 'juta');
    final step = _niceStep(highest / unit / 3);
    final top = highest == 0
        ? step * 3
        : math.max(1, (highest / unit / step).ceil()) * step;
    final format = NumberFormat('#,##0.#', 'id');
    String show(double value) => format.format(value / unit);

    return AppCard(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 6,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Arus kas 6 bulan',
                      style: AppFonts.heading(17),
                    ),
                  ),
                  Text(
                    'Dalam $unitLabel rupiah',
                    style: AppFonts.body(14, color: AppColors.muted),
                  ),
                ],
              ),
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Legend(AppColors.incomeMark, 'Masuk'),
                  SizedBox(width: 14),
                  _Legend(AppColors.expenseMark, 'Keluar'),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Semantics(
            label:
                'Grafik batang arus kas ${monthName(months.first)} sampai '
                '${monthName(months.last)}. ${monthName(months.last)}: masuk '
                '${formatRupiah(income.last)}, keluar '
                '${formatRupiah(expense.last)}',
            excludeSemantics: true,
            child: SizedBox(
              height: _plotHeight + _labelSpace + _bottomSpace,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final slot = (constraints.maxWidth - _axisWidth) / _months;
                  final barWidth = ((slot - 8) / 2).clamp(6.0, 18.0);
                  final center = _axisWidth + slot * (_months - 0.5);
                  double above(double value) =>
                      _bottomSpace + value / unit / top * _plotHeight + 2;

                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        top: _labelSpace,
                        child: _chart(
                          months,
                          income,
                          expense,
                          unit,
                          step,
                          top,
                          barWidth,
                          format,
                        ),
                      ),
                      // Only the current month carries its numbers; the rest
                      // show on hover or touch.
                      if (income.last > 0)
                        Positioned(
                          right: constraints.maxWidth - center + 1,
                          bottom: above(income.last),
                          child: _value(show(income.last)),
                        ),
                      if (expense.last > 0)
                        Positioned(
                          left: center + 1,
                          bottom: above(expense.last),
                          child: _value(show(expense.last)),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _value(String text) => Text(
    text,
    textScaler: TextScaler.noScaling,
    style: AppFonts.body(13, weight: FontWeight.w600, height: 1.2),
  );

  /// 1, 2 or 5 times a power of ten, so the axis reads 0, 2, 4, 6.
  static double _niceStep(double raw) {
    if (raw <= 0) return 1;
    final power = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    for (final factor in const [1, 2, 4, 5, 10]) {
      if (raw <= factor * power) return factor * power;
    }
    return 10 * power;
  }

  Widget _chart(
    List<DateTime> months,
    List<double> income,
    List<double> expense,
    double unit,
    double step,
    double top,
    double barWidth,
    NumberFormat format,
  ) {
    BarChartRodData rod(double value, Color color) => BarChartRodData(
      toY: value / unit,
      color: color,
      width: barWidth,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
    );
    const hidden = AxisTitles(sideTitles: SideTitles(showTitles: false));
    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        minY: 0,
        maxY: top,
        gridData: FlGridData(
          drawVerticalLine: false,
          horizontalInterval: step,
          getDrawingHorizontalLine: (_) =>
              const FlLine(color: Color(0xFFE8EFEA), strokeWidth: 1),
        ),
        borderData: FlBorderData(
          border: const Border(bottom: BorderSide(color: AppColors.field)),
        ),
        titlesData: FlTitlesData(
          topTitles: hidden,
          rightTitles: hidden,
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: _axisWidth,
              interval: step,
              getTitlesWidget: (value, meta) => SideTitleWidget(
                meta: meta,
                space: 8,
                child: Text(
                  format.format(value),
                  textScaler: TextScaler.noScaling,
                  style: AppFonts.body(13, color: AppColors.muted, height: 1.2),
                ),
              ),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: _bottomSpace,
              getTitlesWidget: (value, meta) {
                final last = value.toInt() == _months - 1;
                return SideTitleWidget(
                  meta: meta,
                  space: 8,
                  child: Text(
                    monthShort(months[value.toInt()]),
                    textScaler: TextScaler.noScaling,
                    style: AppFonts.body(
                      14,
                      weight: last ? FontWeight.w600 : FontWeight.w400,
                      color: last ? AppColors.ink : AppColors.muted,
                      height: 1.2,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        barTouchData: BarTouchData(
          touchExtraThreshold: const EdgeInsets.all(10),
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => AppColors.ink,
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            getTooltipItem: (group, _, _, _) => BarTooltipItem(
              '${monthYear(months[group.x])}\n',
              AppFonts.body(13, weight: FontWeight.w600, color: Colors.white),
              textAlign: TextAlign.start,
              children: [
                TextSpan(
                  text:
                      'Masuk ${formatRupiah(income[group.x])}\n'
                      'Keluar ${formatRupiah(expense[group.x])}',
                  style: AppFonts.body(13, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
        barGroups: [
          for (var i = 0; i < _months; i++)
            BarChartGroupData(
              x: i,
              barsSpace: 2,
              barRods: [
                rod(income[i], AppColors.incomeMark),
                rod(expense[i], AppColors.expenseMark),
              ],
            ),
        ],
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend(this.color, this.label);

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      const SizedBox(width: 6),
      Text(label, style: AppFonts.body(14, color: AppColors.muted)),
    ],
  );
}

/// Where this month's money went, largest first.
class _Spending extends StatelessWidget {
  const _Spending({required this.transactions});

  final List<Transaction> transactions;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final totals = <String, double>{};
    for (final t in transactions) {
      if (t.type != TransactionType.expense ||
          t.date.year != now.year ||
          t.date.month != now.month) {
        continue;
      }
      totals.update(t.category, (v) => v + t.amount, ifAbsent: () => t.amount);
    }
    final top =
        (totals.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
            .take(4)
            .toList();

    return AppCard(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
      child: AppStack(
        gap: 14,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Pengeluaran ${monthName(now)}',
              style: AppFonts.heading(17),
            ),
          ),
          if (top.isEmpty)
            Text(
              'Belum ada pengeluaran bulan ini.',
              style: AppFonts.body(15, color: AppColors.muted),
            ),
          for (final entry in top)
            AppStack(
              gap: 6,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        entry.key,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.body(15, weight: FontWeight.w500),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      formatRupiah(entry.value),
                      style: AppFonts.body(15, weight: FontWeight.w600),
                    ),
                  ],
                ),
                AppProgressBar(
                  value: entry.value / top.first.value,
                  color: AppColors.expenseMark,
                  track: const Color(0xFFF3E6D8),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _NextActivities extends StatelessWidget {
  const _NextActivities();

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<ActivityBloc, ActivityState>(
        builder: (context, state) {
          final today = dateOnly(DateTime.now());
          final next = state is ActivityLoaded
              ? (state.activities.where((a) => !a.date.isBefore(today)).toList()
                      ..sort((a, b) => a.date.compareTo(b.date)))
                    .take(2)
                    .toList()
              : const [];
          return AppStack(
            gap: 4,
            children: [
              AppSectionTitle(
                title: 'Kegiatan terdekat',
                trailing: AppLink(
                  'Semua',
                  onTap: () => context.go('/activities'),
                ),
              ),
              if (next.isEmpty)
                AppCard(
                  child: Text(
                    'Belum ada kegiatan terjadwal.',
                    style: AppFonts.body(15, color: AppColors.muted),
                  ),
                )
              else
                AppCardList(
                  children: [
                    for (final a in next)
                      AppCardListItem(
                        onTap: () => showActivityDetail(context, a),
                        child: ActivityRow(a),
                      ),
                  ],
                ),
            ],
          );
        },
      );
}

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/pages/qurban_payment_form_page.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/qurban_widgets.dart';

class QurbanParticipantDetailPage extends StatelessWidget {
  final QurbanParticipantProgress progress;

  const QurbanParticipantDetailPage({super.key, required this.progress});

  @override
  Widget build(BuildContext context) {
    final canManage = context.select<AuthBloc, bool>(
      (bloc) => sessionOf(bloc.state)?.role.canManageQurban ?? false,
    );
    return BlocConsumer<QurbanBloc, QurbanState>(
      listener: (context, state) {
        showQurbanResult(context, state);
        if (state is QurbanOperationSuccess && state.shouldPop) {
          AppPage.goBack(context, '/qurban');
        }
      },
      builder: (context, state) {
        final current = _resolveCurrentProgress(state);
        final participant = current.participant;
        final packages = state is QurbanLoaded
            ? state.packages
            : const <QurbanPackage>[];
        final compact = AppSize.of(context).isCompact;

        void edit() =>
            context.push('/qurban/participant/edit', extra: participant);
        void delete() => _confirmDeleteParticipant(context, current);
        final pay = canManage && current.remainingAmount > 0
            ? FilledButton.icon(
                onPressed: () =>
                    context.push('/qurban/payment/add', extra: participant),
                style: compact
                    ? FilledButton.styleFrom(minimumSize: const Size(64, 52))
                    : null,
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('Catat pembayaran'),
              )
            : null;

        return AppPage(
          title: participant.name,
          compactTitle: 'Detail peserta',
          backTo: '/qurban',
          compactActions: [
            if (canManage) ...[
              IconButton(
                tooltip: 'Ubah peserta',
                icon: const Icon(Icons.edit_outlined),
                onPressed: edit,
              ),
              IconButton(
                tooltip: 'Hapus peserta',
                color: AppColors.danger,
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: delete,
              ),
            ],
          ],
          actions: [
            if (canManage) ...[
              IconButton.outlined(
                tooltip: 'Hapus peserta',
                style: IconButton.styleFrom(
                  foregroundColor: AppColors.danger,
                  backgroundColor: AppColors.surface,
                  side: const BorderSide(color: AppColors.field),
                ),
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: delete,
              ),
              OutlinedButton.icon(
                onPressed: edit,
                icon: const Icon(Icons.edit_outlined, size: 20),
                label: const Text('Ubah'),
              ),
            ],
            ?pay,
          ],
          bottomBar: compact && pay != null
              ? SizedBox(width: double.infinity, child: pay)
              : null,
          slivers: (context, width) {
            final top = _Overview(
              progress: current,
              plan: qurbanPlanName(participant, packages),
            );
            final months = _MonthGrid(progress: current);
            final history = _history(context, current, canManage);
            final contact = _Contact(participant: participant);
            return [
              sliverBox(
                width >= 900
                    ? AppColumns(
                        width: width,
                        leftFlex: 3,
                        rightFlex: 2,
                        gap: 24,
                        left: [top, months],
                        right: [history, contact],
                      )
                    : AppStack(
                        gap: 18,
                        children: [
                          top,
                          months,
                          AppColumns(
                            width: width,
                            breakpoint: 600,
                            gap: 18,
                            leftFlex: 7,
                            rightFlex: 6,
                            left: [history],
                            right: [contact],
                          ),
                        ],
                      ),
              ),
            ];
          },
        );
      },
    );
  }

  /// The route carries a snapshot; payments change it while the page is open.
  QurbanParticipantProgress _resolveCurrentProgress(QurbanState state) {
    if (state is! QurbanLoaded) return progress;
    final id = progress.participant.id;
    return state.progress.firstWhere(
      (item) => item.participant.id == id,
      orElse: () => progress,
    );
  }

  Widget _history(
    BuildContext context,
    QurbanParticipantProgress current,
    bool canManage,
  ) {
    final payments = [...current.payments]
      ..sort((a, b) => b.paymentDate.compareTo(a.paymentDate));
    return AppStack(
      gap: 4,
      children: [
        const AppSectionTitle(title: 'Riwayat pembayaran'),
        if (payments.isEmpty)
          AppCard(
            child: Text(
              'Belum ada pembayaran.',
              style: AppFonts.body(15, color: AppColors.muted),
            ),
          )
        else
          AppCardList(
            children: [
              for (final payment in payments)
                AppCardListItem(
                  onTap: () => _showPayment(
                    context,
                    current.participant,
                    payment,
                    canManage,
                  ),
                  child: _PaymentRow(payment),
                ),
            ],
          ),
      ],
    );
  }

  void _showPayment(
    BuildContext context,
    QurbanParticipant participant,
    QurbanPayment payment,
    bool canManage,
  ) {
    final note = payment.note?.trim() ?? '';
    showAppOverlay<void>(
      context,
      title: 'Detail pembayaran',
      side: true,
      body: (_) => AppStack(
        children: [
          Text(
            formatRupiah(payment.amount),
            style: AppFonts.heading(32, color: AppColors.primary),
          ),
          Column(
            children: [
              AppKeyValue('Peserta', participant.name),
              AppKeyValue('Tanggal', fullDate(payment.paymentDate)),
              if (note.isNotEmpty) AppKeyValue('Catatan', note),
              AppKeyValue(
                'Status data',
                payment.syncStatus == SyncStatus.synced
                    ? 'Terkirim ke server'
                    : 'Menunggu dikirim',
              ),
            ],
          ),
        ],
      ),
      footer: !canManage
          ? null
          : (overlay) => AppOverlayActions(
              stretch: true,
              secondary: AppDeleteButton(
                onPressed: () {
                  Navigator.of(overlay).pop();
                  _confirmDeletePayment(context, payment);
                },
              ),
              primary: FilledButton.icon(
                onPressed: () {
                  Navigator.of(overlay).pop();
                  context.push(
                    '/qurban/payment/edit',
                    extra: QurbanPaymentFormArgs(
                      participant: participant,
                      payment: payment,
                    ),
                  );
                },
                icon: const Icon(Icons.edit_outlined, size: 20),
                label: const Text('Ubah pembayaran'),
              ),
            ),
    );
  }

  Future<void> _confirmDeleteParticipant(
    BuildContext context,
    QurbanParticipantProgress current,
  ) async {
    final id = current.participant.id;
    if (id == null) return;
    if (current.payments.isNotEmpty) {
      showAppMessage(
        context,
        'Peserta yang sudah punya pembayaran tidak bisa dihapus. '
        'Hapus pembayarannya lebih dulu.',
      );
      return;
    }
    final bloc = context.read<QurbanBloc>();
    final confirmed = await showAppConfirm(
      context,
      title: 'Hapus peserta ini?',
      message:
          '${current.participant.name} akan dihapus dari daftar qurban. '
          'Tindakan ini tidak bisa dibatalkan.',
      confirmLabel: 'Hapus peserta',
      icon: Icons.delete_outline_rounded,
    );
    // The listener leaves this page once the delete has succeeded, not now.
    if (confirmed) bloc.add(DeleteQurbanParticipant(id));
  }

  Future<void> _confirmDeletePayment(
    BuildContext context,
    QurbanPayment payment,
  ) async {
    final id = payment.id;
    if (id == null) return;
    final bloc = context.read<QurbanBloc>();
    final confirmed = await showAppConfirm(
      context,
      title: 'Hapus pembayaran ini?',
      message:
          'Transaksi kas dari pembayaran ini ikut terhapus dan saldo kas '
          'berubah. Tindakan ini tidak bisa dibatalkan.',
      confirmLabel: 'Hapus pembayaran',
      icon: Icons.delete_outline_rounded,
      item: AppCard(
        padding: const EdgeInsets.all(14),
        child: _PaymentRow(payment),
      ),
    );
    if (confirmed) bloc.add(DeleteQurbanPayment(id));
  }
}

class _PaymentRow extends StatelessWidget {
  const _PaymentRow(this.payment);

  final QurbanPayment payment;

  @override
  Widget build(BuildContext context) {
    final note = payment.note?.trim() ?? '';
    return Row(
      children: [
        const AppIconTile(Icons.payments_outlined),
        const SizedBox(width: 12),
        Expanded(
          child: AppRowText(
            formatRupiah(payment.amount),
            subtitle: [
              shortDate(payment.paymentDate),
              if (note.isNotEmpty) note,
            ].join(' · '),
          ),
        ),
        if (payment.syncStatus != SyncStatus.synced) ...[
          const SizedBox(width: 10),
          const AppPendingBadge(),
        ],
      ],
    );
  }
}

class _Overview extends StatelessWidget {
  const _Overview({required this.progress, required this.plan});

  final QurbanParticipantProgress progress;
  final String plan;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final monthly = '${formatRupiah(p.participant.monthlyAmount)} per bulan';
    final extra = p.paidAmount - p.targetAmount;
    return AppCard(
      padding: const EdgeInsets.all(18),
      child: AppStack(
        children: [
          Row(
            children: [
              AppAvatar(
                p.participant.name,
                size: 48,
                tone: qurbanStatusInfo(p.status).$2,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.participant.name, style: AppFonts.heading(19)),
                    Text(
                      plan == monthly ? monthly : '$plan, $monthly',
                      style: AppFonts.body(14, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: QurbanStatusBadge(p.status),
          ),
          const Divider(),
          LayoutBuilder(
            builder: (context, constraints) {
              final amounts = [
                ('Terbayar', p.paidAmount, AppColors.primary),
                if (extra > 0)
                  ('Kelebihan', extra, AppColors.ink)
                else
                  ('Sisa', p.remainingAmount, AppColors.ink),
                if (p.arrearsAmount > 0)
                  ('Tunggakan', p.arrearsAmount, AppColors.warning),
                ('Target', p.targetAmount, AppColors.ink),
              ];
              // One row when all fit, otherwise pairs: never one left over
              // below a row of three.
              final columns = constraints.maxWidth >= 140 * amounts.length
                  ? amounts.length
                  : 2;
              final width =
                  (constraints.maxWidth - (columns - 1) * 20) / columns;
              return Wrap(
                spacing: 20,
                runSpacing: 14,
                children: [
                  for (final (label, amount, color) in amounts)
                    SizedBox(
                      width: width,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: AppFonts.body(14, color: AppColors.muted),
                          ),
                          const SizedBox(height: 2),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              formatRupiah(amount),
                              style: AppFonts.heading(20, color: color),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({required this.progress});

  final QurbanParticipantProgress progress;

  @override
  Widget build(BuildContext context) {
    final months = qurbanMonths(progress);
    final format = DateFormat('MMM yy', 'id');
    return AppCard(
      padding: const EdgeInsets.all(18),
      child: AppStack(
        gap: 14,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Cicilan ${months.length} bulan',
              style: AppFonts.heading(17),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              // Room for "Sep 26" at the user's font size.
              final cell = MediaQuery.textScalerOf(context).scale(54);
              final columns = ((constraints.maxWidth + 8) / (cell + 8))
                  .floor()
                  .clamp(2, 5);
              final width =
                  (constraints.maxWidth - (columns - 1) * 8) / columns;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var i = 0; i < months.length; i++)
                    SizedBox(
                      width: width.floorToDouble(),
                      child: _cell(
                        months[i],
                        format.format(qurbanMonthAt(progress.participant, i)),
                      ),
                    ),
                ],
              );
            },
          ),
          const QurbanMonthLegend(),
        ],
      ),
    );
  }

  Widget _cell(QurbanMonth month, String label) {
    final (icon, status, color, background) = switch (month) {
      QurbanMonth.paid => (
        Icons.check_rounded,
        'terbayar',
        Colors.white,
        AppColors.primary,
      ),
      QurbanMonth.due => (
        Icons.warning_amber_rounded,
        'jatuh tempo',
        AppColors.warning,
        AppColors.warningSoft,
      ),
      QurbanMonth.upcoming => (
        Icons.schedule_rounded,
        'belum jatuh tempo',
        AppColors.muted,
        AppColors.neutralSoft,
      ),
    };
    return Semantics(
      label: '$label, $status',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(
            color: month == QurbanMonth.due
                ? AppColors.warningMark
                : background,
            width: 2,
          ),
        ),
        child: Column(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              style: AppFonts.body(
                13,
                weight: FontWeight.w600,
                color: color,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Contact extends StatelessWidget {
  const _Contact({required this.participant});

  final QurbanParticipant participant;

  @override
  Widget build(BuildContext context) {
    final p = participant;
    final rows = [
      for (final (label, value) in [
        ('Nomor HP', p.phone?.trim() ?? ''),
        ('Alamat', p.address?.trim() ?? ''),
        ('Mulai', monthYear(p.startMonth)),
        ('Selesai', monthYear(qurbanMonthAt(p, p.totalMonths - 1))),
        ('Catatan', p.notes?.trim() ?? ''),
      ])
        if (value.isNotEmpty) (label, value),
    ];
    return AppCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text('Data peserta', style: AppFonts.heading(17)),
          ),
          const SizedBox(height: 6),
          for (final (i, (label, value)) in rows.indexed)
            AppKeyValue(label, value, last: i == rows.length - 1),
        ],
      ),
    );
  }
}

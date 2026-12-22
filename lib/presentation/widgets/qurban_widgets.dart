import 'package:flutter/material.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

(String, AppTone, IconData) qurbanStatusInfo(
  QurbanProgressStatus status,
) => switch (status) {
  QurbanProgressStatus.notStarted => (
    'Belum mulai',
    AppTone.neutral,
    Icons.schedule_rounded,
  ),
  QurbanProgressStatus.current => ('Lancar', AppTone.teal, Icons.check_rounded),
  QurbanProgressStatus.overdue => (
    'Menunggak',
    AppTone.warning,
    Icons.warning_amber_rounded,
  ),
  QurbanProgressStatus.paidOff => ('Lunas', AppTone.ok, Icons.check_rounded),
  QurbanProgressStatus.overpaid => (
    'Lebih bayar',
    AppTone.ok,
    Icons.add_rounded,
  ),
};

class QurbanStatusBadge extends StatelessWidget {
  const QurbanStatusBadge(this.status, {super.key});

  final QurbanProgressStatus status;

  @override
  Widget build(BuildContext context) {
    final (label, tone, icon) = qurbanStatusInfo(status);
    return AppBadge(label, tone: tone, icon: icon);
  }
}

enum QurbanMonth { paid, due, upcoming }

/// State of every installment month, first to last.
List<QurbanMonth> qurbanMonths(QurbanParticipantProgress progress) {
  final participant = progress.participant;
  final now = DateTime.now();
  final currentMonth = DateTime(now.year, now.month);
  return [
    for (var i = 0; i < participant.totalMonths; i++)
      if (progress.paidAmount >= participant.monthlyAmount * (i + 1))
        QurbanMonth.paid
      // Must agree with the repository's _calculateDueAmount: a month only
      // becomes due once it has fully elapsed (the start month is a grace
      // period), so month N is due when its calendar month is strictly before
      // the current one.
      else if (qurbanMonthAt(participant, i).isBefore(currentMonth))
        QurbanMonth.due
      else
        QurbanMonth.upcoming,
  ];
}

DateTime qurbanMonthAt(QurbanParticipant participant, int index) =>
    DateTime(participant.startMonth.year, participant.startMonth.month + index);

/// What to call a participant's installment. Participants store the amount,
/// not the package, so the name only shows when it cannot be ambiguous.
String qurbanPlanName(
  QurbanParticipant participant,
  List<QurbanPackage> packages,
) {
  final matches = packages
      .where((p) => p.monthlyAmount == participant.monthlyAmount)
      .toList();
  return matches.length == 1
      ? matches.single.name
      : '${formatRupiah(participant.monthlyAmount)} per bulan';
}

/// One segment per month: filled is paid, outlined is due, grey is to come.
class QurbanMonthStrip extends StatelessWidget {
  const QurbanMonthStrip(this.progress, {super.key, this.height = 8});

  final QurbanParticipantProgress progress;
  final double height;

  @override
  Widget build(BuildContext context) {
    final months = qurbanMonths(progress);
    final paid = months.where((m) => m == QurbanMonth.paid).length;
    return Semantics(
      label: '$paid dari ${months.length} bulan terbayar',
      child: Row(
        children: [
          for (var i = 0; i < months.length; i++) ...[
            if (i > 0) const SizedBox(width: 3),
            Expanded(
              child: Container(height: height, decoration: _swatch(months[i])),
            ),
          ],
        ],
      ),
    );
  }
}

BoxDecoration _swatch(QurbanMonth month) => BoxDecoration(
  borderRadius: BorderRadius.circular(2),
  color: switch (month) {
    QurbanMonth.paid => AppColors.primary,
    QurbanMonth.due => AppColors.surface,
    QurbanMonth.upcoming => const Color(0xFFD9E4DD),
  },
  border: month == QurbanMonth.due
      ? Border.all(color: AppColors.warningMark, width: 2)
      : null,
);

class QurbanMonthLegend extends StatelessWidget {
  const QurbanMonthLegend({super.key});

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 16,
    runSpacing: 4,
    children: [
      for (final (month, label) in const [
        (QurbanMonth.paid, 'Terbayar'),
        (QurbanMonth.due, 'Jatuh tempo'),
        (QurbanMonth.upcoming, 'Belum jatuh tempo'),
      ])
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: 14, height: 10, decoration: _swatch(month)),
            const SizedBox(width: 6),
            Text(label, style: AppFonts.body(14, color: AppColors.muted)),
          ],
        ),
    ],
  );
}

/// Shows the result of an operation once. The qurban pages stack on top of
/// each other and all listen to the same bloc; only the visible one speaks.
void showQurbanResult(BuildContext context, QurbanState state) {
  if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
  if (state is QurbanOperationSuccess) {
    showAppMessage(context, state.operationMessage);
  } else if (state is QurbanOperationFailure) {
    showAppMessage(context, state.operationMessage, error: true);
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/domain/entities/activity.dart';
import 'package:masjid_app/domain/entities/transaction.dart' show SyncStatus;
import 'package:masjid_app/presentation/blocs/activity/activity_bloc.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

class ActivityDateBox extends StatelessWidget {
  const ActivityDateBox(this.date, {super.key, this.strong = false});

  final DateTime date;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final color = strong ? Colors.white : AppColors.teal;
    return Container(
      width: 48,
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: strong ? AppColors.primary : AppColors.tealSoft,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${date.day}', style: AppFonts.heading(19, color: color)),
            Text(
              monthShort(date),
              style: AppFonts.body(
                13,
                weight: FontWeight.w600,
                color: color,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ActivityRow extends StatelessWidget {
  const ActivityRow(this.activity, {super.key, this.showType = false});

  final Activity activity;

  /// The kind of activity as a badge, where there is room for it.
  final bool showType;

  @override
  Widget build(BuildContext context) {
    final a = activity;
    final pic = a.picName?.trim() ?? '';
    return Row(
      children: [
        ActivityDateBox(a.date),
        const SizedBox(width: 12),
        Expanded(
          child: AppRowText(
            a.title,
            subtitle: [
              '${weekday(a.date)}, ${clock(a.date)}',
              if (pic.isNotEmpty) pic,
            ].join(' · '),
          ),
        ),
        if (a.syncStatus != SyncStatus.synced) ...[
          const SizedBox(width: 10),
          const AppPendingBadge(),
        ] else if (showType) ...[
          const SizedBox(width: 10),
          AppBadge(a.type, tone: AppTone.neutral),
        ],
      ],
    );
  }
}

Future<void> showActivityDetail(BuildContext context, Activity a) {
  final canManage =
      sessionOf(context.read<AuthBloc>().state)?.role.canManageActivities ??
      false;
  final pic = a.picName?.trim() ?? '';
  final description = a.description?.trim() ?? '';

  return showAppOverlay<void>(
    context,
    title: 'Detail kegiatan',
    side: true,
    body: (_) => AppStack(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ActivityDateBox(a.date, strong: true),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a.title, style: AppFonts.heading(19)),
                  const SizedBox(height: 6),
                  AppBadge(a.type, tone: AppTone.neutral),
                ],
              ),
            ),
          ],
        ),
        Column(
          children: [
            AppKeyValue('Waktu', '${fullDate(a.date)}, ${clock(a.date)}'),
            AppKeyValue(
              'Penanggung jawab',
              pic.isEmpty ? 'Belum ditentukan' : pic,
            ),
            if (a.syncStatus != SyncStatus.synced)
              const AppKeyValue('Status data', 'Menunggu dikirim'),
          ],
        ),
        if (description.isNotEmpty)
          AppLabeled(
            label: 'Deskripsi',
            gap: 4,
            child: SelectableText(
              description,
              style: AppFonts.body(16, height: 1.55),
            ),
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
                _confirmDelete(context, a);
              },
            ),
            primary: FilledButton.icon(
              onPressed: () {
                Navigator.of(overlay).pop();
                context.push('/activities/edit', extra: a);
              },
              icon: const Icon(Icons.edit_outlined, size: 20),
              label: const Text('Ubah kegiatan'),
            ),
          ),
  );
}

Future<void> _confirmDelete(BuildContext context, Activity a) async {
  final id = a.id;
  if (id == null) return;
  final bloc = context.read<ActivityBloc>();
  final confirmed = await showAppConfirm(
    context,
    title: 'Hapus kegiatan ini?',
    message:
        'Kegiatan akan hilang dari jadwal semua pengurus. Tindakan ini '
        'tercatat di log aktivitas dan tidak bisa dibatalkan.',
    confirmLabel: 'Hapus kegiatan',
    icon: Icons.delete_outline_rounded,
    item: AppCard(padding: const EdgeInsets.all(14), child: ActivityRow(a)),
  );
  if (confirmed) bloc.add(DeleteActivityEvent(id));
}

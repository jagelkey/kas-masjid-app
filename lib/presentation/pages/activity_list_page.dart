import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/domain/entities/activity.dart';
import 'package:masjid_app/presentation/blocs/activity/activity_bloc.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/activity_widgets.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

class ActivityListPage extends StatefulWidget {
  const ActivityListPage({super.key});

  @override
  State<ActivityListPage> createState() => _ActivityListPageState();
}

class _ActivityListPageState extends State<ActivityListPage> {
  final _searchController = TextEditingController();
  String _query = '';
  bool _past = false;

  /// A day picked in the calendar; shows that day whatever the tab says.
  DateTime? _day;
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(Activity a) {
    final q = _query.trim().toLowerCase();
    return q.isEmpty ||
        a.title.toLowerCase().contains(q) ||
        a.type.toLowerCase().contains(q) ||
        (a.picName ?? '').toLowerCase().contains(q) ||
        (a.description ?? '').toLowerCase().contains(q);
  }

  /// Upcoming ones soonest first, finished ones latest first.
  List<Activity> _visible(List<Activity> all) {
    final today = dateOnly(DateTime.now());
    final day = _day;
    final rows = all.where((a) {
      if (!_matches(a)) return false;
      if (day != null) return sameDay(a.date, day);
      return a.date.isBefore(today) == _past;
    }).toList();
    rows.sort(
      (a, b) => _past && day == null
          ? b.date.compareTo(a.date)
          : a.date.compareTo(b.date),
    );
    return rows;
  }

  String _groupOf(DateTime date) {
    if (_day != null) return fullDate(date);
    if (_past) return monthYear(date);
    final today = dateOnly(DateTime.now());
    final nextWeek = DateTime(
      today.year,
      today.month,
      today.day + 8 - today.weekday,
    );
    if (date.isBefore(nextWeek)) return 'Pekan ini';
    if (date.isBefore(
      DateTime(nextWeek.year, nextWeek.month, nextWeek.day + 7),
    )) {
      return 'Pekan depan';
    }
    return monthYear(date);
  }

  @override
  Widget build(BuildContext context) {
    final canAdd = context.select<AuthBloc, bool>(
      (bloc) => sessionOf(bloc.state)?.role.canManageActivities ?? false,
    );
    void add() => context.push('/activities/add');

    // A failed delete used to be silent: the row just stayed in the list.
    return BlocListener<ActivityBloc, ActivityState>(
      listenWhen: (_, state) =>
          state is ActivityOperationFailure &&
          state.operationMessage.startsWith('Gagal menghapus'),
      listener: (context, state) => showAppMessage(
        context,
        (state as ActivityOperationFailure).operationMessage,
        error: true,
      ),
      child: BlocBuilder<ActivityBloc, ActivityState>(
        builder: (context, state) => AppPage(
          title: 'Jadwal kegiatan',
          subtitle: 'Agenda masjid dan penanggung jawabnya',
          actions: [
            if (canAdd)
              FilledButton.icon(
                onPressed: add,
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('Tambah kegiatan'),
              ),
          ],
          fab: canAdd
              ? FloatingActionButton.extended(
                  onPressed: add,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Kegiatan'),
                )
              : null,
          slivers: (context, width) => switch (state) {
            ActivityLoaded(:final activities) when activities.isEmpty => [
              sliverFill(
                AppEmptyState(
                  icon: Icons.event_note_outlined,
                  title: 'Belum ada kegiatan',
                  message:
                      'Jadwal pengajian, rapat, dan acara masjid akan tampil '
                      'di sini.',
                  action: canAdd
                      ? FilledButton.icon(
                          onPressed: add,
                          icon: const Icon(Icons.add_rounded, size: 20),
                          label: const Text('Tambah kegiatan'),
                        )
                      : null,
                ),
              ),
            ],
            ActivityLoaded(:final activities) => _content(activities, width),
            ActivityError(:final message) => [
              sliverFill(
                AppErrorState(
                  title: 'Kegiatan belum bisa dimuat',
                  message: message,
                  onRetry: () =>
                      context.read<ActivityBloc>().add(LoadActivities()),
                ),
              ),
            ],
            _ => [sliverBox(const AppSkeleton())],
          },
        ),
      ),
    );
  }

  List<Widget> _content(List<Activity> activities, double width) {
    final rows = _visible(activities);
    final columns = width >= kTableWidth;
    final wide = width >= 800;
    final search = AppSearchField(
      controller: _searchController,
      hint: 'Cari judul, jenis, atau penanggung jawab',
      onChanged: (value) => setState(() => _query = value),
    );
    final tabs = AppSegmented(
      expand: !wide,
      options: const [
        AppOption(false, 'Akan datang'),
        AppOption(true, 'Selesai'),
      ],
      value: _past,
      onChanged: (past) => setState(() {
        _past = past;
        _day = null;
      }),
    );
    final day = _day;
    final list = [
      if (wide)
        sliverBox(
          Row(
            children: [
              Expanded(child: search),
              const SizedBox(width: 12),
              tabs,
            ],
          ),
          bottom: 8,
        )
      else ...[
        sliverBox(search, bottom: 12),
        sliverBox(tabs, bottom: 8),
      ],
      if (day != null)
        sliverBox(
          Align(
            alignment: Alignment.centerLeft,
            child: InputChip(
              label: Text('Hanya ${dayLabel(day)}'),
              labelStyle: AppFonts.body(14, weight: FontWeight.w500),
              backgroundColor: AppColors.primarySoft,
              side: BorderSide.none,
              deleteButtonTooltipMessage: 'Tampilkan semua tanggal',
              onDeleted: () => setState(() => _day = null),
            ),
          ),
        ),
      if (rows.isEmpty) sliverBox(_noMatch()) else _list(rows, wide),
    ];
    if (width < 480) return list;

    final calendar = _Calendar(
      month: _month,
      selected: _day,
      activities: activities,
      onMonthChanged: (month) => setState(() => _month = month),
      onDaySelected: (value) => setState(
        () => _day = _day != null && sameDay(_day!, value) ? null : value,
      ),
    );
    if (!columns) {
      return [
        ...list,
        const SliverToBoxAdapter(child: SizedBox(height: 20)),
        sliverBox(calendar),
      ];
    }
    final gap = wide ? 24.0 : 16.0;
    return [
      SliverCrossAxisGroup(
        slivers: [
          SliverCrossAxisExpanded(
            flex: 1,
            sliver: SliverMainAxisGroup(slivers: list),
          ),
          SliverConstrainedCrossAxis(
            maxExtent: (wide ? 360 : 304) + gap,
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.only(left: gap),
                child: calendar,
              ),
            ),
          ),
        ],
      ),
    ];
  }

  Widget _noMatch() {
    if (_query.trim().isNotEmpty) {
      return AppEmptyState(
        icon: Icons.search_off_rounded,
        title: 'Tidak ada kegiatan yang cocok',
        message: 'Coba kata lain, atau hapus pencarian.',
        action: OutlinedButton(
          onPressed: () {
            _searchController.clear();
            setState(() => _query = '');
          },
          child: const Text('Hapus filter'),
        ),
      );
    }
    return AppEmptyState(
      icon: Icons.event_available_outlined,
      title: _day != null
          ? 'Tidak ada kegiatan di tanggal ini'
          : _past
          ? 'Belum ada kegiatan yang selesai'
          : 'Tidak ada kegiatan mendatang',
    );
  }

  Widget _list(List<Activity> rows, bool wide) => SliverList.builder(
    itemCount: rows.length,
    itemBuilder: (context, index) {
      final a = rows[index];
      final group = _groupOf(a.date);
      final first = index == 0 || _groupOf(rows[index - 1].date) != group;
      final last =
          index == rows.length - 1 || _groupOf(rows[index + 1].date) != group;
      final row = AppCardRow(
        first: first,
        last: last,
        onTap: () => showActivityDetail(context, a),
        child: ActivityRow(a, showType: wide),
      );
      if (!first) return row;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppGroupLabel(group, first: index == 0),
          row,
        ],
      );
    },
  );
}

/// One month with a dot on every day that has something planned.
class _Calendar extends StatelessWidget {
  const _Calendar({
    required this.month,
    required this.selected,
    required this.activities,
    required this.onMonthChanged,
    required this.onDaySelected,
  });

  final DateTime month;
  final DateTime? selected;
  final List<Activity> activities;
  final ValueChanged<DateTime> onMonthChanged;
  final ValueChanged<DateTime> onDaySelected;

  @override
  Widget build(BuildContext context) {
    final busy = {
      for (final a in activities)
        if (a.date.year == month.year && a.date.month == month.month)
          a.date.day,
    };
    final days = DateTime(month.year, month.month + 1, 0).day;
    final offset = month.weekday - 1;
    final weeks = ((offset + days) / 7).ceil();

    return AppCard(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 14),
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Bulan sebelumnya',
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: () =>
                    onMonthChanged(DateTime(month.year, month.month - 1)),
              ),
              Expanded(
                child: Text(
                  monthYear(month),
                  textAlign: TextAlign.center,
                  style: AppFonts.heading(17),
                ),
              ),
              IconButton(
                tooltip: 'Bulan berikutnya',
                icon: const Icon(Icons.chevron_right_rounded),
                onPressed: () =>
                    onMonthChanged(DateTime(month.year, month.month + 1)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ExcludeSemantics(
            child: Row(
              children: [
                for (final name in const [
                  'Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Ahd', //
                ])
                  Expanded(
                    child: Text(
                      name,
                      textAlign: TextAlign.center,
                      textScaler: TextScaler.noScaling,
                      style: AppFonts.body(
                        13,
                        weight: FontWeight.w600,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          for (var week = 0; week < weeks; week++)
            Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(child: _day(week * 7 + i - offset + 1, days, busy)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _day(int day, int days, Set<int> busy) {
    if (day < 1 || day > days) return const SizedBox(height: 44);
    final date = DateTime(month.year, month.month, day);
    final hasEvent = busy.contains(day);
    final isToday = sameDay(date, DateTime.now());
    final isSelected = selected != null && sameDay(date, selected!);
    final color = isToday ? Colors.white : AppColors.ink;
    return Semantics(
      button: true,
      selected: isSelected,
      label: '${dayMonth(date)}${hasEvent ? ', ada kegiatan' : ''}',
      excludeSemantics: true,
      child: Material(
        color: isToday
            ? AppColors.primary
            : isSelected
            ? AppColors.primarySoft
            : Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          side: isSelected
              ? const BorderSide(color: AppColors.primary, width: 2)
              : BorderSide.none,
        ),
        child: InkWell(
          onTap: () => onDaySelected(date),
          child: SizedBox(
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Text(
                  '$day',
                  textScaler: TextScaler.noScaling,
                  style: AppFonts.body(
                    15,
                    weight: hasEvent || isToday
                        ? FontWeight.w700
                        : FontWeight.w400,
                    color: color,
                  ),
                ),
                if (hasEvent)
                  const Positioned(
                    bottom: 4,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.warningMark,
                        shape: BoxShape.circle,
                      ),
                      child: SizedBox.square(dimension: 6),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

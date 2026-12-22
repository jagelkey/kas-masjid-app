import 'package:drift/drift.dart' show Table, TableInfo;
import 'package:get_it/get_it.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';

/// Rows on this device that have not reached the server yet, as counted on the
/// Sinkronisasi page. Emits again whenever one of the tables changes.
Stream<int> watchPendingChanges() {
  if (!GetIt.I.isRegistered<AppDatabase>()) return Stream.value(0);
  final db = GetIt.I<AppDatabase>();
  final tables = <TableInfo<Table, Object?>>[
    db.transactions,
    db.activities,
    db.mosqueProfiles,
    db.users,
    db.auditLogs,
    db.qurbanPackages,
    db.qurbanParticipants,
    db.qurbanPayments,
  ];
  final sum = tables
      .map(
        (t) =>
            '(SELECT COUNT(*) FROM ${t.actualTableName} '
            'WHERE sync_status IN (1, 2, 3))',
      )
      .join(' + ');
  return db
      .customSelect('SELECT $sum AS n', readsFrom: tables.toSet())
      .watchSingle()
      .map((row) => row.read<int>('n'));
}

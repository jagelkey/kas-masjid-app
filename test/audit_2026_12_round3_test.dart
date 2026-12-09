import 'package:bloc_test/bloc_test.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/data/repositories/user_repository_impl.dart';
import 'package:masjid_app/domain/entities/activity.dart';
import 'package:masjid_app/domain/entities/audit_log.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain;
import 'package:masjid_app/domain/entities/user.dart' as domain_user;
import 'package:masjid_app/domain/repositories/activity_repository.dart';
import 'package:masjid_app/domain/repositories/audit_log_repository.dart';
import 'package:masjid_app/presentation/blocs/activity/activity_bloc.dart';

class _NoopAudit implements AuditLogRepository {
  @override
  Future<void> logActivity({
    required String action,
    String? targetTable,
    String? recordId,
    String? description,
  }) async {}

  @override
  Stream<List<AuditLog>> watchLogs() => Stream.value([]);
}

class _FailingActivityRepository implements ActivityRepository {
  @override
  Future<void> addActivity(Activity activity) async =>
      throw Exception('disk full');
  @override
  Future<void> updateActivity(Activity activity) async {}
  @override
  Future<void> deleteActivity(int id) async {}
  @override
  Stream<List<Activity>> watchActivities() => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _activity = Activity(
  title: 'Kajian',
  type: 'Pengajian',
  date: DateTime(2026, 12, 10),
);

void main() {
  group('ActivityBloc operation results', () {
    blocTest<ActivityBloc, ActivityState>(
      'two identical failures in a row are both emitted',
      build: () => ActivityBloc(_FailingActivityRepository()),
      act: (bloc) async {
        bloc.add(AddActivityEvent(_activity));
        await Future<void>.delayed(Duration.zero);
        bloc.add(AddActivityEvent(_activity));
      },
      expect: () => [
        isA<ActivityOperationFailure>(),
        isA<ActivityOperationFailure>(),
      ],
    );

    blocTest<ActivityBloc, ActivityState>(
      'success is emitted even when the list is in an error state',
      build: () => ActivityBloc(_FailingActivityRepository()),
      seed: () => const ActivityError('load failed'),
      act: (bloc) => bloc.add(UpdateActivityEvent(_activity)),
      expect: () => [isA<ActivityOperationSuccess>()],
    );
  });

  group('profiles pull cursor', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('marking a user synced never stamps the device clock', () async {
      final repo = UserRepositoryImpl(db, _NoopAudit());
      await repo.addUser(
        const domain_user.UserEntity(
          remoteId: 'srv-1',
          email: 'a@example.com',
          username: 'aa',
          syncStatus: 0,
        ),
      );
      final row = await repo.getUserByRemoteId('srv-1');
      // Login refresh: caller reports synced.
      await repo.updateUser(row!.copyWith(fullName: 'A', syncStatus: 0));
      final stored = await (db.select(
        db.users,
      )..where((u) => u.remoteId.equals('srv-1'))).getSingle();
      expect(stored.updatedAt, isNull);

      // A local (pending) edit still records when it happened.
      await repo.updateUser(row.copyWith(fullName: 'B', syncStatus: 2));
      final pending = await (db.select(
        db.users,
      )..where((u) => u.remoteId.equals('srv-1'))).getSingle();
      expect(pending.updatedAt, isNotNull);
    });
  });

  group('auto-sync pending counter', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('counts unsynced rows and skips server-rejected ones', () async {
      final service = SyncService(db);
      final counts = <int>[];
      final sub = service.watchPendingCount().listen(counts.add);
      await pumpEventQueue();

      final id = await db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              type: domain.TransactionType.income,
              amount: 1000,
              category: 'Infaq',
              date: DateTime(2026, 12, 10),
              syncStatus: const Value(domain.SyncStatus.pendingCreate),
            ),
          );
      await pumpEventQueue();

      // Rejected at its current revision: no longer pending for auto-sync.
      final row = await (db.select(
        db.transactions,
      )..where((t) => t.id.equals(id))).getSingle();
      await (db.update(db.transactions)..where((t) => t.id.equals(id))).write(
        TransactionsCompanion(
          syncError: const Value('denied'),
          syncErrorRevision: Value(row.localRevision),
        ),
      );
      await pumpEventQueue();

      // Baseline = seed rows the schema creates locally (e.g. packages).
      final base = counts.first;
      expect(counts, [base, base + 1, base]);
      await sub.cancel();
      service.dispose();
    });
  });
}

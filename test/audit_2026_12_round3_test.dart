import 'package:bloc_test/bloc_test.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/data/repositories/qurban_repository_impl.dart';
import 'package:masjid_app/data/repositories/transaction_repository_impl.dart';
import 'package:masjid_app/data/repositories/user_repository_impl.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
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

class _RecordingAudit implements AuditLogRepository {
  final recordIds = <String?>[];
  @override
  Future<void> logActivity({
    required String action,
    String? targetTable,
    String? recordId,
    String? description,
  }) async => recordIds.add(recordId);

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

  group('audit log record ids', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('use the row server id, the same on every device', () async {
      final audit = _RecordingAudit();
      final repo = TransactionRepositoryImpl(db, audit);
      await repo.addTransaction(
        domain.Transaction(
          type: domain.TransactionType.income,
          amount: 5000,
          category: 'Infaq',
          date: DateTime(2026, 12, 10),
        ),
      );
      final row = await db.select(db.transactions).getSingle();
      expect(row.remoteId, isNotNull);
      await repo.updateTransaction(
        domain.Transaction(
          id: row.id,
          type: domain.TransactionType.income,
          amount: 7000,
          category: 'Infaq',
          date: DateTime(2026, 12, 10),
        ),
      );
      await repo.deleteTransaction(row.id);
      expect(audit.recordIds, [row.remoteId, row.remoteId, row.remoteId]);
    });
  });

  group('qurban package names', () {
    late AppDatabase db;
    late QurbanRepositoryImpl repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = QurbanRepositoryImpl(db, _NoopAudit());
    });
    tearDown(() => db.close());

    test('duplicate live names are refused on the device', () async {
      await repo.addPackage(
        const QurbanPackage(name: 'Paket Sapi', monthlyAmount: 300000),
      );
      await expectLater(
        repo.addPackage(
          const QurbanPackage(name: '  paket SAPI ', monthlyAmount: 1),
        ),
        throwsA(isA<Exception>()),
      );
    });

    test(
      'a deleted package frees its name; renaming onto another fails',
      () async {
        await repo.addPackage(
          const QurbanPackage(name: 'Paket A', monthlyAmount: 100000),
        );
        await repo.addPackage(
          const QurbanPackage(name: 'Paket B', monthlyAmount: 100000),
        );
        final rows = await (db.select(
          db.qurbanPackages,
        )..where((t) => t.name.isIn(['Paket A', 'Paket B']))).get();
        final a = rows.firstWhere((r) => r.name == 'Paket A');
        final b = rows.firstWhere((r) => r.name == 'Paket B');

        await expectLater(
          repo.updatePackage(
            QurbanPackage(id: b.id, name: 'Paket A', monthlyAmount: 100000),
          ),
          throwsA(isA<Exception>()),
        );
        // Keeping its own name is fine.
        await repo.updatePackage(
          QurbanPackage(id: b.id, name: 'Paket B', monthlyAmount: 120000),
        );

        await repo.deletePackage(a.id);
        await repo.addPackage(
          const QurbanPackage(name: 'Paket A', monthlyAmount: 100000),
        );
      },
    );
  });

  // Ported from the parallel audit (PR #3).
  group('PR #3 ports', () {
    testWidgets('a FilledButton inside a Row lays out under the app theme', (
      tester,
    ) async {
      // The qurban "Bayar" button sits in a Row; Size.fromHeight in the theme
      // made it throw "BoxConstraints forces an infinite width".
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Row(
              children: [
                const Text('Histori Pembayaran'),
                FilledButton(onPressed: () {}, child: const Text('Bayar')),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Bayar'), findsOneWidget);
    });

    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('a user with audit history can be deleted', () async {
      final repo = UserRepositoryImpl(db, _NoopAudit());
      await repo.addUser(
        const domain_user.UserEntity(
          remoteId: 'srv-9',
          email: 'z@example.com',
          username: 'zz',
          syncStatus: 0,
        ),
      );
      await db
          .into(db.auditLogs)
          .insert(AuditLogsCompanion.insert(userId: 'srv-9', action: 'CREATE'));
      final user = await repo.getUserByRemoteId('srv-9');
      await repo.deleteUser(user!.id!);
      expect(
        (await repo.getUsers()).where((u) => u.remoteId == 'srv-9'),
        isEmpty,
      );
    });

    test('a qurban payment cannot be dated in the future', () async {
      final repo = QurbanRepositoryImpl(db, _NoopAudit());
      await repo.addParticipant(
        QurbanParticipant(
          name: 'Ahmad',
          startMonth: DateTime(2026, 1),
          monthlyAmount: 250000,
        ),
      );
      final participant = await db.select(db.qurbanParticipants).getSingle();
      await expectLater(
        repo.addPayment(
          QurbanPayment(
            participantId: participant.id,
            amount: 250000,
            paymentDate: DateTime.now().add(const Duration(days: 2)),
          ),
        ),
        throwsA(isA<Exception>()),
      );
    });
  });
}

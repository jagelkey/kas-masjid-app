import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain;

/// Schema v8: local_revision is what lets a push detect an edit made while
/// its upload was in flight, and sync_error_revision is what lets a
/// permanently rejected row be skipped until it changes again.
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<int> insertTransaction() => db
      .into(db.transactions)
      .insert(
        TransactionsCompanion.insert(
          type: domain.TransactionType.income,
          amount: 50000,
          category: 'Infaq',
          date: DateTime(2026, 12, 9),
        ),
      );

  Future<TransactionEntity> load(int id) =>
      (db.select(db.transactions)..where((t) => t.id.equals(id))).getSingle();

  test('content edits bump local_revision', () async {
    final id = await insertTransaction();
    expect((await load(id)).localRevision, 0);

    await (db.update(db.transactions)..where((t) => t.id.equals(id))).write(
      const TransactionsCompanion(amount: Value(75000)),
    );
    expect((await load(id)).localRevision, 1);

    await (db.update(db.transactions)..where((t) => t.id.equals(id))).write(
      const TransactionsCompanion(
        syncStatus: Value(domain.SyncStatus.pendingDelete),
      ),
    );
    expect((await load(id)).localRevision, 2);
  });

  test('sync bookkeeping writes do not bump local_revision', () async {
    final id = await insertTransaction();

    // What a push writes before/after uploading.
    await (db.update(db.transactions)..where((t) => t.id.equals(id))).write(
      TransactionsCompanion(
        remoteId: const Value('00000000-0000-4000-8000-000000000001'),
        updatedAt: Value(DateTime.utc(2026, 12, 9, 3)),
        syncError: const Value('denied'),
        syncErrorRevision: const Value(0),
      ),
    );
    expect((await load(id)).localRevision, 0);
  });

  test('rejected row is skipped until it is edited again', () async {
    final id = await insertTransaction();
    const notRejected = CustomExpression<bool>(
      '(sync_error IS NULL OR sync_error_revision IS NOT local_revision)',
    );
    Future<bool> isQueued() async =>
        (await (db.select(db.transactions)
                  ..where((t) => t.id.equals(id) & notRejected))
                .get())
            .isNotEmpty;

    await (db.update(db.transactions)..where((t) => t.id.equals(id))).write(
      const TransactionsCompanion(
        syncError: Value('new row violates row-level security policy'),
        syncErrorRevision: Value(0),
      ),
    );
    expect(await isQueued(), isFalse);

    // The user fixes the data -> revision moves on -> retried.
    await (db.update(db.transactions)..where((t) => t.id.equals(id))).write(
      const TransactionsCompanion(category: Value('Infaq Jumat')),
    );
    expect(await isQueued(), isTrue);
  });

  test('every syncable table has the revision trigger', () async {
    final rows = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'trigger' "
          "AND name LIKE 'trg_%_local_revision'",
        )
        .get();
    expect(rows.map((r) => r.read<String>('name')).toSet(), {
      'trg_transactions_local_revision',
      'trg_qurban_packages_local_revision',
      'trg_qurban_participants_local_revision',
      'trg_qurban_payments_local_revision',
      'trg_activities_local_revision',
      'trg_mosque_profiles_local_revision',
      'trg_users_local_revision',
    });
  });
}

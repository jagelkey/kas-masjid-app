// Two devices changing the same row: a change made on an outdated copy must not
// silently replace the newer one. Self-skips unless the --dart-define values of
// full_backend_integration_test.dart are supplied. Use a TEST project: the
// mosque profile's address is changed and put back, and rows are marked.
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:masjid_app/core/network/retry_reads_client.dart';
import 'package:masjid_app/core/constants/env.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/row_version.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/data/repositories/activity_repository_impl.dart';
import 'package:masjid_app/data/repositories/audit_log_repository_impl.dart';
import 'package:masjid_app/data/repositories/qurban_repository_impl.dart';
import 'package:masjid_app/data/repositories/transaction_repository_impl.dart';
import 'package:masjid_app/domain/entities/activity.dart' as act;
import 'package:masjid_app/domain/entities/qurban.dart' as q;
import 'package:masjid_app/domain/entities/transaction.dart' as domain;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/remote_backend.dart';

class _Device {
  _Device(this.db) : sync = SyncService(db) {
    final audit = AuditLogRepositoryImpl(db, AuthLocalDatasource());
    tx = TransactionRepositoryImpl(db, audit);
    activities = ActivityRepositoryImpl(db, audit);
    qurban = QurbanRepositoryImpl(db, audit);
  }

  final AppDatabase db;
  final SyncService sync;
  late final TransactionRepositoryImpl tx;
  late final ActivityRepositoryImpl activities;
  late final QurbanRepositoryImpl qurban;

  Future<List<String>> run() async => (await syncNow(sync)).errors;

  Future<void> clean() async => expect(await run(), isEmpty);

  /// The local id of the row whose [column] is [value].
  Future<int> id(String table, String column, Object value) async =>
      (await db
              .customSelect(
                'SELECT id FROM $table WHERE $column = ?',
                variables: [Variable(value)],
              )
              .getSingle())
          .read<int>('id');

  /// An offline edit, the way the repositories leave a row behind.
  Future<void> edit(
    String table,
    int id,
    Map<String, Object> values, {
    domain.SyncStatus status = domain.SyncStatus.pendingUpdate,
  }) => db.customStatement(
    'UPDATE $table SET sync_status = ?, '
    '${values.keys.map((k) => '$k = ?').join(', ')} WHERE id = ?',
    [status.index, ...values.values, id],
  );

  Future<Object?> read(String table, int id, String column) async =>
      (await db
              .customSelect('SELECT $column AS v FROM $table WHERE id = $id')
              .getSingleOrNull())
          ?.data['v'];

  Future<int> conflicts() async {
    var count = 0;
    for (final table in [
      'transactions',
      'activities',
      'qurban_packages',
      'qurban_participants',
      'qurban_payments',
      'mosque_profiles',
    ]) {
      count +=
          (await db
                  .customSelect(
                    'SELECT COUNT(*) AS c FROM $table WHERE sync_error LIKE ?',
                    variables: [Variable.withString('$syncConflictPrefix%')],
                  )
                  .getSingle())
              .read<int>('c');
    }
    return count;
  }
}

void main() {
  const url = String.fromEnvironment('TEST_SUPABASE_URL');
  const anonKey = String.fromEnvironment('TEST_SUPABASE_ANON_KEY');
  const email = String.fromEnvironment('TEST_SUPABASE_EMAIL');
  const password = String.fromEnvironment('TEST_SUPABASE_PASSWORD');
  final skip =
      url.isEmpty ||
      anonKey.isEmpty ||
      email.isEmpty ||
      password.isEmpty ||
      !Env.hasValidConfig;

  final marker = 'CONFLICT_${DateTime.now().millisecondsSinceEpoch}';
  late SupabaseClient supabase;

  setUpAll(() async {
    if (skip) {
      debugPrint('Skipping sync conflict test (no TEST_SUPABASE_* values).');
      return;
    }
    useRealNetwork();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: url,
      anonKey: anonKey,
      // As in main.dart.
      httpClient: RetryReadsClient(http.Client()),
    );
    supabase = Supabase.instance.client;
    await supabase.auth.signInWithPassword(email: email, password: password);
  });

  tearDownAll(() async {
    if (skip) return;
    final gone = {'deleted_at': DateTime.now().toUtc().toIso8601String()};
    for (final (table, column) in [
      ('transactions', 'category'),
      ('transactions', 'description'),
      ('activities', 'title'),
      ('qurban_participants', 'name'),
      ('qurban_packages', 'name'),
    ]) {
      await supabase.from(table).update(gone).like(column, '%$marker%');
    }
    await supabase.auth.signOut();
  });

  Future<_Device> device() async {
    final d = _Device(AppDatabase(NativeDatabase.memory()));
    addTearDown(() async {
      d.sync.dispose();
      await d.db.close();
    });
    expect(await d.run(), isEmpty, reason: 'the first sync must be clean');
    return d;
  }

  Future<Map<String, dynamic>> server(
    String table,
    String column,
    String value,
  ) => supabase.from(table).select().eq(column, value).single();

  domain.Transaction income(String category, double amount) =>
      domain.Transaction(
        type: domain.TransactionType.income,
        amount: amount,
        category: category,
        date: DateTime.now(),
      );

  /// Device A and B both hold the same cash row of 1000.
  Future<(_Device, _Device, int, int)> sharedCash(String category) async {
    final a = await device();
    final b = await device();
    await a.tx.addTransaction(income(category, 1000));
    await a.clean();
    await b.clean();
    return (
      a,
      b,
      await a.id('transactions', 'category', category),
      await b.id('transactions', 'category', category),
    );
  }

  Future<num> serverAmount(String category) async =>
      (await server('transactions', 'category', category))['amount'] as num;

  group('cash', () {
    /// B edits offline first, A edits later and syncs first.
    Future<(_Device, _Device, int)> conflicting(String category) async {
      final (a, b, idA, idB) = await sharedCash(category);
      await b.edit('transactions', idB, {'amount': 2000.0});
      await a.edit('transactions', idA, {'amount': 3000.0});
      await a.clean();
      expect((await b.run()).join(), contains(syncConflictPrefix));
      expect(await serverAmount(category), 3000);
      expect(await b.conflicts(), 1);
      // Held back, not retried on every sync, and its own value kept.
      expect(await b.run(), isEmpty);
      expect(await b.read('transactions', idB, 'amount'), 2000);
      return (a, b, idB);
    }

    test('taking the server version drops the outdated edit', () async {
      final category = '${marker}_server';
      final (_, b, idB) = await conflicting(category);

      await b.sync.resolveConflict('transactions', idB, keepMine: false);
      await b.clean();

      expect(await b.read('transactions', idB, 'amount'), 3000);
      expect(
        await b.read('transactions', idB, 'sync_status'),
        domain.SyncStatus.synced.index,
      );
      expect(await b.conflicts(), 0);
      expect(await serverAmount(category), 3000);
    }, skip: skip);

    test('keeping my version sends it, and the others receive it', () async {
      final category = '${marker}_mine';
      final (a, b, idB) = await conflicting(category);

      await b.sync.resolveConflict('transactions', idB, keepMine: true);
      await b.clean();
      await a.clean();

      expect(await serverAmount(category), 2000);
      expect(await b.conflicts(), 0);
      expect(
        await a.read(
          'transactions',
          await a.id('transactions', 'category', category),
          'amount',
        ),
        2000,
      );
    }, skip: skip);

    test('my version never overwrites a change not yet shown', () async {
      final category = '${marker}_again';
      final (a, b, idB) = await conflicting(category);
      final idA = await a.id('transactions', 'category', category);
      await a.edit('transactions', idA, {'amount': 4000.0});
      await a.clean();

      await expectLater(
        b.sync.resolveConflict('transactions', idB, keepMine: true),
        throwsA(isA<SyncRejectedException>()),
      );
      expect(await b.run(), isEmpty);
      expect(await serverAmount(category), 4000);
      expect(
        await b.read('transactions', idB, 'sync_error'),
        contains('Rp 4.000'),
      );

      // Now it has been shown, the same choice goes through.
      await b.sync.resolveConflict('transactions', idB, keepMine: true);
      await b.clean();
      expect(await serverAmount(category), 2000);
    }, skip: skip);

    test('edits one after another are not conflicts', () async {
      final category = '${marker}_sequence';
      final (a, b, idA, idB) = await sharedCash(category);

      for (final amount in [1100.0, 1200.0, 1300.0]) {
        await a.edit('transactions', idA, {'amount': amount});
        await a.clean();
      }
      await b.clean();
      await b.edit('transactions', idB, {'amount': 1400.0});
      await b.clean();

      expect(await serverAmount(category), 1400);
    }, skip: skip);

    test('retrying a create whose answer was lost is safe', () async {
      final category = '${marker}_retry';
      final (a, b, idA, idB) = await sharedCash(category);
      Future<void> retry() => a.edit('transactions', idA, {
        'amount': 1000.0,
      }, status: domain.SyncStatus.pendingCreate);

      // As if A never heard back from its first push.
      await retry();
      await a.clean();

      // Meanwhile B corrected it: the retry must not undo that.
      await b.edit('transactions', idB, {'amount': 5000.0});
      await b.clean();
      await retry();
      expect((await a.run()).join(), contains(syncConflictPrefix));
      expect(await serverAmount(category), 5000);

      // Choosing this device's version must work for a "new" row too.
      await a.sync.resolveConflict('transactions', idA, keepMine: true);
      await a.clean();
      expect(await serverAmount(category), 1000);
      expect(await a.conflicts(), 0);
    }, skip: skip);

    test('a row synced by the previous version can still be edited', () async {
      final category = '${marker}_legacy';
      final (a, _, idA, _) = await sharedCash(category);
      final row = await server('transactions', 'category', category);
      final seconds =
          DateTime.parse(row['updated_at'] as String).millisecondsSinceEpoch ~/
          1000;

      await a.edit('transactions', idA, {
        'server_version': '$secondsVersionPrefix$seconds',
        'amount': 1500.0,
      });
      await a.clean();

      expect(await serverAmount(category), 1500);
    }, skip: skip);

    test('a delete still wins over an outdated edit', () async {
      final category = '${marker}_delete';
      final (a, b, idA, idB) = await sharedCash(category);

      await a.tx.deleteTransaction(idA);
      await a.clean();
      await b.edit('transactions', idB, {'amount': 9000.0});
      await b.clean();

      expect(await b.read('transactions', idB, 'id'), isNull);
    }, skip: skip);
  });

  /// B edits a row offline, A edits it later and syncs first: the server keeps
  /// A's [theirs], B is told, and can then take it.
  Future<void> expectConflict({
    required _Device a,
    required _Device b,
    required String table,
    required String column,
    required Object key,
    required String field,
    required Object theirs,
    required Object mine,
  }) async {
    final idA = await a.id(table, column, key);
    final idB = await b.id(table, column, key);
    await b.edit(table, idB, {field: mine});
    await a.edit(table, idA, {field: theirs});
    await a.clean();
    expect((await b.run()).join(), contains(syncConflictPrefix), reason: table);

    final row = await server(
      table,
      'id',
      (await a.read(table, idA, 'remote_id'))! as String,
    );
    expect(row[field], theirs, reason: table);

    await b.sync.resolveConflict(table, idB, keepMine: false);
    await b.clean();
    expect(await b.read(table, idB, field), theirs, reason: table);
    expect(await b.conflicts(), 0, reason: table);
  }

  test('a participant deleted elsewhere is not left behind', () async {
    final name = '${marker}_gone';
    final a = await device();
    final b = await device();
    await a.qurban.addParticipant(
      q.QurbanParticipant(
        name: name,
        startMonth: DateTime.now(),
        monthlyAmount: 250000,
      ),
    );
    await a.clean();
    await b.clean();
    final idB = await b.id('qurban_participants', 'name', name);

    await a.qurban.deleteParticipant(
      await a.id('qurban_participants', 'name', name),
    );
    await a.clean();
    await b.edit('qurban_participants', idB, {'phone': '0833'});
    await b.clean();

    expect(await b.read('qurban_participants', idB, 'id'), isNull);
  }, skip: skip);

  test('activities are protected', () async {
    final title = '${marker}_activity';
    final a = await device();
    final b = await device();
    await a.activities.addActivity(
      act.Activity(title: title, type: 'Pengajian', date: DateTime.now()),
    );
    await a.clean();
    await b.clean();

    await expectConflict(
      a: a,
      b: b,
      table: 'activities',
      column: 'title',
      key: title,
      field: 'pic_name',
      theirs: 'Ustadz A',
      mine: 'Ustadz B',
    );
  }, skip: skip);

  test('qurban packages, participants and payments are protected', () async {
    final name = '${marker}_qurban';
    final a = await device();
    final b = await device();
    await a.qurban.addPackage(
      q.QurbanPackage(name: name, monthlyAmount: 300000),
    );
    await a.qurban.addParticipant(
      q.QurbanParticipant(
        name: name,
        startMonth: DateTime.now(),
        monthlyAmount: 250000,
      ),
    );
    await a.qurban.addPayment(
      q.QurbanPayment(
        participantId: await a.id('qurban_participants', 'name', name),
        amount: 100000,
        paymentDate: DateTime.now(),
        note: name,
      ),
    );
    await a.clean();
    await b.clean();

    await expectConflict(
      a: a,
      b: b,
      table: 'qurban_packages',
      column: 'name',
      key: name,
      field: 'monthly_amount',
      theirs: 350000.0,
      mine: 400000.0,
    );
    await expectConflict(
      a: a,
      b: b,
      table: 'qurban_participants',
      column: 'name',
      key: name,
      field: 'phone',
      theirs: '0811',
      mine: '0822',
    );

    // A payment and its cash entry are two rows; one choice settles both.
    Future<void> pay(_Device d, double amount) async {
      await d.qurban.updatePayment(
        q.QurbanPayment(
          id: await d.id('qurban_payments', 'note', name),
          participantId: await d.id('qurban_participants', 'name', name),
          amount: amount,
          paymentDate: DateTime.now(),
          note: name,
        ),
      );
    }

    await pay(b, 150000);
    await pay(a, 200000);
    await a.clean();
    expect((await b.run()).join(), contains(syncConflictPrefix));
    final paymentB = await b.id('qurban_payments', 'note', name);
    await b.sync.resolveConflict('qurban_payments', paymentB, keepMine: true);
    await b.clean();

    final payment = await server('qurban_payments', 'note', name);
    final cash = await server(
      'transactions',
      'id',
      payment['transaction_id'] as String,
    );
    expect(payment['amount'], 150000);
    expect(cash['amount'], 150000);
    expect(await b.conflicts(), 0);
  }, skip: skip);

  test('the mosque profile is protected', () async {
    final before = await supabase
        .from('mosque_profiles')
        .select()
        .order('created_at', ascending: true)
        .limit(1)
        .single();
    addTearDown(
      () => supabase
          .from('mosque_profiles')
          .update({'address': before['address']})
          .eq('id', before['id'] as String),
    );
    final a = await device();
    final b = await device();

    await expectConflict(
      a: a,
      b: b,
      table: 'mosque_profiles',
      column: 'remote_id',
      key: before['id'] as String,
      field: 'address',
      theirs: '${marker}_alamat_a',
      mine: '${marker}_alamat_b',
    );
  }, skip: skip);
}

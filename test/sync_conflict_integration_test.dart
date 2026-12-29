// Two devices changing the same row: a change made on an outdated copy must not
// silently replace the newer one. Self-skips unless the --dart-define values of
// full_backend_integration_test.dart are supplied. Use a TEST project, signed
// in as its admin: rows are marked, accounts are created and deleted, and the
// mosque profile's address and the admin's own name are changed and put back.
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:masjid_app/core/network/retry_reads_client.dart';
import 'package:masjid_app/core/constants/env.dart';
import 'package:masjid_app/core/services/admin_user_service.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/row_version.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/data/repositories/activity_repository_impl.dart';
import 'package:masjid_app/data/repositories/audit_log_repository_impl.dart';
import 'package:masjid_app/data/repositories/qurban_repository_impl.dart';
import 'package:masjid_app/data/repositories/transaction_repository_impl.dart';
import 'package:masjid_app/data/repositories/user_repository_impl.dart';
import 'package:masjid_app/domain/entities/activity.dart' as act;
import 'package:masjid_app/domain/entities/qurban.dart' as q;
import 'package:masjid_app/domain/entities/transaction.dart' as domain;
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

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

  group('users', () {
    final created = <String>[];
    var count = 0;

    tearDownAll(() async {
      if (skip) return;
      for (final id in created) {
        await AdminUserService(supabase).deleteUser(id);
      }
    });

    /// A new viewer account; its password is rahasia-<username>.
    Future<String> newUser() async {
      final name = '${marker}_user${++count}'.toLowerCase();
      final result = await AdminUserService(supabase).createUser(
        email: '$name@example.test',
        password: 'rahasia-$name',
        fullName: name,
        username: name,
        role: 'viewer',
      );
      expect(result.message, isNull);
      created.add(result.userId!);
      return result.userId!;
    }

    /// Devices A and B both holding a new account.
    Future<(_Device, _Device, int, int, String)> sharedUser() async {
      final userId = await newUser();
      final a = await device();
      final b = await device();
      return (
        a,
        b,
        await a.id('users', 'remote_id', userId),
        await b.id('users', 'remote_id', userId),
        userId,
      );
    }

    Future<Map<String, dynamic>> profile(String id) =>
        server('profiles', 'id', id);

    /// B's edit was held back and not sent again by itself.
    Future<void> expectHeld(_Device b, int idB, List<String> errors) async {
      expect(errors.join(), contains(syncConflictPrefix));
      expect(
        await b.read('users', idB, 'sync_error'),
        startsWith(syncConflictPrefix),
      );
      expect(await b.run(), isEmpty);
    }

    test('an outdated role does not replace a newer one', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      await b.edit('users', idB, {'role': 'sekretaris'});
      await a.edit('users', idA, {'role': 'bendahara'});
      await a.clean();
      final errors = await b.run();

      expect((await profile(userId))['role'], 'bendahara');
      await expectHeld(b, idB, errors);

      await b.sync.resolveConflict('users', idB, keepMine: false);
      await b.clean();
      expect(await b.read('users', idB, 'role'), 'bendahara');
      expect(await b.read('users', idB, 'sync_error'), isNull);
      expect(
        await b.read('users', idB, 'sync_status'),
        domain.SyncStatus.synced.index,
      );
    }, skip: skip);

    test('an outdated name does not replace a newer one', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      await b.edit('users', idB, {'full_name': 'Nama B'});
      await a.edit('users', idA, {'full_name': 'Nama A'});
      await a.clean();
      final errors = await b.run();

      expect((await profile(userId))['full_name'], 'Nama A');
      await expectHeld(b, idB, errors);

      await b.sync.resolveConflict('users', idB, keepMine: true);
      await b.clean();
      await a.clean();
      expect((await profile(userId))['full_name'], 'Nama B');
      expect(await a.read('users', idA, 'full_name'), 'Nama B');
    }, skip: skip);

    test('renaming on an outdated copy does not undo a role change', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      await b.edit('users', idB, {'full_name': 'Nama B'});
      await a.edit('users', idA, {'role': 'ketua'});
      await a.clean();
      final errors = await b.run();

      expect((await profile(userId))['role'], 'ketua');
      await expectHeld(b, idB, errors);
    }, skip: skip);

    test('my version never overwrites a change not yet shown', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      await b.edit('users', idB, {'role': 'sekretaris'});
      await a.edit('users', idA, {'role': 'bendahara'});
      await a.clean();
      await expectHeld(b, idB, await b.run());
      await a.edit('users', idA, {'role': 'ketua'});
      await a.clean();

      await expectLater(
        b.sync.resolveConflict('users', idB, keepMine: true),
        throwsA(isA<SyncRejectedException>()),
      );
      expect((await profile(userId))['role'], 'ketua');
      expect(await b.read('users', idB, 'sync_error'), contains('ketua'));
    }, skip: skip);

    test('a user deleted elsewhere is not brought back', () async {
      final (_, b, _, idB, userId) = await sharedUser();
      await b.edit('users', idB, {'full_name': 'Nama B'});
      expect(
        (await AdminUserService(supabase).deleteUser(userId)).message,
        null,
      );
      await b.run();

      expect(
        await supabase.from('profiles').select().eq('id', userId),
        isEmpty,
      );
    }, skip: skip);

    test('edits one after another are not conflicts', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      for (final role in ['bendahara', 'sekretaris', 'ketua']) {
        await a.edit('users', idA, {'role': role});
        await a.clean();
      }
      await b.clean();
      await b.edit('users', idB, {'full_name': 'Nama B'});
      await b.clean();

      final row = await profile(userId);
      expect((row['role'], row['full_name']), ('ketua', 'Nama B'));
    }, skip: skip);

    test('an e-mail change is sent, and only over the latest copy', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      final changed = '${marker}_baru@example.test'.toLowerCase();
      await b.edit('users', idB, {'email': 'lama-$changed'});
      await a.edit('users', idA, {'email': changed});
      await a.clean();
      final errors = await b.run();

      expect((await profile(userId))['email'], changed);
      await expectHeld(b, idB, errors);
    }, skip: skip);

    test('a new password does not bring back an outdated name', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      final seen = await b.read('users', idB, 'server_version') as String;
      await a.edit('users', idA, {'full_name': 'Nama A'});
      await a.clean();

      final changed = await b.sync.setUserLogin(
        userId,
        password: 'rahasia-baru-1',
        base: seen,
      );

      expect(changed.result.message, isNull);
      expect((await profile(userId))['full_name'], 'Nama A');
      // Still the old copy, so an edit made from it is held back.
      expect(changed.base, seen);
    }, skip: skip);

    test('a new e-mail does not bring back an outdated name', () async {
      final (a, b, idA, idB, userId) = await sharedUser();
      final seen = await b.read('users', idB, 'server_version') as String;
      await a.edit('users', idA, {'full_name': 'Nama A'});
      await a.clean();
      final changed = '${marker}_ganti@example.test'.toLowerCase();

      final result = await b.sync.setUserLogin(
        userId,
        email: changed,
        base: seen,
      );

      expect(result.result.message, isNull);
      final row = await profile(userId);
      expect((row['email'], row['full_name']), (changed, 'Nama A'));
    }, skip: skip);

    test('my own password change is not a conflict afterwards', () async {
      final (a, _, idA, _, userId) = await sharedUser();
      final changed = await a.sync.setUserLogin(
        userId,
        password: 'rahasia-baru-2',
        base: await a.read('users', idA, 'server_version') as String,
      );
      expect(changed.result.message, isNull);

      await a.edit('users', idA, {'role': 'bendahara'});
      await a.clean();
      expect((await profile(userId))['role'], 'bendahara');
    }, skip: skip);

    test('a ketua edits others, but not an admin', () async {
      // No other device may be alive: each would sync again at this sign-in.
      final ketuaId = await newUser();
      final otherId = await newUser();
      final ketua = await profile(ketuaId);
      await supabase
          .from('profiles')
          .update({'role': 'ketua'})
          .eq('id', ketuaId);
      final admin = supabase.auth.currentUser!.id;
      final adminName = (await profile(admin))['full_name'];
      await supabase.auth.signOut();
      addTearDown(
        () =>
            supabase.auth.signInWithPassword(email: email, password: password),
      );
      await supabase.auth.signInWithPassword(
        email: ketua['email'] as String,
        password: 'rahasia-${ketua['username']}',
      );

      final d = await device();
      final other = await d.id('users', 'remote_id', otherId);
      await d.edit('users', other, {'role': 'sekretaris'});
      await d.clean();
      expect((await profile(otherId))['role'], 'sekretaris');

      final boss = await d.id('users', 'remote_id', admin);
      await d.edit('users', boss, {'full_name': 'Diubah ketua'});
      expect((await d.run()).join(), contains('ditolak server'));
      expect(await d.run(), isEmpty);
      expect((await profile(admin))['full_name'], adminName);
    }, skip: skip);

    /// The edit-profile page on a phone whose form was filled before [then].
    Future<(AuthState, Map<String, dynamic>)> editOwnProfile({
      required Future<void> Function(String me) then,
      String? newName,
      String? newUsername,
    }) async {
      FlutterSecureStorage.setMockInitialValues({});
      final me = supabase.auth.currentUser!.id;
      final before = await profile(me);
      addTearDown(
        () => supabase
            .from('profiles')
            .update({
              'full_name': before['full_name'],
              'username': before['username'],
            })
            .eq('id', me),
      );
      final d = await device();
      final local = AuthLocalDatasource();
      final bloc = AuthBloc(
        local,
        d.db,
        UserRepositoryImpl(d.db, AuditLogRepositoryImpl(d.db, local)),
      );
      addTearDown(bloc.close);
      // ignore: invalid_use_of_visible_for_testing_member
      bloc.emit(
        Authenticated(supabase.auth.currentUser!, role: UserRole.admin),
      );
      await then(me);

      final shownName = before['full_name'] as String;
      final shownUsername = before['username'] as String;
      final done = bloc.stream.firstWhere(
        (s) => s is AuthSuccess || s is AuthError,
      );
      bloc.add(
        UpdateProfileRequested(
          fullName: newName ?? shownName,
          username: newUsername ?? shownUsername,
          email: supabase.auth.currentUser!.email,
          previousFullName: shownName,
          previousUsername: shownUsername,
        ),
      );
      return (await done, await profile(me));
    }

    Future<void> renamedElsewhere(String me) => supabase
        .from('profiles')
        .update({'full_name': 'Nama dari HP lain'})
        .eq('id', me);

    test('my profile page does not replace a newer name', () async {
      final (state, row) = await editOwnProfile(
        then: renamedElsewhere,
        newName: 'Nama dari form lama',
      );
      expect(state, isA<AuthProfileConflict>());
      expect(row['full_name'], 'Nama dari HP lain');
    }, skip: skip);

    test('my profile page only sends the fields I changed', () async {
      final username = '${marker}_saya'.toLowerCase();
      final (state, row) = await editOwnProfile(
        then: renamedElsewhere,
        newUsername: username,
      );
      expect(state, isA<AuthSuccess>());
      expect(row['username'], username);
      expect(row['full_name'], 'Nama dari HP lain');
    }, skip: skip);

    test('my profile page changes the sign-in e-mail at once', () async {
      final me = supabase.auth.currentUser!.id;
      final before = supabase.auth.currentUser!.email!;
      final next = '$marker.saya@contoh.id'.toLowerCase();
      final d = await device();
      await d.clean();
      final local = AuthLocalDatasource();
      GetIt.I.registerSingleton<SyncService>(d.sync);
      addTearDown(GetIt.I.reset);
      addTearDown(() => d.sync.setUserLogin(me, email: before, base: null));
      final bloc = AuthBloc(
        local,
        d.db,
        UserRepositoryImpl(d.db, AuditLogRepositoryImpl(d.db, local)),
      );
      addTearDown(bloc.close);
      // ignore: invalid_use_of_visible_for_testing_member
      bloc.emit(
        Authenticated(supabase.auth.currentUser!, role: UserRole.admin),
      );

      final done = bloc.stream.firstWhere(
        (s) => s is AuthSuccess || s is AuthError,
      );
      bloc.add(UpdateProfileRequested(email: next));
      final state = await done;

      expect(state, isA<AuthSuccess>(), reason: '$state ${state.props}');
      expect(supabase.auth.currentUser!.email, next);
      expect((await profile(me))['email'], next);
      final again = await supabase.auth.signInWithPassword(
        email: next,
        password: password,
      );
      expect(again.user?.id, me);
      // Signing in starts a sync; it must be clean, and over before teardown.
      await d.clean();
    }, skip: skip);

    test('an outdated edit of my own name is held back too', () async {
      final me = supabase.auth.currentUser!.id;
      final before = await profile(me);
      addTearDown(
        () => supabase
            .from('profiles')
            .update({'full_name': before['full_name']})
            .eq('id', me),
      );
      final a = await device();
      final b = await device();
      final idA = await a.id('users', 'remote_id', me);
      final idB = await b.id('users', 'remote_id', me);
      await b.edit('users', idB, {'full_name': 'Saya di B'});
      await a.edit('users', idA, {'full_name': 'Saya di A'});
      await a.clean();
      final errors = await b.run();

      expect((await profile(me))['full_name'], 'Saya di A');
      await expectHeld(b, idB, errors);
    }, skip: skip);
  });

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

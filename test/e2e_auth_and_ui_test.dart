// End-to-end: AuthBloc and the transaction form against the real repositories,
// local database and (fake) Supabase.
import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/data/repositories/audit_log_repository_impl.dart';
import 'package:masjid_app/data/repositories/transaction_repository_impl.dart';
import 'package:masjid_app/data/repositories/user_repository_impl.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain;
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';
import 'package:masjid_app/presentation/pages/transaction_form_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

import 'helpers/fake_supabase.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  final server = FakeSupabase();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('id_ID');
    await Supabase.initialize(
      url: 'http://localhost:54321',
      anonKey: 'test-anon-key',
      httpClient: server.httpClient,
      authOptions: const FlutterAuthClientOptions(
        authFlowType: AuthFlowType.implicit,
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      debug: false,
    );
    server.addAccount('user-9', 'bendahara@masjid.test', role: 'bendahara');
  });

  group('login', () {
    late AppDatabase db;
    late AuthLocalDatasource local;
    late UserRepositoryImpl users;
    late AuthBloc bloc;

    setUp(() {
      mockSecureStorage();
      db = AppDatabase(NativeDatabase.memory());
      local = AuthLocalDatasource();
      users = UserRepositoryImpl(db, AuditLogRepositoryImpl(db, local));
      bloc = AuthBloc(local, db, users);
    });

    tearDown(() async {
      await bloc.close();
      await Supabase.instance.client.auth.signOut();
      await db.close();
    });

    Future<AuthState> send(AuthEvent event) async {
      final next = bloc.stream.firstWhere((s) => s is! AuthLoading);
      bloc.add(event);
      return next;
    }

    test('first online login leaves nothing broken to sync', () async {
      final state = await send(
        const LoginRequested('bendahara@masjid.test', 'secret123'),
      );

      expect(state, isA<Authenticated>());
      expect((state as Authenticated).role, UserRole.bendahara);
      final rows = await users.getUsers();
      expect(rows.single.syncStatus, domain.SyncStatus.synced.index);

      final sync = SyncService.withClient(
        db,
        Supabase.instance.client,
        authLocalDatasource: local,
      );
      expect((await sync.syncData()).errors, isEmpty);
    });

    test('a password the server rejects does not work from cache', () async {
      await send(const LoginRequested('bendahara@masjid.test', 'secret123'));
      await send(LogoutRequested());
      server.passwords['bendahara@masjid.test'] = 'changed-elsewhere';
      addTearDown(
        () => server.passwords['bendahara@masjid.test'] = 'secret123',
      );

      final state = await send(
        const LoginRequested('bendahara@masjid.test', 'secret123'),
      );

      expect(state, isA<AuthError>());
    });

    test('an account created offline can still sign in locally', () async {
      await local.saveCredentials(
        email: 'baru@masjid.test',
        password: 'rahasia1',
        role: 'sekretaris',
        userId: 'temp-7',
        metadata: {},
        markAsLastLoggedIn: false,
      );
      await db
          .into(db.users)
          .insert(
            UsersCompanion.insert(
              remoteId: const Value('temp-7'),
              email: 'baru@masjid.test',
              syncStatus: const Value(domain.SyncStatus.pendingCreate),
            ),
          );

      final state = await send(
        const LoginRequested('baru@masjid.test', 'rahasia1'),
      );

      expect(state, isA<AuthOffline>());
    });

    test('logout forgets the signed-in user', () async {
      await send(const LoginRequested('bendahara@masjid.test', 'secret123'));
      expect(await send(LogoutRequested()), isA<Unauthenticated>());
      expect(await local.getLastLoggedInUser(), isNull);
    });
  });

  testWidgets('the transaction form saves to the database and closes', (
    tester,
  ) async {
    mockSecureStorage();
    final db = AppDatabase(NativeDatabase.memory());
    final local = AuthLocalDatasource();
    final repository = TransactionRepositoryImpl(
      db,
      AuditLogRepositoryImpl(db, local),
    );
    final bloc = TransactionBloc(repository)..add(LoadTransactions());
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('daftar')),
          routes: [
            GoRoute(
              path: 'add',
              builder: (_, _) => const TransactionFormPage(),
            ),
          ],
        ),
      ],
    );

    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.pumpWidget(
      BlocProvider.value(
        value: bloc,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await settle();

    // Twice in a row: an identical second success must close the form too.
    for (var round = 1; round <= 2; round++) {
      router.push('/add');
      await settle();

      await tester.enterText(find.byType(TextFormField).first, '150000');
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await settle();
      await tester.tap(find.text('Infaq').last);
      await settle();
      await tester.ensureVisible(find.text('Simpan Transaksi'));
      await settle();
      await tester.tap(find.text('Simpan Transaksi'));
      await settle();

      expect(find.byType(TransactionFormPage), findsNothing);
      // The bloc state is fed by the database stream, so this also proves the
      // row was persisted and read back.
      final rows = (bloc.state as TransactionLoaded).transactions;
      expect(rows, hasLength(round));
      expect(rows.first.amount, 150000);
    }

    expect((bloc.state as TransactionLoaded).totalBalance, 300000);

    // Not awaited: these futures only complete while the fake clock is pumped.
    await tester.pumpWidget(const SizedBox());
    unawaited(bloc.close());
    await settle();
    unawaited(db.close());
    await settle();
    await tester.pump(const Duration(seconds: 5));
  }, timeout: const Timeout(Duration(seconds: 60)));
}

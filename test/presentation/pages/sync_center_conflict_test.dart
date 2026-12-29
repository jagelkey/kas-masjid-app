import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/remote/row_version.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/presentation/pages/sync_center_page.dart';

class _Sync extends SyncService {
  _Sync(super.db);

  final resolved = <(String, int, bool)>[];

  @override
  Future<void> resolveConflict(
    String table,
    int localId, {
    required bool keepMine,
  }) async => resolved.add((table, localId, keepMine));

  @override
  Future<SyncResult> syncData() async => SyncResult.success();
}

/// A row changed on two devices must offer a choice of version, not a plain
/// retry, and both buttons must fit a small phone.
void main() {
  late AppDatabase db;
  late _Sync sync;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    sync = _Sync(db);
    await GetIt.I.reset();
    GetIt.I
      ..registerSingleton<AppDatabase>(db)
      ..registerSingleton<SyncService>(sync);
    await db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            type: TransactionType.income,
            amount: 2000,
            category: 'Infaq',
            date: DateTime(2026, 12, 29),
            syncStatus: const Value(SyncStatus.pendingUpdate),
            syncError: Value(
              '${SyncConflictException({'category': 'Infaq', 'amount': 2000}, {'category': 'Infaq', 'amount': 3000})}',
            ),
          ),
        );
  });

  tearDown(() async {
    await GetIt.I.reset();
    await db.close();
  });

  testWidgets('a user conflict is listed with the same choice', (tester) async {
    tester.view.physicalSize = const Size(360, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await db.delete(db.transactions).go();
    await db
        .into(db.users)
        .insert(
          UsersCompanion.insert(
            email: 'budi@x.test',
            fullName: const Value('Budi'),
            syncStatus: const Value(SyncStatus.pendingUpdate),
            syncError: Value(
              '${SyncConflictException({'full_name': 'Budi', 'role': 'viewer'}, {'full_name': 'Budi', 'role': 'bendahara'})}',
            ),
          ),
        );

    await tester.pumpWidget(
      BlocProvider<SyncCubit>(
        create: (_) => SyncCubit(sync),
        child: const MaterialApp(home: SyncCenterPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Pengguna: Budi'), findsOneWidget);
    expect(
      find.textContaining('Di server: Budi · peran bendahara'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Pakai versi server'));
    await tester.tap(find.text('Pakai versi server'));
    await tester.pumpAndSettle();

    expect(sync.resolved, [('users', 1, false)]);
  });

  for (final (label, keepMine) in [
    ('Pakai versi server', false),
    ('Kirim versi saya', true),
  ]) {
    testWidgets('a conflict offers "$label"', (tester) async {
      tester.view.physicalSize = const Size(360, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        BlocProvider<SyncCubit>(
          create: (_) => SyncCubit(sync),
          child: const MaterialApp(home: SyncCenterPage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Di server: Infaq'), findsOneWidget);
      expect(find.text('Kirim lagi'), findsNothing);
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();

      expect(sync.resolved, [('transactions', 1, keepMine)]);
    });
  }
}

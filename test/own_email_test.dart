// An admin changing their own email in the user list: the sign-in email lives
// in Supabase Auth, which the admin-users function changes, not the sync.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/services/admin_user_service.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';

import 'support/app_harness.dart';

class _Sync extends Fake implements SyncService {
  AdminUserResult answer = AdminUserResult.success(userId: 'u1');
  final calls = <({String userId, String? email, String? password})>[];

  @override
  Future<({AdminUserResult result, String? base})> setUserLogin(
    String remoteId, {
    String? email,
    String? password,
    required String? base,
  }) async {
    calls.add((userId: remoteId, email: email, password: password));
    return (result: answer, base: base);
  }
}

class _Credentials extends Fake implements AuthLocalDatasource {
  final moved = <(String, String?)>[];

  @override
  Future<void> updateProfile({
    required String currentEmail,
    String? newEmail,
    String? newUsername,
    String? newFullName,
    String? newPassword,
    required String role,
    required String userId,
  }) async => moved.add((currentEmail, newEmail));
}

void main() {
  const newEmail = 'fajar.baru@contoh.id';
  late AppHarness harness;
  late _Sync server;
  late _Credentials credentials;

  Future<void> save(WidgetTester tester, {String? email, String? name}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => ['wifi'],
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.reset);
    harness = AppHarness();
    await harness.start();
    credentials = _Credentials();
    await GetIt.I.unregister<AuthLocalDatasource>();
    GetIt.I
      ..registerSingleton<SyncService>(server)
      ..registerSingleton<AuthLocalDatasource>(credentials);
    await tester.pumpWidget(harness.app);
    await harness.settle(tester);
    await harness.open(tester, '/settings/users');

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await harness.settle(tester);
    }

    await tap(find.byTooltip('Ubah Fajar Nugraha'));
    Future<void> type(String label, String value) => tester.enterText(
      find.descendant(
        of: find.widgetWithText(AppTextField, label),
        matching: find.byType(TextFormField),
      ),
      value,
    );
    if (email != null) await type('Email', email);
    if (name != null) await type('Nama lengkap', name);
    await tap(find.text('Simpan perubahan'));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    harness.stop();
    await tester.pump(const Duration(seconds: 6));
  }

  setUp(() => server = _Sync());

  testWidgets('a new own email is changed where the sign-in is', (
    tester,
  ) async {
    await save(tester, email: newEmail);

    expect(server.calls, [(userId: 'u1', email: newEmail, password: null)]);
    expect(harness.users.updated.map((u) => u.email), [newEmail]);
    // Offline login moves with it.
    expect(credentials.moved, [('fajar@contoh.id', newEmail)]);
    await close(tester);
  });

  testWidgets('nothing is saved when the server does not take it', (
    tester,
  ) async {
    server.answer = AdminUserResult.failure('ditolak');
    await save(tester, email: newEmail);

    expect(harness.users.updated, isEmpty);
    expect(credentials.moved, isEmpty);
    expect(find.textContaining('Email belum diganti'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a new name alone goes through the sync', (tester) async {
    await save(tester, name: 'Fajar N.');

    expect(server.calls, isEmpty);
    expect(harness.users.updated.map((u) => u.fullName), ['Fajar N.']);
    await close(tester);
  });
}

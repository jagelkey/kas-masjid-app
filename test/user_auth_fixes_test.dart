import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/repositories/user_repository_impl.dart';
import 'package:masjid_app/domain/entities/audit_log.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain_status;
import 'package:masjid_app/domain/entities/user.dart' as domain;
import 'package:masjid_app/domain/repositories/audit_log_repository.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:mockito/mockito.dart';

import 'presentation/blocs/auth/auth_bloc_update_profile_test.mocks.dart';

class _NoopAuditLogRepository implements AuditLogRepository {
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

void main() {
  group('UserRepositoryImpl sync status / remoteId', () {
    late AppDatabase db;
    late UserRepositoryImpl repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = UserRepositoryImpl(db, _NoopAuditLogRepository());
    });

    tearDown(() async {
      await db.close();
    });

    test('addUser respects a synced status from the caller', () async {
      await repo.addUser(
        const domain.UserEntity(
          remoteId: 'server-id',
          email: 'a@example.com',
          username: 'aa',
          role: 'viewer',
          syncStatus: 0,
        ),
      );
      final row = await repo.getUserByRemoteId('server-id');
      expect(row!.syncStatus, domain_status.SyncStatus.synced.index);
    });

    test('addUser keeps pendingCreate for offline-created users', () async {
      await repo.addUser(
        const domain.UserEntity(
          remoteId: 'local-uuid',
          email: 'b@example.com',
          username: 'bb',
          role: 'viewer',
          syncStatus: 1,
        ),
      );
      final row = await repo.getUserByRemoteId('local-uuid');
      expect(row!.syncStatus, domain_status.SyncStatus.pendingCreate.index);
    });

    test(
      'updateUser writes remoteId and synced when a pending user is promoted',
      () async {
        await repo.addUser(
          const domain.UserEntity(
            remoteId: 'local-uuid',
            email: 'c@example.com',
            username: 'cc',
            role: 'viewer',
            syncStatus: 1,
          ),
        );
        final pending = await repo.getUserByRemoteId('local-uuid');

        await repo.updateUser(
          pending!.copyWith(remoteId: 'server-uuid', syncStatus: 0),
        );

        expect(await repo.getUserByRemoteId('local-uuid'), isNull);
        final promoted = await repo.getUserByRemoteId('server-uuid');
        expect(promoted, isNotNull);
        expect(promoted!.id, pending.id);
        expect(promoted.syncStatus, domain_status.SyncStatus.synced.index);
      },
    );

    test('updateUser keeps pendingCreate for a non-synced edit', () async {
      await repo.addUser(
        const domain.UserEntity(
          remoteId: 'local-uuid',
          email: 'd@example.com',
          username: 'dd',
          role: 'viewer',
          syncStatus: 1,
        ),
      );
      final pending = await repo.getUserByRemoteId('local-uuid');
      await repo.updateUser(pending!.copyWith(fullName: 'X', syncStatus: 2));
      final row = await repo.getUserById(pending.id!);
      expect(row!.syncStatus, domain_status.SyncStatus.pendingCreate.index);
      expect(row.fullName, 'X');
    });

    test(
      'updateUser marks a synced row pendingUpdate on a local edit',
      () async {
        await repo.addUser(
          const domain.UserEntity(
            remoteId: 'server-id',
            email: 'e@example.com',
            username: 'ee',
            role: 'viewer',
            syncStatus: 0,
          ),
        );
        final row = await repo.getUserByRemoteId('server-id');
        await repo.updateUser(row!.copyWith(fullName: 'Y', syncStatus: 2));
        final updated = await repo.getUserById(row.id!);
        expect(
          updated!.syncStatus,
          domain_status.SyncStatus.pendingUpdate.index,
        );
        expect(updated.remoteId, 'server-id');
      },
    );
  });

  group('AuthBloc offline restrictions and logout', () {
    late MockAuthLocalDatasource local;
    late MockUserRepository users;
    late AuthBloc bloc;

    final offlineUser = LocalUser(
      id: 'uid',
      email: 'me@example.com',
      role: UserRole.admin,
      metadata: {'full_name': 'Me', 'username': 'me'},
    );

    setUp(() {
      local = MockAuthLocalDatasource();
      users = MockUserRepository();
      when(local.getLastLoggedInUser()).thenAnswer((_) async => null);
      when(users.getUserByRemoteId(any)).thenAnswer((_) async => null);
      when(users.getUserByUsername(any)).thenAnswer((_) async => null);
      when(users.getUserByEmail(any)).thenAnswer((_) async => null);
      bloc = AuthBloc(local, MockAppDatabase(), users);
    });

    tearDown(() => bloc.close());

    const offlineError = AuthError(
      'Ganti password atau email perlu koneksi internet. Saat offline '
      'hanya nama dan username yang dapat diubah.',
    );

    test('rejects password change while offline', () async {
      bloc.emit(AuthOffline(offlineUser));
      final expectation = expectLater(
        bloc.stream,
        emitsInOrder([isA<AuthLoading>(), offlineError]),
      );
      bloc.add(const UpdateProfileRequested(password: 'newpass123'));
      await expectation;
      verifyNever(
        local.updateProfile(
          currentEmail: anyNamed('currentEmail'),
          newEmail: anyNamed('newEmail'),
          newUsername: anyNamed('newUsername'),
          newFullName: anyNamed('newFullName'),
          newPassword: anyNamed('newPassword'),
          role: anyNamed('role'),
          userId: anyNamed('userId'),
        ),
      );
    });

    test('rejects email change while offline', () async {
      bloc.emit(AuthOffline(offlineUser));
      final expectation = expectLater(
        bloc.stream,
        emitsInOrder([isA<AuthLoading>(), offlineError]),
      );
      bloc.add(const UpdateProfileRequested(email: 'other@example.com'));
      await expectation;
    });

    test('allows unchanged email with a name change while offline', () async {
      when(
        local.updateProfile(
          currentEmail: anyNamed('currentEmail'),
          newEmail: anyNamed('newEmail'),
          newUsername: anyNamed('newUsername'),
          newFullName: anyNamed('newFullName'),
          newPassword: anyNamed('newPassword'),
          role: anyNamed('role'),
          userId: anyNamed('userId'),
        ),
      ).thenAnswer((_) async {});
      bloc.emit(AuthOffline(offlineUser));
      final expectation = expectLater(
        bloc.stream,
        emitsInOrder([
          isA<AuthLoading>(),
          const AuthSuccess('Profil berhasil diperbarui'),
        ]),
      );
      bloc.add(
        const UpdateProfileRequested(
          fullName: 'Me Renamed',
          email: 'me@example.com',
        ),
      );
      await expectation;
    });

    test('logout clears local credentials and emits Unauthenticated', () async {
      when(local.clearCredentials()).thenAnswer((_) async {});
      final expectation = expectLater(
        bloc.stream,
        emits(isA<Unauthenticated>()),
      );
      bloc.add(LogoutRequested());
      await expectation;
      verify(local.clearCredentials()).called(1);
    });

    test('logout still emits Unauthenticated if clearing fails', () async {
      when(local.clearCredentials()).thenThrow(Exception('storage'));
      final expectation = expectLater(
        bloc.stream,
        emits(isA<Unauthenticated>()),
      );
      bloc.add(LogoutRequested());
      await expectation;
    });
  });
}

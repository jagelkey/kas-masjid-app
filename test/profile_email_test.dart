// Changing the sign-in e-mail on "Profil saya". auth.updateUser() only asks
// for a link sent by e-mail, which these projects cannot send, so it goes
// through admin-users: at once, for the roles that function serves.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:masjid_app/core/services/admin_user_service.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/domain/entities/user.dart' as domain;
import 'package:masjid_app/domain/repositories/user_repository.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

import 'presentation/blocs/auth/auth_bloc_update_profile_test.mocks.dart';

const _oldEmail = 'lama@contoh.id';
const _newEmail = 'baru@contoh.id';

class _Sync extends Fake implements SyncService {
  AdminUserResult answer = AdminUserResult.success(userId: 'u1');
  final emails = <String?>[];

  @override
  Stream<String> get selfRoleUpdates => const Stream.empty();

  @override
  Future<({AdminUserResult result, String? base})> setUserLogin(
    String remoteId, {
    String? email,
    String? password,
    required String? base,
  }) async {
    emails.add(email);
    return (result: answer, base: base);
  }
}

class _Users extends Fake implements UserRepository {
  domain.UserEntity me = const domain.UserEntity(
    id: 1,
    remoteId: 'u1',
    email: _oldEmail,
    username: 'saya',
    fullName: 'Saya',
    role: 'admin',
    syncStatus: 0,
  );

  @override
  Future<domain.UserEntity?> getUserByRemoteId(String remoteId) async => me;

  @override
  Future<domain.UserEntity?> getUserByEmail(String email) async => null;

  @override
  Future<void> updateUser(domain.UserEntity user) async => me = user;
}

class _Credentials extends Fake implements AuthLocalDatasource {
  final moved = <String?>[];

  @override
  Future<void> updateProfile({
    required String currentEmail,
    String? newEmail,
    String? newUsername,
    String? newFullName,
    String? newPassword,
    required String role,
    required String userId,
  }) async => moved.add(newEmail);
}

/// A session the client accepts: it only reads the expiry from the token.
Map<String, Object> _session() {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final expires = DateTime.now().add(const Duration(hours: 1));
  return {
    'access_token': [
      part({'alg': 'HS256', 'typ': 'JWT'}),
      part({'sub': 'u1', 'exp': expires.millisecondsSinceEpoch ~/ 1000}),
      'tanda',
    ].join('.'),
    'token_type': 'bearer',
    'expires_in': 3600,
    'refresh_token': 'segar',
    'user': {
      'id': 'u1',
      'aud': 'authenticated',
      'email': _oldEmail,
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, Object>{},
      'user_metadata': {'username': 'saya', 'full_name': 'Saya'},
    },
  };
}

void main() {
  final requests = <http.Request>[];
  late _Sync server;
  late _Users users;
  late _Credentials credentials;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://contoh.supabase.co',
      anonKey: 'kunci-uji',
      httpClient: MockClient((request) async {
        requests.add(request);
        final body = request.url.path.startsWith('/auth/')
            ? _session()
            : <Object>[];
        return http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
  });

  setUp(() async {
    server = _Sync();
    users = _Users();
    credentials = _Credentials();
    GetIt.I.registerSingleton<SyncService>(server);
    await Supabase.instance.client.auth.signInWithPassword(
      email: _oldEmail,
      password: 'rahasia-uji',
    );
    requests.clear();
  });

  tearDown(() => GetIt.I.reset());

  Future<AuthState> changeEmail(UserRole role) async {
    final bloc = AuthBloc(credentials, MockAppDatabase(), users);
    addTearDown(bloc.close);
    // ignore: invalid_use_of_visible_for_testing_member
    bloc.emit(
      Authenticated(Supabase.instance.client.auth.currentUser!, role: role),
    );
    final done = bloc.stream.firstWhere(
      (s) => s is AuthSuccess || s is AuthError,
    );
    bloc.add(const UpdateProfileRequested(email: _newEmail));
    return done;
  }

  /// Requests that would ask Supabase Auth for a confirmation link.
  Iterable<http.Request> linkRequests() =>
      requests.where((r) => r.method == 'PUT' && r.url.path == '/auth/v1/user');

  for (final role in [UserRole.admin, UserRole.ketua]) {
    test('${role.name}: the sign-in e-mail changes at once', () async {
      final state = await changeEmail(role);

      expect((state as AuthSuccess).message, contains(_newEmail));
      expect(server.emails, [_newEmail]);
      expect(linkRequests(), isEmpty);
      expect(users.me.email, _newEmail);
      expect(credentials.moved, [_newEmail]);
    });
  }

  for (final role in [
    UserRole.bendahara,
    UserRole.sekretaris,
    UserRole.viewer,
  ]) {
    test('${role.name}: is told to ask the admin, nothing changes', () async {
      final state = await changeEmail(role);

      expect((state as AuthError).message, contains('Minta admin'));
      expect(server.emails, isEmpty);
      expect(linkRequests(), isEmpty);
      expect(users.me.email, _oldEmail);
      expect(credentials.moved, isEmpty);
    });
  }

  test('a refused change keeps the old address everywhere', () async {
    server.answer = AdminUserResult.failure('A user already has this address');

    final state = await changeEmail(UserRole.admin);

    expect((state as AuthError).message, startsWith('Email belum diganti'));
    expect(users.me.email, _oldEmail);
    expect(credentials.moved, [null]);
  });
}

import 'dart:async';
import 'dart:io' show SocketException;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/core/router/app_router.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/row_version.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain_status;
import 'package:masjid_app/domain/entities/user.dart' as domain;
import 'package:masjid_app/domain/repositories/user_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

enum UserRole {
  admin,
  ketua,
  bendahara,
  sekretaris,
  viewer;

  bool get canManageTransactions => this == admin || this == bendahara;
  bool get canManageActivities => this == admin || this == sekretaris;
  bool get canManageSettings => this == admin || this == ketua;
  bool get canManageQurban =>
      this == admin || this == ketua || this == bendahara;

  /// The sign-in e-mail can only be changed at once through admin-users, which
  /// serves these two. The other way asks for a link sent by e-mail, and the
  /// mosque projects send none.
  bool get canChangeOwnEmail => this == admin || this == ketua;
}

// Events
abstract class AuthEvent extends Equatable {
  const AuthEvent();
  @override
  List<Object?> get props => [];
}

class LoginRequested extends AuthEvent {
  final String identifier;
  final String password;
  const LoginRequested(this.identifier, this.password);
  @override
  List<Object?> get props => [identifier, password];
}

class RegisterRequested extends AuthEvent {
  final String name;
  final String email;
  final String username;
  final String password;
  final UserRole role;

  const RegisterRequested({
    required this.name,
    required this.email,
    required this.username,
    required this.password,
    this.role = UserRole.viewer,
  });

  @override
  List<Object?> get props => [name, email, username, password, role];
}

class LogoutRequested extends AuthEvent {}

class OfflineLoginRequested extends AuthEvent {}

class CheckAuthStatus extends AuthEvent {}

class UpdateProfileRequested extends AuthEvent {
  final String? fullName;
  final String? username;
  final String? email;
  final String? password;

  /// What the form showed. A name left as it was is not sent, and one changed
  /// on an outdated copy does not replace a newer one.
  final String? previousFullName;
  final String? previousUsername;

  const UpdateProfileRequested({
    this.fullName,
    this.username,
    this.email,
    this.password,
    this.previousFullName,
    this.previousUsername,
  });

  @override
  List<Object?> get props => [
    fullName,
    username,
    email,
    password,
    previousFullName,
    previousUsername,
  ];
}

// States
abstract class AuthState extends Equatable {
  const AuthState();
  @override
  List<Object?> get props => [];
}

class AuthInitial extends AuthState {}

class AuthLoading extends AuthState {}

class _ServerRoleChanged extends AuthEvent {
  final String role;
  const _ServerRoleChanged(this.role);
  @override
  List<Object?> get props => [role];
}

class Authenticated extends AuthState {
  final User user;
  final UserRole role;
  const Authenticated(this.user, {this.role = UserRole.viewer});
  @override
  List<Object?> get props => [user, role];
}

class AuthOffline extends AuthState {
  final LocalUser user;

  UserRole get role => user.role;

  const AuthOffline(this.user);
  @override
  List<Object?> get props => [user];
}

class Unauthenticated extends AuthState {}

class AuthError extends AuthState {
  final String message;
  const AuthError(this.message);
  @override
  List<Object?> get props => [message];
}

/// The profile was changed on another device; nothing was saved.
class AuthProfileConflict extends AuthError {
  const AuthProfileConflict()
    : super(
        'Nama atau username sudah diubah di perangkat lain, jadi perubahan Anda '
        'belum disimpan. Periksa isinya, lalu simpan lagi bila masih perlu.',
      );
}

class AuthSuccess extends AuthState {
  final String message;
  const AuthSuccess(this.message);
  @override
  List<Object?> get props => [message];
}

// Bloc

@injectable
class AuthBloc extends Bloc<AuthEvent, AuthState> {
  SupabaseClient? _supabase;
  final AuthLocalDatasource _localDatasource;
  final UserRepository _userRepository;

  AuthBloc(this._localDatasource, AppDatabase _, this._userRepository)
    : super(AuthInitial()) {
    on<CheckAuthStatus>(_onCheckAuthStatus);
    on<LoginRequested>(_onLoginRequested);
    on<RegisterRequested>(_onRegisterRequested);
    on<UpdateProfileRequested>(_onUpdateProfileRequested);
    on<LogoutRequested>(_onLogoutRequested);
    on<OfflineLoginRequested>(_onOfflineLoginRequested);
    on<_ServerRoleChanged>(_onServerRoleChanged);

    try {
      _supabase = Supabase.instance.client;
    } catch (_) {
      _supabase = null;
    }
    if (GetIt.I.isRegistered<SyncService>()) {
      _roleSub = GetIt.I<SyncService>().selfRoleUpdates.listen(
        (role) => add(_ServerRoleChanged(role)),
      );
    }
  }

  StreamSubscription<String>? _roleSub;

  /// An admin changed this user's role elsewhere and sync just pulled it:
  /// switch the running session over, so its screens match what the server
  /// will now accept.
  void _onServerRoleChanged(_ServerRoleChanged event, Emitter<AuthState> emit) {
    final current = state;
    if (current is! Authenticated) return;
    final role = _roleFromName(event.role);
    if (role == current.role) return;
    globalAuthNotifier.setRole(role);
    emit(Authenticated(current.user, role: role));
  }

  @override
  Future<void> close() async {
    await _roleSub?.cancel();
    return super.close();
  }

  Future<void> _onUpdateProfileRequested(
    UpdateProfileRequested event,
    Emitter<AuthState> emit,
  ) async {
    final currentState = state;
    if (currentState is! Authenticated && currentState is! AuthOffline) {
      emit(const AuthError('User tidak terautentikasi'));
      return;
    }

    emit(AuthLoading());

    String? userId;
    String? currentEmail;
    String? currentUsername;
    UserRole? currentRole;

    if (currentState is Authenticated) {
      userId = currentState.user.id;
      currentEmail = currentState.user.email;
      currentRole = currentState.role;
      currentUsername = currentState.user.userMetadata?['username'];
    } else if (currentState is AuthOffline) {
      userId = currentState.user.id;
      currentEmail = currentState.user.email;
      currentRole = currentState.role;
      currentUsername = currentState.user.username;
    }

    if (userId == null || currentEmail == null) {
      emit(const AuthError('Data user tidak valid'));
      return;
    }

    // Validate password strength if provided
    if (event.password != null && event.password!.isNotEmpty) {
      if (event.password!.length < 6) {
        emit(const AuthError('Password minimal 6 karakter'));
        add(CheckAuthStatus());
        return;
      }
    }

    // Normalize inputs
    final newEmail = event.email?.trim().toLowerCase();
    final shownUsername = event.previousUsername?.trim().toLowerCase();
    final shownFullName = event.previousFullName?.trim();
    var newUsername = event.username?.trim().toLowerCase();
    var newFullName = event.fullName?.trim();
    if (newUsername == shownUsername) newUsername = null;
    if (newFullName == shownFullName) newFullName = null;

    // Validate inputs
    if (newEmail != null &&
        !RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$').hasMatch(newEmail)) {
      emit(const AuthError('Format email tidak valid'));
      add(CheckAuthStatus());
      return;
    }

    if (newUsername != null) {
      if (newUsername.length < 3) {
        emit(const AuthError('Username minimal 3 karakter'));
        add(CheckAuthStatus());
        return;
      }
      if (!RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(newUsername)) {
        emit(
          const AuthError('Username hanya boleh huruf, angka, dan underscore'),
        );
        add(CheckAuthStatus());
        return;
      }
    }

    if (newFullName != null && newFullName.isEmpty) {
      emit(const AuthError('Nama lengkap tidak boleh kosong'));
      add(CheckAuthStatus());
      return;
    }

    // Get current user entity from database
    domain.UserEntity? currentUserEntity;
    try {
      currentUserEntity = await _userRepository.getUserByRemoteId(userId);
      if (currentUserEntity == null && currentUsername != null) {
        currentUserEntity = await _userRepository.getUserByUsername(
          currentUsername,
        );
      }
    } catch (e) {
      debugPrint('Error getting current user entity: $e');
    }

    // Validate email uniqueness
    if (newEmail != null && newEmail != currentEmail.toLowerCase()) {
      final emailExists = await _userRepository.getUserByEmail(newEmail);
      if (emailExists != null && emailExists.id != currentUserEntity?.id) {
        emit(const AuthError('Email sudah digunakan user lain'));
        add(CheckAuthStatus());
        return;
      }
    }

    // Validate username uniqueness
    if (newUsername != null &&
        (currentUsername == null ||
            newUsername != currentUsername.toLowerCase())) {
      final usernameExists = await _userRepository.getUserByUsername(
        newUsername,
      );
      if (usernameExists != null &&
          usernameExists.id != currentUserEntity?.id) {
        emit(const AuthError('Username sudah digunakan user lain'));
        add(CheckAuthStatus());
        return;
      }
    }

    // Password and email live in Supabase Auth and can only be changed there.
    // Changing them offline used to rewrite only the local credential cache:
    // the offline password then diverged from the real one, and an "offline"
    // email change re-keyed the local credentials to an address the server
    // never heard of. Offline, only name/username (replayed by sync) may change.
    final canPushOnline = _supabase != null && currentState is Authenticated;
    final wantsPasswordChange =
        event.password != null && event.password!.isNotEmpty;
    final wantsEmailChange =
        newEmail != null && newEmail != currentEmail.toLowerCase();
    if (wantsEmailChange && currentRole?.canChangeOwnEmail != true) {
      emit(
        const AuthError(
          'Email hanya bisa diganti oleh admin. Minta admin masjid '
          'menggantinya di Pengaturan > Pengguna.',
        ),
      );
      add(CheckAuthStatus());
      return;
    }
    if (!canPushOnline && (wantsPasswordChange || wantsEmailChange)) {
      emit(
        const AuthError(
          'Ganti password atau email perlu koneksi internet. Saat offline '
          'hanya nama dan username yang dapat diubah.',
        ),
      );
      add(CheckAuthStatus());
      return;
    }

    // The profile version this edit produced, kept with the local copy.
    String? serverVersion;

    // 1. Supabase Update (if online and authenticated)
    if (canPushOnline) {
      try {
        Map<String, dynamic>? before;
        if (newFullName != null || newUsername != null) {
          before = await _supabase!
              .from('profiles')
              .select('full_name, username, updated_at')
              .eq('id', userId)
              .single();
          bool newer(String key, String? shown, String? mine) {
            final server = '${before![key] ?? ''}';
            final theirs = key == 'username' ? server.toLowerCase() : server;
            return shown != null &&
                mine != null &&
                theirs != shown &&
                theirs != mine;
          }

          // This device's own unsent edit also differs from the server.
          final ownPending =
              currentUserEntity?.syncStatus == 2 &&
              currentUserEntity?.serverVersion != null &&
              sameVersion(
                currentUserEntity!.serverVersion!,
                '${before['updated_at']}',
              );
          if (!ownPending &&
              (newer('full_name', shownFullName, newFullName) ||
                  newer('username', shownUsername, newUsername))) {
            // Refresh the local copy, so the form shows what is there now.
            if (currentUserEntity?.syncStatus == 0) {
              await _userRepository.updateUser(
                currentUserEntity!.copyWith(
                  fullName: before['full_name'] as String?,
                  username: before['username'] as String?,
                  serverVersion: before['updated_at'] as String?,
                ),
              );
            }
            emit(const AuthProfileConflict());
            add(CheckAuthStatus());
            return;
          }
        }

        if (wantsPasswordChange) {
          await _supabase!.auth.updateUser(
            UserAttributes(password: event.password),
          );
        }

        // Update user metadata
        final metadataUpdates = <String, dynamic>{};
        if (newFullName != null) {
          metadataUpdates['full_name'] = newFullName;
        }
        if (newUsername != null) {
          metadataUpdates['username'] = newUsername;
        }

        if (metadataUpdates.isNotEmpty) {
          await _supabase!.auth.updateUser(
            UserAttributes(data: metadataUpdates),
          );
        }

        // Update profiles table
        final profileUpdates = <String, dynamic>{};
        if (newFullName != null) {
          profileUpdates['full_name'] = newFullName;
        }
        if (newUsername != null) {
          profileUpdates['username'] = newUsername;
        }
        if (profileUpdates.isNotEmpty) {
          var write = _supabase!
              .from('profiles')
              .update(profileUpdates)
              .eq('id', userId);
          // Only over the profile just checked.
          final version = before?['updated_at'] as String?;
          if (version != null) {
            write = write.eq('updated_at', version.replaceFirst('+00:00', 'Z'));
          }
          final written = await write.select('updated_at');
          if (written.isEmpty && version != null) {
            emit(const AuthProfileConflict());
            add(CheckAuthStatus());
            return;
          }
          serverVersion = written.firstOrNull?['updated_at'] as String?;
        }
      } catch (e) {
        debugPrint('Supabase update failed: $e');

        // If online update fails, don't proceed with local update
        emit(AuthError('Gagal update profil online: ${e.toString()}'));
        add(CheckAuthStatus());
        return;
      }
    }

    // The sign-in e-mail last: admin-users saves the profile with what the
    // server holds by now, which includes the changes above.
    String? emailError;
    if (wantsEmailChange) {
      final changed = await GetIt.I<SyncService>().setUserLogin(
        userId,
        email: newEmail,
        base: serverVersion ?? currentUserEntity?.serverVersion,
      );
      if (changed.result.isSuccess) {
        serverVersion = changed.base;
        try {
          await _supabase!.auth.refreshSession();
        } catch (e) {
          // The next sign-in or token refresh brings the new address.
          debugPrint('Sesi belum diperbarui setelah ganti email: $e');
        }
      } else {
        emailError = changed.result.message ?? 'server menolak';
      }
    }
    final savedEmail = emailError == null ? newEmail : null;

    // 2. Local DB Update (only if Supabase succeeded or offline)
    if (currentUserEntity != null) {
      try {
        // If the online push above actually ran (authenticated + live client),
        // the row is genuinely synced. If it was skipped because we're offline,
        // mark it pendingUpdate so the edit is replayed on reconnect instead of
        // being falsely marked synced and then overwritten on the next login.
        // Only claim "synced" when the row had nothing else pending; an older
        // unsynced offline edit must still be replayed by the sync engine.
        final didOnlinePush = canPushOnline;
        final markSynced = didOnlinePush && currentUserEntity.syncStatus == 0;
        final updatedUser = currentUserEntity.copyWith(
          email: savedEmail ?? currentUserEntity.email,
          username: newUsername ?? currentUserEntity.username,
          fullName: newFullName ?? currentUserEntity.fullName,
          syncStatus: markSynced ? 0 : 2, // 0=synced, 2=pendingUpdate
          serverVersion: serverVersion,
        );
        await _userRepository.updateUser(updatedUser);
      } catch (e) {
        debugPrint('Error updating user in local DB: $e');
        emit(AuthError('Gagal update database lokal: ${e.toString()}'));
        add(CheckAuthStatus());
        return;
      }
    }

    // 3. Local Auth Datasource Update
    try {
      // Offline the password/email paths were rejected above, so they only
      // ever reach the local cache after the server accepted them. A refused
      // e-mail change must not re-key the local credentials.
      await _localDatasource.updateProfile(
        currentEmail: currentEmail,
        newEmail: savedEmail,
        newUsername: newUsername,
        newFullName: newFullName,
        newPassword: canPushOnline && wantsPasswordChange
            ? event.password
            : null,
        role: currentRole.toString().split('.').last,
        userId: userId,
      );
    } catch (e) {
      debugPrint('Error updating local auth datasource: $e');
      emit(AuthError('Gagal update kredensial lokal: ${e.toString()}'));
      add(CheckAuthStatus());
      return;
    }

    if (emailError != null) {
      final others =
          newFullName != null || newUsername != null || wantsPasswordChange;
      emit(
        AuthError(
          'Email belum diganti: $emailError'
          '${others ? '. Perubahan lain sudah disimpan.' : ''}',
        ),
      );
    } else if (wantsEmailChange) {
      emit(
        AuthSuccess(
          'Profil berhasil diperbarui. Mulai sekarang masuk dengan $newEmail',
        ),
      );
    } else {
      emit(const AuthSuccess('Profil berhasil diperbarui'));
    }
    add(CheckAuthStatus());
  }

  Future<void> _onRegisterRequested(
    RegisterRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());

    try {
      User? user;
      final normalizedEmail = event.email.trim().toLowerCase();
      final normalizedUsername = event.username.trim().toLowerCase();

      final existingUsers = await _userRepository.getUsers();
      final emailExists = existingUsers.any(
        (u) => u.email.toLowerCase() == normalizedEmail,
      );
      final usernameExists = existingUsers.any(
        (u) => (u.username ?? '').toLowerCase() == normalizedUsername,
      );
      if (emailExists || usernameExists) {
        emit(
          AuthError(
            emailExists ? 'Email sudah terdaftar' : 'Username sudah terdaftar',
          ),
        );
        return;
      }
      // 1. Try Supabase Registration (if online/configured)
      if (_supabase != null) {
        try {
          final response = await _supabase!.auth.signUp(
            email: normalizedEmail,
            password: event.password,
            data: {
              'full_name': event.name,
              'username': normalizedUsername,
              // NOTE: role is intentionally NOT sent here. The server-side
              // handle_new_user() trigger always assigns 'viewer' and
              // ignores any client-supplied role -- trusting it was a
              // privilege-escalation hole (anyone could sign up as admin).
            },
          );
          user = response.user;

          // With Supabase "Confirm email" enabled, signUp returns a user but no
          // session. Keying success off user != null then ran claim_first_admin
          // unauthenticated (misleading "admin already exists" error) and
          // emitted Authenticated with no session (the router bounces to /login
          // and every sync fails "Not authenticated"). Stop with a clear message.
          if (user != null && response.session == null) {
            emit(
              AuthError(
                event.role == UserRole.admin
                    ? 'Akun dibuat, tetapi email harus dikonfirmasi dulu. Cek '
                          'inbox lalu login. Jika status admin belum aktif '
                          'setelah login, nonaktifkan "Confirm email" di '
                          'pengaturan Auth Supabase lalu daftar ulang.'
                    : 'Registrasi berhasil. Konfirmasi email Anda (cek inbox), '
                          'lalu login.',
              ),
            );
            return;
          }

          if (user != null && event.role == UserRole.admin) {
            // First-admin bootstrap (mosque registration screen). This is
            // the ONLY path that can elevate a brand-new account above
            // 'viewer', and it succeeds exactly once per project -- see
            // claim_first_admin() in the database migrations.
            try {
              await _supabase!.rpc('claim_first_admin');
            } catch (e) {
              // signUp() already opened a session. Leaving it in place while
              // reporting an error produced a hidden logged-in viewer session
              // that the router treated as authenticated. Drop it first.
              try {
                await _supabase!.auth.signOut();
              } catch (signOutError) {
                debugPrint('signOut after failed claim: $signOutError');
              }
              emit(
                AuthError(
                  'Masjid ini sudah memiliki admin terdaftar. Akun Anda '
                  'tetap dibuat sebagai Viewer — silakan login, lalu minta '
                  'admin masjid untuk mengubah role Anda.',
                ),
              );
              return;
            }

            // Mirror the now server-confirmed role into user_metadata purely as
            // a display cache for other tooling. Nothing in this app reads it
            // for authorization any more: _resolveRole() goes to
            // public.profiles.role, because any user can rewrite their own
            // user_metadata via auth.updateUser(). Best-effort -- the claim
            // itself already succeeded above regardless of this.
            try {
              await _supabase!.auth.updateUser(
                UserAttributes(data: {'role': 'admin'}),
              );
            } catch (e) {
              // Non-fatal: the claim itself already succeeded, so let
              // registration continue normally below.
              debugPrint('Failed to sync admin role into user_metadata: $e');
            }
          }
        } catch (e) {
          debugPrint('Supabase registration failed: $e');
          emit(AuthError(_registrationErrorMessage(e)));
          return; // FIX: Do not silently fallback to offline registration on error
        }
      }

      // 2. Local Registration (Only if Supabase is null or successful)
      final userId = user?.id ?? const Uuid().v4();
      final role = event.role;

      await _localDatasource.saveCredentials(
        email: normalizedEmail,
        password: event.password,
        role: role.toString().split('.').last,
        userId: userId,
        metadata: {'full_name': event.name},
        username: normalizedUsername,
      );

      if (user == null) {
        await _localDatasource.savePendingUserPassword(userId, event.password);
      }

      // Save to Users Table (Local DB)
      await _userRepository.addUser(
        domain.UserEntity(
          remoteId: user?.id ?? userId,
          email: normalizedEmail,
          username: normalizedUsername,
          fullName: event.name,
          role: role.toString().split('.').last,
          syncStatus: user != null ? 0 : 1, // 0 if synced, 1 if pending
        ),
      );

      // 3. Emit Authenticated
      if (user != null) {
        globalAuthNotifier.setOffline(false);
        globalAuthNotifier.setRole(role);
        emit(Authenticated(user, role: role));
      } else {
        globalAuthNotifier.setOffline(true);
        globalAuthNotifier.setRole(role);
        emit(
          AuthOffline(
            LocalUser(
              id: userId,
              email: normalizedEmail,
              role: role,
              metadata: {
                'full_name': event.name,
                'username': normalizedUsername,
              },
            ),
          ),
        );
      }
    } catch (e) {
      emit(AuthError('Registrasi gagal: $e'));
    }
  }

  Future<void> _onCheckAuthStatus(
    CheckAuthStatus event,
    Emitter<AuthState> emit,
  ) async {
    try {
      // 1. Try Online Session First
      if (_supabase != null) {
        final session = _supabase!.auth.currentSession;
        if (session != null) {
          final role = await _resolveRole(session.user);
          globalAuthNotifier.setOffline(false);
          globalAuthNotifier.setRole(role);
          emit(Authenticated(session.user, role: role));
          return;
        }
      }

      // 2. Fall back to the locally remembered session. We deliberately do
      // NOT attempt a silent password-based re-login here: that used to
      // work by keeping the user's real online password in secure storage
      // indefinitely so it could be replayed against signInWithPassword,
      // which meant a compromised device/keystore handed over the user's
      // actual reusable password, not just a local hash. Supabase's own
      // session persistence (backed by its refresh token) already restores
      // `currentSession` above whenever it's still valid; if it isn't, the
      // safe behavior is simply to stay in local/offline mode until the
      // user explicitly logs in online again.
      final lastUser = await _localDatasource.getLastLoggedInUser();
      if (lastUser != null) {
        globalAuthNotifier.setOffline(true);
        globalAuthNotifier.setRole(lastUser.role);
        emit(AuthOffline(lastUser));
      } else {
        globalAuthNotifier.setOffline(false);
        globalAuthNotifier.setRole(null);
        emit(Unauthenticated());
      }
    } catch (_) {
      // If error occurs, try fallback to local storage
      try {
        final lastUser = await _localDatasource.getLastLoggedInUser();
        if (lastUser != null) {
          globalAuthNotifier.setOffline(true);
          globalAuthNotifier.setRole(lastUser.role);
          emit(AuthOffline(lastUser));
        } else {
          globalAuthNotifier.setOffline(false);
          globalAuthNotifier.setRole(null);
          emit(Unauthenticated());
        }
      } catch (e) {
        globalAuthNotifier.setOffline(false);
        globalAuthNotifier.setRole(null);
        emit(Unauthenticated());
      }
    }
  }

  Future<void> _onOfflineLoginRequested(
    OfflineLoginRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());
    try {
      final lastUser = await _localDatasource.getLastLoggedInUser();

      if (lastUser != null) {
        globalAuthNotifier.setOffline(true);
        globalAuthNotifier.setRole(lastUser.role);
        emit(AuthOffline(lastUser));
      } else {
        emit(
          const AuthError(
            'Belum ada data akun di perangkat ini. Silakan Login Online atau Daftar Masjid Baru terlebih dahulu.',
          ),
        );
      }
    } catch (e) {
      emit(AuthError('Gagal masuk mode offline: $e'));
    }
  }

  Future<void> _onLoginRequested(
    LoginRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());

    try {
      final identifier = event.identifier.trim();
      final isEmail = identifier.contains('@');
      String? resolvedEmail = isEmail ? identifier : null;
      if (!isEmail) {
        final user = await _userRepository.getUserByUsername(identifier);
        resolvedEmail =
            user?.email ??
            await _localDatasource.getEmailByUsername(identifier);

        // Jika tidak ketemu di lokal, login menggunakan username tidak didukung online tanpa RPC khusus
        // Supabase secara default membutuhkan email.
      }

      // Try Online Login
      if (_supabase != null && resolvedEmail != null) {
        try {
          final response = await _supabase!.auth.signInWithPassword(
            email: resolvedEmail,
            password: event.password,
          );

          if (response.user != null) {
            await _handleSuccessfulLogin(response.user!, event.password, emit);
            return;
          }
        } catch (e) {
          if (_isNetworkError(e)) {
            // Server unreachable: the cached credentials below are the only
            // thing we can check against.
            debugPrint('Login online gagal (jaringan), coba lokal: $e');
          } else if (e is AuthException && _isDefinitiveRejection(e)) {
            // The server answered and said no (wrong password, password
            // changed/revoked elsewhere, unconfirmed email...). Falling back to
            // the local hash here let an old or revoked password keep
            // unlocking the app. The one exception is an account this device
            // created offline that has not been pushed yet: the server cannot
            // know it, so its rejection says nothing about the password.
            final localRow = await _userRepository.getUserByEmail(
              resolvedEmail,
            );
            final isUnsyncedLocalAccount =
                localRow != null &&
                localRow.syncStatus ==
                    domain_status.SyncStatus.pendingCreate.index;
            if (!isUnsyncedLocalAccount) {
              await _localDatasource.removeCachedPassword(resolvedEmail);
              emit(AuthError(_loginRejectionMessage(e)));
              return;
            }
          } else {
            debugPrint('Login error: $e');
            emit(
              AuthError(
                'Login gagal: ${e is AuthException ? e.message : e.toString()}',
              ),
            );
            return;
          }
        }
      }

      // If Supabase login failed or not configured, try Local Verification
      final localUser = await _localDatasource.verifyCredentials(
        event.identifier,
        event.password,
      );

      if (localUser != null) {
        // We intentionally do NOT self-signUp offline-provisioned accounts on
        // login. Doing so created a brand-new server account whose
        // handle_new_user() trigger forces role='viewer' -- silently
        // downgrading e.g. a bendahara to viewer -- and duplicated an email
        // that the admin's _pushUsers sync later tries to create again via the
        // admin-users Edge Function, wedging that row. Offline-provisioned
        // users stay offline until an admin's device syncs their account (which
        // creates it server-side with the correct role); then they log in
        // online normally.
        await _localDatasource.setLastLoggedInEmail(localUser.email);
        globalAuthNotifier.setOffline(true);
        globalAuthNotifier.setRole(localUser.role);
        emit(AuthOffline(localUser));
      } else {
        emit(
          AuthError(
            !event.identifier.contains('@')
                ? 'Username tidak ditemukan di perangkat. Gunakan email atau login online terlebih dahulu.'
                : 'Login gagal. Pastikan email/password benar atau koneksi internet tersedia.',
          ),
        );
      }
    } catch (e) {
      emit(AuthError('Login error: $e'));
    }
  }

  Future<void> _handleSuccessfulLogin(
    User user,
    String password,
    Emitter<AuthState> emit,
  ) async {
    final profile = await _resolveProfile(user);
    final role = profile.role;
    // public.profiles is the source of truth for name/username (admins edit
    // other users through the admin-users function, which updates profiles;
    // user_metadata is only a best-effort copy and is often stale). Fall back
    // to metadata only when the profile row could not be read.
    final username =
        (profile.username ?? user.userMetadata?['username'] as String?)
            ?.toLowerCase();
    final fullName =
        profile.fullName ?? user.userMetadata?['full_name'] as String?;

    // Save Credentials for Offline
    await _localDatasource.saveCredentials(
      email: user.email!,
      password: password,
      role: role.toString().split('.').last, // 'admin', etc.
      userId: user.id,
      metadata: {
        ...?user.userMetadata,
        'full_name': ?fullName,
        'username': ?username,
      },
      username: username,
    );

    // Sync User to Local DB
    final existingUser = await _userRepository.getUserByRemoteId(user.id);
    if (existingUser == null) {
      // Check by email/username if remoteId mismatch (legacy handling)
      final legacyUser = await _userRepository.getUserByUsername(
        username ?? '',
      );

      if (legacyUser != null) {
        await _userRepository.updateUser(
          legacyUser.copyWith(remoteId: user.id, syncStatus: 0),
        );
      } else {
        await _userRepository.addUser(
          domain.UserEntity(
            remoteId: user.id,
            email: user.email!,
            username: username,
            fullName: fullName,
            role: role.toString().split('.').last,
            syncStatus: 0,
          ),
        );
      }
    } else if (existingUser.syncStatus == 2) {
      // Preserve an offline profile edit that hasn't synced yet (pendingUpdate):
      // overwriting it with the server's stale values here would lose it. Only
      // refresh the server-authoritative role + remoteId; keep the edited
      // fields and the pending status so the sync engine pushes them up.
      await _userRepository.updateUser(
        existingUser.copyWith(
          remoteId: user.id,
          role: role.toString().split('.').last,
        ),
      );
    } else {
      await _userRepository.updateUser(
        domain.UserEntity(
          id: existingUser.id,
          remoteId: user.id,
          email: user.email!,
          username: username ?? existingUser.username,
          fullName: fullName ?? existingUser.fullName,
          role: role.toString().split('.').last,
          syncStatus: 0,
        ),
      );
    }

    globalAuthNotifier.setOffline(false);
    globalAuthNotifier.setRole(role);
    emit(Authenticated(user, role: role));
  }

  UserRole _roleFromName(String? roleStr) {
    switch (roleStr) {
      case 'admin':
        return UserRole.admin;
      case 'ketua':
        return UserRole.ketua;
      case 'bendahara':
        return UserRole.bendahara;
      case 'sekretaris':
        return UserRole.sekretaris;
      default:
        return UserRole.viewer;
    }
  }

  /// Resolves the role this session is allowed to act with.
  ///
  /// `user_metadata` is NOT an authorization source: any authenticated user can
  /// rewrite it with `auth.updateUser(data: {'role': 'admin'})`, which used to
  /// be enough to unlock every admin screen and route guard in the app. RLS
  /// still refused the writes server-side, so the damage was local ghost data
  /// -- but the app's own access control was trivially bypassable.
  ///
  /// `public.profiles.role` is the real thing: only an admin/ketua may change
  /// it (enforced by the `WITH CHECK` on the profiles UPDATE policy).
  ///
  /// When the server is unreachable we fall back to the role last confirmed BY
  /// the server for this account, and to `viewer` if there is none. We never
  /// fall back to metadata, otherwise an attacker could forge the claim and
  /// then simply go offline to make it stick.
  Future<UserRole> _resolveRole(User user) async {
    return (await _resolveProfile(user)).role;
  }

  /// Same as [_resolveRole] but also returns the profile's display fields
  /// (null when the profiles row could not be read) from the same query.
  Future<({UserRole role, String? fullName, String? username})> _resolveProfile(
    User user,
  ) async {
    final client = _supabase;
    if (client != null) {
      try {
        final row = await client
            .from('profiles')
            .select('role, full_name, username')
            .eq('id', user.id)
            .maybeSingle();
        final serverRole = row?['role'] as String?;
        if (serverRole != null) {
          final email = user.email;
          if (email != null) {
            await _localDatasource.saveStoredRole(email, serverRole);
          }
          final fullName = (row?['full_name'] as String?)?.trim();
          final username = (row?['username'] as String?)?.trim();
          return (
            role: _roleFromName(serverRole),
            fullName: (fullName == null || fullName.isEmpty) ? null : fullName,
            username: (username == null || username.isEmpty) ? null : username,
          );
        }
      } catch (e) {
        debugPrint('Could not read profiles.role, using cached role: $e');
      }
    }

    var role = UserRole.viewer;
    final email = user.email;
    if (email != null) {
      final cached = await _localDatasource.getStoredRole(email);
      if (cached != null) role = _roleFromName(cached);
    }
    return (role: role, fullName: null, username: null);
  }

  /// True for failures where the server never gave an answer (no network,
  /// DNS, timeouts, 5xx). Only these may fall back to offline verification.
  bool _isNetworkError(Object e) {
    if (e is AuthRetryableFetchException) return true;
    if (e is SocketException || e is TimeoutException) return true;
    // package:http's ClientException (not a direct dependency of this app).
    if (e.runtimeType.toString() == 'ClientException' ||
        e.toString().startsWith('ClientException')) {
      return true;
    }
    if (e is AuthException) {
      final status = int.tryParse(e.statusCode ?? '');
      if (status == null) return e is AuthUnknownException;
      return status >= 500;
    }
    return false;
  }

  /// True when Supabase Auth explicitly rejected the credentials (4xx).
  /// 408/429 are transient and say nothing about the password.
  bool _isDefinitiveRejection(AuthException e) {
    if (e is AuthRetryableFetchException) return false;
    final status = int.tryParse(e.statusCode ?? '');
    if (status == null) return false;
    return status >= 400 && status < 500 && status != 408 && status != 429;
  }

  String _loginRejectionMessage(AuthException e) {
    final msg = e.message.toLowerCase();
    if (msg.contains('invalid login credentials') ||
        e.code == 'invalid_credentials') {
      return 'Email/username atau password salah.';
    }
    if (msg.contains('email not confirmed') ||
        e.code == 'email_not_confirmed') {
      return 'Email belum dikonfirmasi. Buka tautan konfirmasi di inbox '
          'Anda, lalu login kembali.';
    }
    return 'Login ditolak server: ${e.message}';
  }

  String _registrationErrorMessage(Object e) {
    final text = e is AuthException ? e.message : e.toString();
    if (text.contains('Pendaftaran publik ditutup') ||
        text.contains('Database error saving new user')) {
      return 'Masjid ini sudah terdaftar. Pendaftaran mandiri ditutup — '
          'minta admin masjid membuatkan akun untuk Anda.';
    }
    if (_isNetworkError(e)) {
      return 'Registrasi gagal: perlu koneksi internet. Periksa koneksi '
          'Anda lalu coba lagi.';
    }
    return 'Registrasi online gagal: $text';
  }

  Future<void> _onLogoutRequested(
    LogoutRequested event,
    Emitter<AuthState> emit,
  ) async {
    globalAuthNotifier.setOffline(false);
    globalAuthNotifier.setRole(null);
    // Forget the local "last logged in" pointer FIRST and independently of
    // the server call: signOut() can throw offline, which used to skip this
    // and the next app start silently restored the logged-out user via
    // CheckAuthStatus -> AuthOffline.
    try {
      await _localDatasource.clearCredentials();
      // Jangan panggil await _appDatabase.clearAllData(); karena akan menghapus semua data transaksi dan aktivitas
    } catch (e) {
      debugPrint('clearCredentials failed on logout: $e');
    }
    try {
      if (_supabase != null) {
        // gotrue removes the local session before the network revoke, so a
        // network failure here still leaves the device signed out.
        await _supabase!.auth.signOut();
      }
    } catch (e) {
      debugPrint('Supabase signOut failed (likely offline): $e');
    }
    emit(Unauthenticated());
  }
}

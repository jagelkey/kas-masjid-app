import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';

/// The signed-in user as the UI needs it, whether the session is online
/// ([Authenticated]) or restored locally ([AuthOffline]).
class SessionInfo {
  const SessionInfo({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    required this.offline,
  });

  final String id;
  final String name;
  final String email;
  final UserRole role;
  final bool offline;
}

SessionInfo? sessionOf(AuthState state) {
  String nameOf(Object? fullName, String email) {
    final name = fullName is String ? fullName.trim() : '';
    return name.isNotEmpty ? name : email;
  }

  if (state is Authenticated) {
    final email = state.user.email ?? '';
    return SessionInfo(
      id: state.user.id,
      name: nameOf(state.user.userMetadata?['full_name'], email),
      email: email,
      role: state.role,
      offline: false,
    );
  }
  if (state is AuthOffline) {
    return SessionInfo(
      id: state.user.id,
      name: nameOf(state.user.metadata['full_name'], state.user.email),
      email: state.user.email,
      role: state.role,
      offline: true,
    );
  }
  return null;
}

/// Saving the profile passes through [AuthLoading]/[AuthSuccess]; widgets that
/// show who is signed in must not flicker or lose their buttons meanwhile.
bool isSettledAuthState(AuthState _, AuthState next) =>
    next is Authenticated || next is AuthOffline || next is Unauthenticated;

/// Roles with cash access. A ketua has none, so only an admin may create,
/// change or delete these accounts (the server enforces the same).
const cashRoles = {'admin', 'bendahara'};

String roleLabel(String role) => switch (role) {
  'admin' => 'Admin',
  'ketua' => 'Ketua',
  'bendahara' => 'Bendahara',
  'sekretaris' => 'Sekretaris',
  _ => 'Viewer',
};

/// What a role can manage; mirrors the getters on [UserRole].
String roleAccess(String role) => switch (role) {
  'admin' => 'Akses penuh',
  'ketua' => 'Qurban, pengguna, dan pengaturan',
  'bendahara' => 'Kas dan qurban',
  'sekretaris' => 'Kegiatan',
  _ => 'Hanya melihat',
};

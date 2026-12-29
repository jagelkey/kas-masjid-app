import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/services/admin_user_service.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain_status;
import 'package:masjid_app/domain/entities/user.dart';
import 'package:masjid_app/domain/repositories/user_repository.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;
import 'package:uuid/uuid.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

class UserListPage extends StatefulWidget {
  const UserListPage({super.key});

  @override
  State<UserListPage> createState() => _UserListPageState();
}

class _UserListPageState extends State<UserListPage> {
  final _userRepository = GetIt.I<UserRepository>();
  final _authLocalDatasource = GetIt.I<AuthLocalDatasource>();

  // Not built inside build(): that would resubscribe on every rebuild.
  late Stream<List<UserEntity>> _users = _userRepository.watchUsers();

  /// Role of the signed-in user operating this screen.
  UserRole? _actorRole() {
    final authState = context.read<AuthBloc>().state;
    if (authState is Authenticated) return authState.role;
    if (authState is AuthOffline) return authState.role;
    return null;
  }

  /// Server id of the signed-in user operating this screen.
  String? _actorId() {
    final authState = context.read<AuthBloc>().state;
    if (authState is Authenticated) return authState.user.id;
    if (authState is AuthOffline) return authState.user.id;
    return null;
  }

  bool get _actorIsAdmin => _actorRole() == UserRole.admin;

  bool _isSelf(UserEntity user) {
    final actorId = _actorId();
    return actorId != null && user.remoteId == actorId;
  }

  static const _refusal =
      'Hanya admin yang bisa mengelola akun admin dan bendahara';

  /// Only an admin may grant, edit or remove a role with cash access; the
  /// server rejects these for a ketua, so offering them only produced errors
  /// (or offline edits that could never sync). A row the server has not seen
  /// yet stays manageable, so it can be removed or given another role.
  bool _canManage(UserEntity user, {bool? actorIsAdmin}) =>
      !cashRoles.contains(user.role) ||
      user.syncStatus == domain_status.SyncStatus.pendingCreate.index ||
      (actorIsAdmin ?? _actorIsAdmin);

  /// Keeps offline sign-in and the session in step with a changed own email.
  Future<void> _moveOwnLogin(
    UserEntity user,
    String email,
    String name,
    String username,
    String password,
  ) async {
    final session = sessionOf(context.read<AuthBloc>().state);
    await _authLocalDatasource.updateProfile(
      currentEmail: session?.email ?? user.email,
      newEmail: email,
      newUsername: username.trim().toLowerCase(),
      newFullName: name,
      newPassword: password.isEmpty ? null : password,
      role: user.role,
      userId: user.remoteId!,
    );
    try {
      await Supabase.instance.client.auth.refreshSession();
    } catch (e) {
      // The next sign-in or token refresh brings the new address.
      debugPrint('Sesi belum diperbarui setelah ganti email: $e');
    }
  }

  AdminUserService _adminUserService() {
    try {
      return AdminUserService(Supabase.instance.client);
    } catch (_) {
      return const AdminUserService(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<AuthBloc, AuthState>(
      buildWhen: isSettledAuthState,
      builder: (context, authState) {
        final role = sessionOf(authState)?.role;
        final allowed = role?.canManageSettings ?? false;
        final expanded = AppSize.of(context).isExpanded;
        void add() => _openForm();
        return StreamBuilder<List<UserEntity>>(
          stream: allowed ? _users : null,
          builder: (context, snapshot) => AppPage(
            title: 'Pengguna',
            subtitle: 'Pengurus yang bisa masuk ke aplikasi',
            backTo: '/settings',
            showBack: !expanded,
            actions: [
              if (allowed)
                FilledButton.icon(
                  onPressed: add,
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 20),
                  label: const Text('Tambah pengguna'),
                ),
            ],
            fab: allowed
                ? FloatingActionButton.extended(
                    onPressed: add,
                    icon: const Icon(Icons.person_add_alt_1_rounded),
                    label: const Text('Pengguna'),
                  )
                : null,
            slivers: (context, width) {
              if (!allowed) {
                return [
                  sliverFill(
                    const AppEmptyState(
                      icon: Icons.lock_outline_rounded,
                      title: 'Akses ditolak',
                      message: 'Hanya admin dan ketua yang bisa membuka ini.',
                    ),
                  ),
                ];
              }
              if (snapshot.hasError) {
                return [
                  sliverFill(
                    AppErrorState(
                      title: 'Pengguna belum bisa dimuat',
                      onRetry: () =>
                          setState(() => _users = _userRepository.watchUsers()),
                    ),
                  ),
                ];
              }
              final users = snapshot.data;
              if (users == null) return [sliverBox(const AppSkeleton())];
              if (users.isEmpty) {
                return [
                  sliverFill(
                    const AppEmptyState(
                      icon: Icons.group_outlined,
                      title: 'Belum ada pengguna',
                      message:
                          'Daftar pengurus tampil setelah data tersinkron.',
                    ),
                  ),
                ];
              }
              final isAdmin = role == UserRole.admin;
              return [
                if (width >= kTableWidth)
                  _table(users, isAdmin)
                else
                  _list(users, isAdmin),
              ];
            },
          ),
        );
      },
    );
  }

  static String _nameOf(UserEntity user) {
    final name = user.fullName?.trim() ?? '';
    return name.isEmpty ? 'Tanpa nama' : name;
  }

  static AppBadge _roleBadge(UserEntity user) => AppBadge(
    roleLabel(user.role),
    tone: user.role == 'admin' ? AppTone.ok : AppTone.neutral,
  );

  Widget _list(List<UserEntity> users, bool isAdmin) => SliverList.builder(
    itemCount: users.length,
    itemBuilder: (context, index) {
      final user = users[index];
      return AppCardRow(
        first: index == 0,
        last: index == users.length - 1,
        minHeight: 72,
        onTap: _canManage(user, actorIsAdmin: isAdmin)
            ? () => _openForm(user)
            : null,
        child: Row(
          children: [
            AppAvatar(_nameOf(user), size: 44),
            const SizedBox(width: 12),
            Expanded(
              child: AppRowText(
                _nameOf(user),
                suffix: _isSelf(user) ? '(Anda)' : null,
                subtitle: user.email,
                subtitleLines: 1,
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _roleBadge(user),
                if (user.syncStatus != 0) ...[
                  const SizedBox(height: 4),
                  const AppPendingBadge(),
                ],
              ],
            ),
          ],
        ),
      );
    },
  );

  Widget _table(List<UserEntity> users, bool isAdmin) {
    void Function()? open(UserEntity user) =>
        _canManage(user, actorIsAdmin: isAdmin) ? () => _openForm(user) : null;
    return AppTableSliver(
      columns: const [
        AppColumn('Nama', flex: 38),
        AppColumn('Peran', flex: 20),
        AppColumn('Bisa mengelola', flex: 30),
        AppColumn('Tindakan', flex: 12, end: true),
      ],
      rowPadding: 10,
      rowCount: users.length,
      cells: (context, index) {
        final user = users[index];
        final edit = open(user);
        return [
          Row(
            children: [
              AppAvatar(_nameOf(user)),
              const SizedBox(width: 12),
              Expanded(
                child: AppRowText(
                  _nameOf(user),
                  titleSize: 15,
                  suffix: _isSelf(user) ? '(Anda)' : null,
                  subtitle: user.email,
                  subtitleLines: 1,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _roleBadge(user),
              if (user.syncStatus != 0) const AppPendingBadge(),
            ],
          ),
          AppCell(roleAccess(user.role)),
          if (edit == null)
            const Tooltip(
              message: _refusal,
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Icon(
                  Icons.lock_outline_rounded,
                  size: 20,
                  color: AppColors.muted,
                ),
              ),
            )
          else
            IconButton(
              tooltip: 'Ubah ${_nameOf(user)}',
              icon: const Icon(Icons.edit_outlined),
              onPressed: edit,
            ),
        ];
      },
    );
  }

  Future<void> _openForm([UserEntity? user]) async {
    final form = GlobalKey<_UserFormState>();
    // Changing your own role from here would let a ketua/admin demote (or lock
    // out) themselves by accident; the role is read-only for self.
    final isSelf = user != null && _isSelf(user);
    final result = await showAppOverlay<_UserFormResult>(
      context,
      title: user == null ? 'Tambah pengguna' : 'Ubah pengguna',
      maxWidth: 620,
      body: (_) => _UserForm(
        key: form,
        user: user,
        isSelf: isSelf,
        // Keep the current value selectable even if the actor may not grant it.
        actorIsAdmin: _actorIsAdmin,
      ),
      footer: (overlay) => AppOverlayActions(
        secondary: user != null && !isSelf
            ? AppDeleteButton(
                onPressed: () {
                  Navigator.of(overlay).pop();
                  _confirmDeleteUser(user);
                },
              )
            : OutlinedButton(
                onPressed: () => Navigator.of(overlay).pop(),
                child: const Text('Batal'),
              ),
        primary: FilledButton(
          onPressed: () {
            final result = form.currentState!.validated();
            if (result != null) Navigator.of(overlay).pop(result);
          },
          child: Text(user == null ? 'Simpan pengguna' : 'Simpan perubahan'),
        ),
      ),
    );
    if (result == null || !mounted) return;
    if (user == null) {
      await _addNewUser(
        result.name,
        result.username,
        result.email,
        result.role,
        result.password,
      );
    } else {
      await _updateUserFull(
        user,
        result.name,
        result.username,
        result.email,
        isSelf ? user.role : result.role,
        result.password,
      );
    }
  }

  Future<void> _addNewUser(
    String name,
    String username,
    String email,
    String role,
    String password,
  ) async {
    try {
      final normalizedUsername = username.trim().toLowerCase();
      final existingUsers = await _userRepository.getUsers();
      final emailExists = existingUsers.any(
        (u) => u.email.toLowerCase() == email.toLowerCase(),
      );
      final usernameExists = existingUsers.any(
        (u) => (u.username ?? '').toLowerCase() == normalizedUsername,
      );
      if (emailExists) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Email sudah terdaftar')),
          );
        }
        return;
      }
      if (usernameExists) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Username sudah terdaftar')),
          );
        }
        return;
      }

      if (cashRoles.contains(role) && !_actorIsAdmin) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text(_refusal)));
        }
        return;
      }

      // Generate a local ID for offline user
      String userId = const Uuid().v4();
      int syncStatus = domain_status.SyncStatus.pendingCreate.index;

      // Check connectivity and try to create online first
      final connectivityResult = await Connectivity().checkConnectivity();
      final isOnline =
          connectivityResult.contains(ConnectivityResult.mobile) ||
          connectivityResult.contains(ConnectivityResult.wifi);

      bool savedOffline = !isOnline;
      if (isOnline) {
        final result = await _adminUserService().createUser(
          email: email,
          password: password,
          fullName: name,
          username: normalizedUsername,
          role: role,
        );
        if (result.isSuccess && result.userId != null) {
          userId = result.userId!;
          syncStatus = domain_status.SyncStatus.synced.index;
        } else if (result.isNetworkFailure) {
          // The server was never reached: queue it as an offline create.
          debugPrint('Gagal create user online (jaringan): ${result.message}');
          savedOffline = true;
        } else {
          // The server answered and refused (403, duplicate email, invalid
          // data...). Saving it locally would only create a pendingCreate row
          // that fails the same way on every sync, plus offline credentials
          // for an account that does not exist. Report and stop.
          debugPrint('Server menolak create user: ${result.message}');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Gagal menambah pengguna: '
                  '${result.message ?? 'ditolak server'}',
                ),
              ),
            );
          }
          return;
        }
      }

      if (savedOffline && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Offline: pengguna disimpan di perangkat ini dan dikirim saat '
              'online. Kata sandi hanya tersimpan di perangkat ini.',
            ),
          ),
        );
      }

      // 1. Save credentials securely (so they can login offline).
      // markAsLastLoggedIn: false -- this account belongs to someone else. The
      // admin doing the provisioning must stay the current user on this device.
      await _authLocalDatasource.saveCredentials(
        email: email,
        password: password,
        role: role,
        userId: userId,
        metadata: {'full_name': name, 'username': normalizedUsername},
        username: normalizedUsername,
        markAsLastLoggedIn: false,
      );

      // Offline-created users keep their password until the sync engine
      // creates them server-side.
      if (syncStatus == domain_status.SyncStatus.pendingCreate.index) {
        await _authLocalDatasource.savePendingUserPassword(userId, password);
      }

      // 2. Save user profile to local database
      final newUser = UserEntity(
        remoteId: userId, // Use UUID as remoteId for offline users too
        email: email,
        username: normalizedUsername,
        fullName: name,
        role: role,
        syncStatus: syncStatus,
      );

      await _userRepository.addUser(newUser);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              savedOffline
                  ? 'Pengguna ditambahkan, menunggu dikirim'
                  : 'Pengguna ditambahkan',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal menambah pengguna: $e')));
      }
    }
  }

  Future<void> _confirmDeleteUser(UserEntity user) async {
    final authState = context.read<AuthBloc>().state;
    String? currentUserId;
    if (authState is Authenticated) {
      currentUserId = authState.user.id;
    } else if (authState is AuthOffline) {
      currentUserId = authState.user.id;
    }

    if (user.remoteId == currentUserId && currentUserId != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Anda tidak dapat menghapus akun Anda sendiri'),
        ),
      );
      return;
    }

    if (!_canManage(user)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text(_refusal)));
      return;
    }

    final confirmed = await showAppConfirm(
      context,
      title: 'Hapus pengguna ini?',
      message:
          '${user.fullName ?? user.email} tidak bisa lagi masuk ke aplikasi. '
          'Tindakan ini tidak bisa dibatalkan.',
      confirmLabel: 'Hapus pengguna',
      icon: Icons.delete_outline_rounded,
    );
    if (confirmed) await _deleteUser(user);
  }

  Future<void> _deleteUser(UserEntity user) async {
    if (user.id == null) return;
    try {
      await _userRepository.deleteUser(user.id!);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Pengguna dihapus')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal menghapus pengguna: $e')));
      }
    }
  }

  Future<void> _updateUserFull(
    UserEntity user,
    String name,
    String username,
    String email,
    String role,
    String password,
  ) async {
    try {
      if (!_canManage(user) || (cashRoles.contains(role) && !_actorIsAdmin)) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text(_refusal)));
        }
        return;
      }
      if (_isSelf(user) && role != user.role) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Anda tidak dapat mengubah peran akun sendiri'),
            ),
          );
        }
        return;
      }

      final connectivityResult = await Connectivity().checkConnectivity();
      final isOnline =
          connectivityResult.contains(ConnectivityResult.mobile) ||
          connectivityResult.contains(ConnectivityResult.wifi);

      // Handle Pending Create User (Promote to Online)
      if (user.syncStatus == domain_status.SyncStatus.pendingCreate.index) {
        if (isOnline && password.isNotEmpty) {
          try {
            final result = await _adminUserService().createUser(
              email: email,
              password: password,
              fullName: name,
              username: username.trim().toLowerCase(),
              role: role,
            );

            if (result.isSuccess && result.userId != null) {
              final normalizedUsername = username.trim().toLowerCase();
              final updatedUser = UserEntity(
                id: user.id,
                remoteId: result.userId!,
                email: email,
                username: normalizedUsername,
                fullName: name,
                role: role,
                // The server now has this user: store the real auth id and
                // mark it synced so the sync engine does not create it again.
                syncStatus: domain_status.SyncStatus.synced.index,
              );
              await _userRepository.updateUser(updatedUser);
              // The pending password only existed to let sync create the
              // account; it must not linger in storage once that is done.
              final localId = user.remoteId;
              if (localId != null) {
                await _authLocalDatasource.deletePendingUserPassword(localId);
              }
              // Re-key the cached offline credentials to the real server id.
              await _authLocalDatasource.saveCredentials(
                email: email,
                password: password,
                role: role,
                userId: result.userId!,
                metadata: {'full_name': name, 'username': normalizedUsername},
                username: normalizedUsername,
                markAsLastLoggedIn: false,
              );
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Pengguna baru sudah terkirim ke server'),
                  ),
                );
              }
              return;
            }
            if (!result.isNetworkFailure) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Server menolak pengguna ini: '
                      '${result.message ?? 'tidak diketahui'}',
                    ),
                  ),
                );
              }
              // A definite refusal: saving locally would report success and
              // then fail the same way on every sync.
              return;
            }
          } catch (e) {
            debugPrint('Gagal create user online saat edit: $e');
            // Continue to local update
          }
        }
      }

      // 1. Sign-in details are changed online only, by the server function:
      // another account's password, and your own e-mail, which the sync would
      // only write to the profile row and leave the login on the old address.
      var base = user.serverVersion;
      var passwordChanged = false;
      final unsent =
          user.syncStatus == domain_status.SyncStatus.pendingCreate.index;
      final ownEmailChanged = !unsent && _isSelf(user) && email != user.email;
      final newPassword = !unsent && password.isNotEmpty;
      if (ownEmailChanged || newPassword) {
        if (!isOnline) {
          if (mounted) {
            showAppMessage(
              context,
              ownEmailChanged
                  ? 'Email belum diganti: perlu koneksi internet.'
                  : 'Ganti kata sandi perlu koneksi internet',
              error: true,
            );
          }
          return;
        }

        if (user.remoteId != null) {
          final changed = await GetIt.I<SyncService>().setUserLogin(
            user.remoteId!,
            email: ownEmailChanged ? email : null,
            password: newPassword ? password : null,
            base: base,
          );
          if (!changed.result.isSuccess) {
            if (mounted) {
              final what = ownEmailChanged
                  ? 'Email belum diganti'
                  : 'Gagal mengganti kata sandi';
              showAppMessage(
                context,
                '$what: ${changed.result.message}',
                error: true,
              );
            }
            return;
          }
          base = changed.base;
          passwordChanged = newPassword;
          if (ownEmailChanged) {
            await _moveOwnLogin(user, email, name, username, password);
          }
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Kata sandi pengguna ini belum bisa diganti. Hapus lalu buat baru.',
                ),
              ),
            );
          }
        }
      }

      // Nothing but the sign-in details: queueing the other fields would only
      // risk a conflict over values the operator never touched.
      if (!unsent &&
          name == (user.fullName ?? '') &&
          username.trim().toLowerCase() == (user.username ?? '') &&
          (email == user.email || ownEmailChanged) &&
          role == user.role) {
        if (ownEmailChanged) {
          // The server has it; only this copy is left to follow.
          await _userRepository.updateUser(
            user.copyWith(email: email, serverVersion: base),
          );
        }
        if (mounted) {
          showAppMessage(
            context,
            ownEmailChanged
                ? 'Mulai sekarang masuk dengan $email'
                : passwordChanged
                ? 'Kata sandi diganti'
                : 'Tidak ada perubahan untuk disimpan',
          );
          // The session still shows the old address.
          if (ownEmailChanged) {
            context.read<AuthBloc>().add(CheckAuthStatus());
          }
        }
        return;
      }

      // 2. Update Entity Local
      // Jika status sebelumnya pendingCreate, tetap pendingCreate
      int newSyncStatus = domain_status.SyncStatus.pendingUpdate.index;
      if (user.syncStatus == domain_status.SyncStatus.pendingCreate.index) {
        newSyncStatus = domain_status.SyncStatus.pendingCreate.index;
      }

      final updatedUser = UserEntity(
        id: user.id,
        remoteId: user.remoteId,
        email: email,
        username: username.trim().toLowerCase(),
        fullName: name,
        role: role,
        syncStatus: newSyncStatus,
        serverVersion: base,
      );

      await _userRepository.updateUser(updatedUser);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ownEmailChanged
                  ? 'Mulai sekarang masuk dengan $email'
                  : 'Perubahan pengguna disimpan',
            ),
          ),
        );
        // The session still shows the old address.
        if (ownEmailChanged) context.read<AuthBloc>().add(CheckAuthStatus());
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal mengubah pengguna: $e')));
      }
    }
  }
}

typedef _UserFormResult = ({
  String name,
  String username,
  String email,
  String role,
  String password,
});

class _UserForm extends StatefulWidget {
  const _UserForm({
    super.key,
    required this.user,
    required this.isSelf,
    required this.actorIsAdmin,
  });

  final UserEntity? user;
  final bool isSelf;
  final bool actorIsAdmin;

  @override
  State<_UserForm> createState() => _UserFormState();
}

class _UserFormState extends State<_UserForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.user?.fullName);
  late final _username = TextEditingController(text: widget.user?.username);
  late final _email = TextEditingController(text: widget.user?.email);
  final _password = TextEditingController();
  late String _role = widget.user?.role ?? 'viewer';

  /// A role the account already has stays selectable, so it shows.
  bool _offers(String role) =>
      widget.actorIsAdmin ||
      !cashRoles.contains(role) ||
      widget.user?.role == role;

  @override
  void dispose() {
    _name.dispose();
    _username.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  _UserFormResult? validated() => !validateForm(_formKey)
      ? null
      : (
          name: _name.text.trim(),
          username: _username.text,
          email: _email.text.trim().toLowerCase(),
          role: _role,
          password: _password.text,
        );

  String get _roleHelp {
    if (widget.isSelf) return 'Peran akun sendiri tidak bisa diubah.';
    return switch (_role) {
      'admin' => 'Admin punya akses penuh, termasuk mengatur admin lain.',
      'viewer' => 'Viewer hanya bisa melihat data.',
      _ =>
        '${roleLabel(_role)} bisa mengelola '
            '${roleAccess(_role).toLowerCase()}.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.user != null;
    return Form(
      key: _formKey,
      child: AppStack(
        gap: 18,
        children: [
          AppTextField(
            label: 'Nama lengkap',
            controller: _name,
            icon: Icons.person_outline_rounded,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            validator: (value) {
              final name = (value ?? '').trim();
              if (name.isEmpty) return 'Nama wajib diisi';
              if (name.length < 3) return 'Nama minimal 3 karakter';
              return null;
            },
          ),
          LayoutBuilder(
            builder: (context, constraints) => AppColumns(
              width: constraints.maxWidth,
              breakpoint: 460,
              gap: constraints.maxWidth < 460 ? 18 : 14,
              left: [
                AppTextField(
                  label: 'Username',
                  controller: _username,
                  hint: 'siti_aminah',
                  textInputAction: TextInputAction.next,
                  validator: (value) {
                    final username = (value ?? '').trim();
                    if (username.isEmpty) return 'Username wajib diisi';
                    if (username.length < 3) {
                      return 'Username minimal 3 karakter';
                    }
                    if (!RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(username)) {
                      return 'Hanya huruf, angka, dan garis bawah';
                    }
                    return null;
                  },
                ),
              ],
              right: [
                AppTextField(
                  label: 'Email',
                  controller: _email,
                  hint: 'nama@email.com',
                  keyboardType: TextInputType.emailAddress,
                  help: widget.isSelf
                      ? 'Juga untuk masuk. Mengganti perlu internet.'
                      : null,
                  textInputAction: TextInputAction.next,
                  validator: (value) {
                    final email = (value ?? '').trim();
                    if (email.isEmpty) return 'Email wajib diisi';
                    if (!RegExp(
                      r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                    ).hasMatch(email)) {
                      return 'Format email tidak valid';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          AppTextField(
            label: editing ? 'Kata sandi baru' : 'Kata sandi awal',
            optional: editing,
            controller: _password,
            password: true,
            icon: Icons.lock_outline_rounded,
            help: editing
                ? 'Kosongkan jika tidak ingin mengganti'
                : 'Minimal 6 karakter',
            textInputAction: TextInputAction.done,
            validator: (value) {
              final password = value ?? '';
              if (password.isEmpty) {
                return editing ? null : 'Kata sandi wajib diisi';
              }
              if (password.length < 6) return 'Kata sandi minimal 6 karakter';
              return null;
            },
          ),
          AppChipsField<String>(
            label: 'Peran',
            options: [
              for (final role in [
                'bendahara',
                'sekretaris',
                'ketua',
                'viewer',
                'admin',
              ])
                if (_offers(role)) AppOption(role, roleLabel(role)),
            ],
            value: _role,
            onChanged: widget.isSelf
                ? null
                : (role) => setState(() => _role = role),
            help: _roleHelp,
          ),
        ],
      ),
    );
  }
}

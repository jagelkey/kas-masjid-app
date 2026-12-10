import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/services/admin_user_service.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain_status;
import 'package:masjid_app/domain/entities/user.dart';
import 'package:masjid_app/domain/repositories/user_repository.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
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

  /// Only an admin may grant, edit or remove an admin account; the
  /// admin-users Edge Function rejects these for a ketua anyway, so offering
  /// them only produced confusing server errors (or offline edits that could
  /// never sync).
  bool _canManage(UserEntity user, {bool? actorIsAdmin}) =>
      user.role != 'admin' || (actorIsAdmin ?? _actorIsAdmin);

  List<DropdownMenuItem<String>> _roleItems({required bool includeAdmin}) {
    return [
      if (includeAdmin)
        const DropdownMenuItem(value: 'admin', child: Text('Admin')),
      const DropdownMenuItem(value: 'ketua', child: Text('Ketua')),
      const DropdownMenuItem(value: 'bendahara', child: Text('Bendahara')),
      const DropdownMenuItem(value: 'sekretaris', child: Text('Sekretaris')),
      const DropdownMenuItem(value: 'viewer', child: Text('Viewer')),
    ];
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
      builder: (context, authState) {
        final isAdmin =
            (authState is Authenticated && authState.role.canManageSettings) ||
            (authState is AuthOffline && authState.role.canManageSettings);
        final UserRole? actorRole = authState is Authenticated
            ? authState.role
            : authState is AuthOffline
            ? authState.role
            : null;

        if (!isAdmin) {
          return Scaffold(
            appBar: AppBar(title: const Text('Manajemen Pengguna')),
            body: const Center(child: Text('Akses ditolak')),
          );
        }

        return Scaffold(
          appBar: AppBar(title: const Text('Manajemen Pengguna')),
          body: StreamBuilder<List<UserEntity>>(
            stream: _userRepository.watchUsers(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 48,
                        color: AppColors.danger,
                      ),
                      const SizedBox(height: 12),
                      const Text('Gagal memuat data pengguna'),
                      const SizedBox(height: 8),
                      FilledButton.tonal(
                        onPressed: () => setState(() {}),
                        child: const Text('Coba Lagi'),
                      ),
                    ],
                  ),
                );
              }

              final users = snapshot.data ?? [];

              if (users.isEmpty) {
                return const Center(
                  child: Text('Tidak ada pengguna ditemukan'),
                );
              }

              return ListView.builder(
                itemCount: users.length,
                itemBuilder: (context, index) {
                  final user = users[index];
                  return _buildUserTile(
                    user,
                    actorIsAdmin: actorRole == UserRole.admin,
                  );
                },
              );
            },
          ),
          floatingActionButton: FloatingActionButton(
            onPressed: _showAddUserDialog,
            child: const Icon(Icons.add),
          ),
        );
      },
    );
  }

  void _showAddUserDialog() {
    final nameController = TextEditingController();
    final usernameController = TextEditingController();
    final emailController = TextEditingController();
    final passwordController = TextEditingController();
    String selectedRole = 'viewer';
    bool obscurePassword = true;
    final formKey = GlobalKey<FormState>();
    final canGrantAdmin = _actorIsAdmin;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tambah Pengguna Baru'),
        content: StatefulBuilder(
          builder: (context, setState) {
            return SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: nameController,
                      decoration: const InputDecoration(
                        labelText: 'Nama Lengkap',
                      ),
                      textInputAction: TextInputAction.next,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Nama wajib diisi';
                        }
                        if (value.trim().length < 3) {
                          return 'Nama minimal 3 karakter';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: usernameController,
                      decoration: const InputDecoration(labelText: 'Username'),
                      textInputAction: TextInputAction.next,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Username wajib diisi';
                        }
                        if (value.trim().length < 3) {
                          return 'Username minimal 3 karakter';
                        }
                        if (!RegExp(
                          r'^[a-zA-Z0-9_]+$',
                        ).hasMatch(value.trim())) {
                          return 'Username hanya huruf, angka, underscore';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: emailController,
                      decoration: const InputDecoration(labelText: 'Email'),
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Email wajib diisi';
                        }
                        if (!RegExp(
                          r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                        ).hasMatch(value.trim())) {
                          return 'Format email tidak valid';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: passwordController,
                      decoration: InputDecoration(
                        labelText: 'Password',
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscurePassword
                                ? Icons.visibility
                                : Icons.visibility_off,
                          ),
                          onPressed: () {
                            setState(() {
                              obscurePassword = !obscurePassword;
                            });
                          },
                        ),
                      ),
                      obscureText: obscurePassword,
                      textInputAction: TextInputAction.done,
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'Password wajib diisi';
                        }
                        if (value.length < 6) {
                          return 'Password minimal 6 karakter';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      key: ValueKey(selectedRole),
                      initialValue: selectedRole,
                      decoration: const InputDecoration(labelText: 'Role'),
                      items: _roleItems(includeAdmin: canGrantAdmin),
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => selectedRole = value);
                        }
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                Navigator.pop(ctx);
                _addNewUser(
                  nameController.text,
                  usernameController.text,
                  emailController.text.trim().toLowerCase(),
                  selectedRole,
                  passwordController.text,
                );
              }
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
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

      if (role == 'admin' && !_actorIsAdmin) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Hanya admin yang dapat membuat akun admin'),
            ),
          );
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
              'Offline: User dibuat lokal dan akan disinkronkan saat online. '
              'Password hanya tersimpan di perangkat ini.',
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
                  ? 'Pengguna berhasil ditambahkan (Lokal)'
                  : 'Pengguna berhasil ditambahkan',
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

  Widget _buildUserTile(UserEntity user, {required bool actorIsAdmin}) {
    final String currentRole = user.role;
    final String name = user.fullName ?? 'Tanpa Nama';
    final String email = user.email;

    return ListTile(
      leading: CircleAvatar(
        child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?'),
      ),
      title: Text(name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(email),
          const SizedBox(height: 4),
          Row(
            children: [
              Chip(
                label: Text(
                  currentRole.toUpperCase(),
                  style: const TextStyle(fontSize: 10),
                ),
                backgroundColor: _getRoleColor(
                  currentRole,
                ).withValues(alpha: 0.2),
                labelStyle: TextStyle(color: _getRoleColor(currentRole)),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
              ),
              if (user.syncStatus != 0) ...[
                const SizedBox(width: 8),
                const Icon(Icons.sync, size: 14, color: Colors.grey),
              ],
            ],
          ),
        ],
      ),
      trailing: !_canManage(user, actorIsAdmin: actorIsAdmin)
          ? null
          : PopupMenuButton<String>(
              onSelected: (value) {
                if (value == 'edit') {
                  _showRoleDialog(user);
                } else if (value == 'delete') {
                  _confirmDeleteUser(user);
                }
              },
              itemBuilder: (BuildContext context) {
                return [
                  const PopupMenuItem(
                    value: 'edit',
                    child: Row(
                      children: [
                        Icon(Icons.edit, color: Colors.blue),
                        SizedBox(width: 8),
                        Text('Edit User'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: Row(
                      children: [
                        Icon(Icons.delete, color: Colors.red),
                        SizedBox(width: 8),
                        Text('Hapus User'),
                      ],
                    ),
                  ),
                ];
              },
            ),
    );
  }

  void _confirmDeleteUser(UserEntity user) {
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hanya admin yang dapat menghapus akun admin'),
        ),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus Pengguna?'),
        content: Text(
          'Apakah Anda yakin ingin menghapus pengguna ${user.fullName ?? user.email}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _deleteUser(user);
            },
            child: const Text('Hapus', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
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

  Color _getRoleColor(String role) {
    switch (role) {
      case 'admin':
        return Colors.red;
      case 'ketua':
        return Colors.purple;
      case 'bendahara':
        return Colors.green;
      case 'sekretaris':
        return Colors.blue;
      default:
        return Colors.grey;
    }
  }

  void _showRoleDialog(UserEntity user) {
    final nameController = TextEditingController(text: user.fullName);
    final usernameController = TextEditingController(text: user.username);
    final emailController = TextEditingController(text: user.email);
    final passwordController = TextEditingController();
    String selectedRole = user.role;
    bool obscurePassword = true;
    final formKey = GlobalKey<FormState>();
    // Changing your own role from here would let a ketua/admin demote (or
    // lock out) themselves by accident; the role field is read-only for self.
    final isSelf = _isSelf(user);
    final canGrantAdmin = _actorIsAdmin;
    // Keep the current value selectable even if the actor may not grant it.
    final roleItems = _roleItems(
      includeAdmin: canGrantAdmin || user.role == 'admin',
    );

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Edit User: ${user.fullName ?? user.email}'),
        content: StatefulBuilder(
          builder: (context, setState) {
            return SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: nameController,
                      decoration: const InputDecoration(
                        labelText: 'Nama Lengkap',
                      ),
                      textInputAction: TextInputAction.next,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Nama wajib diisi';
                        }
                        if (value.trim().length < 3) {
                          return 'Nama minimal 3 karakter';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: usernameController,
                      decoration: const InputDecoration(labelText: 'Username'),
                      textInputAction: TextInputAction.next,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Username wajib diisi';
                        }
                        if (value.trim().length < 3) {
                          return 'Username minimal 3 karakter';
                        }
                        if (!RegExp(
                          r'^[a-zA-Z0-9_]+$',
                        ).hasMatch(value.trim())) {
                          return 'Username hanya huruf, angka, underscore';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: emailController,
                      decoration: const InputDecoration(labelText: 'Email'),
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Email wajib diisi';
                        }
                        if (!RegExp(
                          r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                        ).hasMatch(value.trim())) {
                          return 'Format email tidak valid';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: passwordController,
                      decoration: InputDecoration(
                        labelText: 'Password Baru (Opsional)',
                        helperText: 'Kosongkan jika tidak ingin mengubah',
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscurePassword
                                ? Icons.visibility
                                : Icons.visibility_off,
                          ),
                          onPressed: () {
                            setState(() {
                              obscurePassword = !obscurePassword;
                            });
                          },
                        ),
                      ),
                      obscureText: obscurePassword,
                      textInputAction: TextInputAction.done,
                      validator: (value) {
                        if (value != null &&
                            value.isNotEmpty &&
                            value.length < 6) {
                          return 'Password minimal 6 karakter';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      key: ValueKey(selectedRole),
                      initialValue: selectedRole,
                      decoration: InputDecoration(
                        labelText: 'Role',
                        helperText: isSelf
                            ? 'Anda tidak dapat mengubah role akun sendiri'
                            : null,
                      ),
                      items: roleItems,
                      onChanged: isSelf
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => selectedRole = value);
                              }
                            },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                Navigator.pop(ctx);
                _updateUserFull(
                  user,
                  nameController.text,
                  usernameController.text,
                  emailController.text.trim().toLowerCase(),
                  isSelf ? user.role : selectedRole,
                  passwordController.text,
                );
              }
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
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
      if (!_canManage(user) || (role == 'admin' && !_actorIsAdmin)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Hanya admin yang dapat mengelola akun admin'),
            ),
          );
        }
        return;
      }
      if (_isSelf(user) && role != user.role) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Anda tidak dapat mengubah role akun sendiri'),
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
                    content: Text('User baru berhasil disinkronkan ke server'),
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
                      'Server menolak membuat user: '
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

      // 1. Update Password if provided (Online Only) for existing users
      if (password.isNotEmpty &&
          user.syncStatus != domain_status.SyncStatus.pendingCreate.index) {
        if (!isOnline) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Ganti password hanya bisa dilakukan saat online',
                ),
              ),
            );
          }
          return;
        }

        if (user.remoteId != null) {
          final result = await _adminUserService().updateUser(
            userId: user.remoteId!,
            email: email,
            fullName: name,
            username: username.trim().toLowerCase(),
            role: role,
            password: password,
          );
          if (!result.isSuccess) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Gagal update password online: ${result.message}',
                  ),
                ),
              );
            }
            return;
          }
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Update password user lokal belum didukung (Hapus & Buat Baru)',
                ),
              ),
            );
          }
        }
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
      );

      await _userRepository.updateUser(updatedUser);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('User berhasil diperbarui')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal update user: $e')));
      }
    }
  }
}

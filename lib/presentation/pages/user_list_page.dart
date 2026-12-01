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

class UserListPage extends StatefulWidget {
  const UserListPage({super.key});

  @override
  State<UserListPage> createState() => _UserListPageState();
}

class _UserListPageState extends State<UserListPage> {
  final _userRepository = GetIt.I<UserRepository>();
  final _authLocalDatasource = GetIt.I<AuthLocalDatasource>();
  late Stream<List<UserEntity>> _users = _userRepository.watchUsers();

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  bool _isSelf(UserEntity user) {
    final authState = context.read<AuthBloc>().state;
    String? currentUserId;
    String? currentEmail;
    if (authState is Authenticated) {
      currentUserId = authState.user.id;
      currentEmail = authState.user.email;
    } else if (authState is AuthOffline) {
      currentUserId = authState.user.id;
      currentEmail = authState.user.email;
    }

    final isSelfId =
        currentUserId != null &&
        ((user.remoteId != null && user.remoteId == currentUserId) ||
            user.id.toString() == currentUserId ||
            'local_${user.id}' == currentUserId);
    final isSelfEmail =
        currentEmail != null &&
        user.email.trim().toLowerCase() == currentEmail.trim().toLowerCase();
    return isSelfId || isSelfEmail;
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

        if (!isAdmin) {
          return Scaffold(
            appBar: AppBar(title: const Text('Manajemen Pengguna')),
            body: const Center(child: Text('Akses ditolak')),
          );
        }

        return Scaffold(
          appBar: AppBar(title: const Text('Manajemen Pengguna')),
          body: StreamBuilder<List<UserEntity>>(
            stream: _users,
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
                        onPressed: () => setState(
                          () => _users = _userRepository.watchUsers(),
                        ),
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
                  return _buildUserTile(user);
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

  bool _isCallerAdmin() {
    final authState = context.read<AuthBloc>().state;
    if (authState is Authenticated) {
      return authState.role == UserRole.admin;
    } else if (authState is AuthOffline) {
      return authState.role == UserRole.admin;
    }
    return false;
  }

  void _showAddUserDialog() {
    final isCallerAdmin = _isCallerAdmin();
    final nameController = TextEditingController();
    final usernameController = TextEditingController();
    final emailController = TextEditingController();
    final passwordController = TextEditingController();
    String selectedRole = 'viewer';
    bool obscurePassword = true;
    final formKey = GlobalKey<FormState>();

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
                      items: [
                        if (isCallerAdmin)
                          const DropdownMenuItem(
                            value: 'admin',
                            child: Text('Admin'),
                          ),
                        const DropdownMenuItem(
                          value: 'ketua',
                          child: Text('Ketua'),
                        ),
                        const DropdownMenuItem(
                          value: 'bendahara',
                          child: Text('Bendahara'),
                        ),
                        const DropdownMenuItem(
                          value: 'sekretaris',
                          child: Text('Sekretaris'),
                        ),
                        const DropdownMenuItem(
                          value: 'viewer',
                          child: Text('Viewer'),
                        ),
                      ],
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
                  emailController.text,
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
      final normalizedEmail = email.trim().toLowerCase();
      final trimmedName = name.trim();
      final existingUsers = await _userRepository.getUsers();
      if (existingUsers.any((u) => u.email.toLowerCase() == normalizedEmail)) {
        _showMessage('Email sudah terdaftar');
        return;
      }
      if (existingUsers.any(
        (u) => (u.username ?? '').toLowerCase() == normalizedUsername,
      )) {
        _showMessage('Username sudah terdaftar');
        return;
      }

      final result = await _adminUserService().createUser(
        email: normalizedEmail,
        password: password,
        fullName: trimmedName,
        username: normalizedUsername,
        role: role,
      );
      final created = result.isSuccess && result.userId != null;

      // The server refusing (duplicate account, no permission) is final.
      // Queueing it offline would only fail again on every sync.
      if (!created && !result.isDeferred) {
        _showMessage('Gagal menambah pengguna: ${result.message}');
        return;
      }

      // Offline accounts get a temporary local id until they are uploaded.
      final userId = created ? result.userId! : const Uuid().v4();

      // 1. Save credentials securely (so they can login offline).
      // markAsLastLoggedIn: false -- this account belongs to someone else. The
      // admin doing the provisioning must stay the current user on this device.
      await _authLocalDatasource.saveCredentials(
        email: normalizedEmail,
        password: password,
        role: role,
        userId: userId,
        metadata: {'full_name': trimmedName, 'username': normalizedUsername},
        username: normalizedUsername,
        markAsLastLoggedIn: false,
      );
      if (!created) {
        await _authLocalDatasource.savePendingUserPassword(userId, password);
      }

      // 2. Save user profile to local database
      await _userRepository.addUser(
        UserEntity(
          remoteId: userId,
          email: normalizedEmail,
          username: normalizedUsername,
          fullName: trimmedName,
          role: role,
          syncStatus: created
              ? domain_status.SyncStatus.synced.index
              : domain_status.SyncStatus.pendingCreate.index,
        ),
      );

      _showMessage(
        created
            ? 'Pengguna berhasil ditambahkan dan disinkronkan'
            : 'Pengguna disimpan di perangkat. Akan dibuat di server saat '
                  'sinkronisasi.',
      );
    } catch (e) {
      _showMessage('Gagal menambah pengguna: $e');
    }
  }

  Widget _buildUserTile(UserEntity user) {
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
      trailing: PopupMenuButton<String>(
        onSelected: (value) {
          if (value == 'edit') {
            _showRoleDialog(user);
          } else if (value == 'delete') {
            _confirmDeleteUser(user);
          }
        },
        itemBuilder: (BuildContext context) {
          final isCallerAdmin = _isCallerAdmin();
          final isTargetAdmin = user.role == 'admin';
          if (!isCallerAdmin && isTargetAdmin) {
            return [
              const PopupMenuItem(
                enabled: false,
                child: Row(
                  children: [
                    Icon(Icons.lock_outline, color: Colors.grey),
                    SizedBox(width: 8),
                    Text(
                      'Akun Admin (Terkunci)',
                      style: TextStyle(color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ];
          }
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
    final isCallerAdmin = _isCallerAdmin();
    if (!isCallerAdmin && user.role == 'admin') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hanya Admin yang dapat menghapus akun Admin'),
        ),
      );
      return;
    }

    if (_isSelf(user)) {
      _showMessage('Anda tidak dapat menghapus akun Anda sendiri');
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
    final isCallerAdmin = _isCallerAdmin();
    if (!isCallerAdmin && user.role == 'admin') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hanya Admin yang dapat mengedit profil Admin'),
        ),
      );
      return;
    }

    final isSelf = _isSelf(user);
    final nameController = TextEditingController(text: user.fullName);
    final usernameController = TextEditingController(text: user.username);
    final emailController = TextEditingController(text: user.email);
    final passwordController = TextEditingController();
    String selectedRole = user.role;
    bool obscurePassword = true;
    final formKey = GlobalKey<FormState>();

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
                            ? 'Role akun sendiri tidak dapat diubah'
                            : null,
                      ),
                      items: [
                        if (isCallerAdmin)
                          const DropdownMenuItem(
                            value: 'admin',
                            child: Text('Admin'),
                          ),
                        const DropdownMenuItem(
                          value: 'ketua',
                          child: Text('Ketua'),
                        ),
                        const DropdownMenuItem(
                          value: 'bendahara',
                          child: Text('Bendahara'),
                        ),
                        const DropdownMenuItem(
                          value: 'sekretaris',
                          child: Text('Sekretaris'),
                        ),
                        const DropdownMenuItem(
                          value: 'viewer',
                          child: Text('Viewer'),
                        ),
                      ],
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
                  emailController.text,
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

  Future<void> _updateUserFull(
    UserEntity user,
    String name,
    String username,
    String email,
    String role,
    String password,
  ) async {
    try {
      final normalizedEmail = email.trim().toLowerCase();
      final normalizedUsername = username.trim().toLowerCase();
      final trimmedName = name.trim();
      final newPassword = password.isNotEmpty ? password : null;

      final others = (await _userRepository.getUsers()).where(
        (u) => u.id != user.id,
      );
      if (others.any((u) => u.email.toLowerCase() == normalizedEmail)) {
        _showMessage('Email sudah digunakan user lain');
        return;
      }
      if (others.any(
        (u) => (u.username ?? '').toLowerCase() == normalizedUsername,
      )) {
        _showMessage('Username sudah digunakan user lain');
        return;
      }

      final localId = user.remoteId ?? 'local_${user.id}';
      final neverUploaded =
          user.syncStatus == domain_status.SyncStatus.pendingCreate.index;

      AdminUserResult? result;
      if (neverUploaded) {
        // Not on the server yet: this is still a "create", which needs the
        // initial password.
        final initialPassword =
            newPassword ??
            await _authLocalDatasource.getPendingUserPassword(localId);
        if (initialPassword != null) {
          result = await _adminUserService().createUser(
            email: normalizedEmail,
            password: initialPassword,
            fullName: trimmedName,
            username: normalizedUsername,
            role: role,
          );
        }
      } else if (user.remoteId != null) {
        result = await _adminUserService().updateUser(
          userId: user.remoteId!,
          email: normalizedEmail,
          fullName: trimmedName,
          username: normalizedUsername,
          role: role,
          password: newPassword,
        );
      }

      if (result != null && !result.isSuccess && !result.isDeferred) {
        _showMessage('Gagal update user online: ${result.message}');
        return;
      }
      final synced = result?.isSuccess ?? false;
      final remoteId = synced && neverUploaded
          ? result!.userId ?? localId
          : localId;

      // 2. Always update local credential store so offline auth matches updated values
      await _authLocalDatasource.updateProfile(
        currentEmail: user.email,
        newEmail: normalizedEmail,
        newUsername: normalizedUsername,
        newFullName: trimmedName,
        newPassword: newPassword,
        role: role,
        userId: remoteId,
      );

      // Queued changes keep the password so the next sync can apply it.
      if (!synced && newPassword != null) {
        await _authLocalDatasource.savePendingUserPassword(
          localId,
          newPassword,
        );
      } else if (synced) {
        await _authLocalDatasource.deletePendingUserPassword(localId);
      }

      // 3. Update local SQLite DB
      await _userRepository.updateUser(
        UserEntity(
          id: user.id,
          remoteId: remoteId == 'local_${user.id}' ? null : remoteId,
          email: normalizedEmail,
          username: normalizedUsername,
          fullName: trimmedName,
          role: role,
          syncStatus: synced
              ? domain_status.SyncStatus.synced.index
              : domain_status.SyncStatus.pendingUpdate.index,
        ),
      );

      _showMessage(
        synced
            ? 'User berhasil diperbarui'
            : 'Perubahan disimpan dan akan dikirim saat sinkronisasi',
      );
    } catch (e) {
      final errorMsg = e.toString().replaceFirst('Exception: ', '');
      _showMessage('Gagal update user: $errorMsg');
    }
  }
}

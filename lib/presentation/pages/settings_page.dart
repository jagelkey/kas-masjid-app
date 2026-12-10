import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:masjid_app/core/utils/web_image.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/update_widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Pengaturan')),
      body: BlocListener<SyncCubit, SyncState>(
        listener: (context, state) {
          if (state.isSuccess && !state.isSyncing && state.userInitiated) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Sinkronisasi berhasil')),
            );
          } else if (!state.isSuccess && state.errorMessages.isNotEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Sinkronisasi gagal: ${state.errorMessages.first}',
                ),
                backgroundColor: AppColors.danger,
              ),
            );
          }
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: [
            _buildUserProfileSection(context),
            const SizedBox(height: 12),
            _buildProfileSection(context),
            const SizedBox(height: 24),
            const AppSectionTitle(title: 'Sinkronisasi'),
            const SizedBox(height: 10),
            BlocBuilder<SyncCubit, SyncState>(
              builder: (context, state) {
                return AppActionTile(
                  icon: Icons.sync_rounded,
                  title: 'Sinkronisasi Data',
                  subtitle: state.isSyncing
                      ? 'Sedang menyinkronkan...'
                      : 'Kirim dan tarik perubahan terbaru',
                  trailing: state.isSyncing
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.chevron_right_rounded),
                  onTap: state.isSyncing
                      ? null
                      : () => context.read<SyncCubit>().forceSync(),
                );
              },
            ),
            const SizedBox(height: 10),
            AppActionTile(
              icon: Icons.cloud_queue_rounded,
              title: 'Sync Center',
              subtitle: 'Status antrean offline perangkat ini',
              accentColor: AppColors.teal,
              onTap: () => context.go('/settings/sync'),
            ),
            const SizedBox(height: 24),
            BlocBuilder<AuthBloc, AuthState>(
              builder: (context, authState) {
                var isAdmin = false;
                if (authState is Authenticated) {
                  isAdmin = authState.role.canManageSettings;
                } else if (authState is AuthOffline) {
                  isAdmin = authState.role.canManageSettings;
                }

                if (!isAdmin) return const SizedBox.shrink();

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const AppSectionTitle(title: 'Admin'),
                    const SizedBox(height: 10),
                    AppActionTile(
                      icon: Icons.group_rounded,
                      title: 'Daftar Pengguna',
                      subtitle: 'Kelola akses dan role pengguna',
                      accentColor: AppColors.gold,
                      onTap: () => context.go('/settings/users'),
                    ),
                    const SizedBox(height: 10),
                    AppActionTile(
                      icon: Icons.manage_history_rounded,
                      title: 'Audit Logs',
                      subtitle: 'Riwayat aktivitas pengguna',
                      accentColor: AppColors.teal,
                      onTap: () => context.go('/settings/audit-logs'),
                    ),
                    const SizedBox(height: 24),
                  ],
                );
              },
            ),
            const AppSectionTitle(title: 'Aplikasi'),
            const SizedBox(height: 10),
            const UpdateCard(),
            const SizedBox(height: 24),
            AppActionTile(
              icon: Icons.logout_rounded,
              title: 'Logout',
              subtitle: 'Keluar dari sesi pengguna saat ini',
              accentColor: AppColors.danger,
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () async {
                // Navigating on a fixed delay was a guess: too short and the
                // user lands on /login while signOut() is still in flight, too
                // long and they stare at Settings for nothing. _onLogoutRequested
                // awaits signOut() + clearCredentials() and then emits
                // Unauthenticated outside its try/catch, so that state is the
                // completion signal -- wait for it instead.
                final authBloc = context.read<AuthBloc>();
                final router = GoRouter.of(context);
                authBloc.add(LogoutRequested());
                // Bounded only so a signOut() stalled on a dead connection
                // cannot strand the user on this page with no feedback; the
                // state above is the real mechanism, not this timeout.
                await authBloc.stream
                    .firstWhere((s) => s is Unauthenticated)
                    .timeout(
                      const Duration(seconds: 10),
                      onTimeout: () => Unauthenticated(),
                    );
                router.go('/login');
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUserProfileSection(BuildContext context) {
    return BlocBuilder<AuthBloc, AuthState>(
      builder: (context, state) {
        var name = '';
        var email = '';
        var role = '';

        if (state is Authenticated) {
          name = state.user.userMetadata?['full_name'] ?? 'User';
          email = state.user.email ?? '';
          role = state.role.name.toUpperCase();
        } else if (state is AuthOffline) {
          name = state.user.metadata['full_name'] ?? 'User';
          email = state.user.email;
          role = state.role.name.toUpperCase();
        } else {
          return const SizedBox.shrink();
        }

        return _ProfilePanel(
          leading: CircleAvatar(
            radius: 24,
            backgroundColor: AppColors.primarySoft,
            foregroundColor: AppColors.primary,
            child: Text(
              name.isNotEmpty ? name[0].toUpperCase() : 'U',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          title: name,
          subtitle: email,
          pill: AppStatusPill(
            label: role,
            icon: Icons.verified_user_outlined,
            color: AppColors.primary,
          ),
          onEdit: () => context.go('/settings/edit-profile'),
        );
      },
    );
  }

  Widget _buildProfileSection(BuildContext context) {
    return BlocListener<ProfileBloc, ProfileState>(
      // The edit dialog closes as soon as it dispatches; a failed save used
      // to vanish without a word.
      listenWhen: (_, state) => state is ProfileOperationFailure,
      listener: (context, state) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Gagal menyimpan profil masjid: '
              '${(state as ProfileOperationFailure).operationMessage}',
            ),
            backgroundColor: AppColors.danger,
          ),
        );
      },
      child: _buildProfilePanel(context),
    );
  }

  Widget _buildProfilePanel(BuildContext context) {
    return BlocBuilder<ProfileBloc, ProfileState>(
      builder: (context, state) {
        if (state is! ProfileLoaded) {
          return const Center(child: CircularProgressIndicator());
        }

        return BlocBuilder<AuthBloc, AuthState>(
          builder: (context, authState) {
            var canEdit = false;
            if (authState is Authenticated) {
              canEdit = authState.role.canManageSettings;
            } else if (authState is AuthOffline) {
              canEdit = authState.role.canManageSettings;
            }

            return _ProfilePanel(
              leading: _buildLogo(state.profile),
              title: state.profile.name,
              subtitle: state.profile.address ?? '-',
              pill: const AppStatusPill(
                label: 'MASJID',
                icon: Icons.mosque_rounded,
                color: AppColors.teal,
              ),
              onEdit: canEdit
                  ? () => _showEditProfileDialog(context, state.profile)
                  : null,
            );
          },
        );
      },
    );
  }

  Widget _buildLogo(MosqueProfile profile, {double radius = 24}) {
    final webLogo = profile.logoPath == null
        ? null
        : decodeImageDataUrl(profile.logoPath!);
    if (webLogo != null) {
      return CircleAvatar(
        radius: radius,
        backgroundImage: MemoryImage(webLogo.bytes),
      );
    }
    if (!kIsWeb &&
        profile.logoPath != null &&
        File(profile.logoPath!).existsSync()) {
      return CircleAvatar(
        radius: radius,
        backgroundImage: FileImage(File(profile.logoPath!)),
      );
    }
    if (profile.logoUrl != null) {
      return CircleAvatar(
        radius: radius,
        backgroundImage: NetworkImage(profile.logoUrl!),
      );
    }
    return CircleAvatar(
      radius: radius,
      backgroundColor: AppColors.primarySoft,
      foregroundColor: AppColors.primary,
      child: Icon(Icons.mosque_rounded),
    );
  }

  /// Copies the picked image into app storage: the picker's cache file can
  /// be deleted by the OS before the next sync uploads it.
  Future<String?> _pickLogo(BuildContext context) async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 512,
      );
      if (picked == null) return null;
      // Web has no app documents directory (path_provider throws) and the
      // picker's blob: URL dies on reload: keep the image itself instead.
      if (kIsWeb) {
        return imageDataUrl(
          await picked.readAsBytes(),
          mimeType: picked.mimeType,
          prefix: 'logo',
        );
      }
      final dir = await getApplicationDocumentsDirectory();
      final target = File(
        p.join(
          dir.path,
          'mosque_logo',
          'logo_${DateTime.now().millisecondsSinceEpoch}'
              '${p.extension(picked.path).isEmpty ? '.jpg' : p.extension(picked.path)}',
        ),
      );
      await target.parent.create(recursive: true);
      await File(picked.path).copy(target.path);
      return target.path;
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal memilih logo: $e')));
      }
      return null;
    }
  }

  void _showEditProfileDialog(
    BuildContext context,
    MosqueProfile currentProfile,
  ) {
    final nameController = TextEditingController(text: currentProfile.name);
    final addressController = TextEditingController(
      text: currentProfile.address,
    );
    final formKey = GlobalKey<FormState>();
    String? pickedLogoPath;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Edit Profil Masjid'),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildLogo(
                    MosqueProfile(
                      name: currentProfile.name,
                      logoPath: pickedLogoPath ?? currentProfile.logoPath,
                      logoUrl: currentProfile.logoUrl,
                    ),
                    radius: 36,
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final path = await _pickLogo(ctx);
                      if (path != null) {
                        setDialogState(() => pickedLogoPath = path);
                      }
                    },
                    icon: const Icon(Icons.image_outlined),
                    label: Text(
                      pickedLogoPath == null &&
                              currentProfile.logoPath == null &&
                              currentProfile.logoUrl == null
                          ? 'Pilih Logo'
                          : 'Ganti Logo',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: nameController,
                    decoration: const InputDecoration(labelText: 'Nama Masjid'),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Nama masjid wajib diisi';
                      }
                      if (value.trim().length < 3) {
                        return 'Nama minimal 3 karakter';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: addressController,
                    decoration: const InputDecoration(labelText: 'Alamat'),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Alamat wajib diisi';
                      }
                      return null;
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () {
                if (!formKey.currentState!.validate()) return;
                // Take id/logo from the profile as it is NOW, not when the
                // dialog opened: a sync may have pulled the real profile (with
                // its logo) meanwhile.
                final latestState = context.read<ProfileBloc>().state;
                final latest = latestState is ProfileLoaded
                    ? latestState.profile
                    : currentProfile;
                final newProfile = MosqueProfile(
                  id: latest.id,
                  name: nameController.text.trim(),
                  address: addressController.text.trim(),
                  // A newly picked local file is uploaded to the `logos`
                  // bucket by the next sync, which then stores its URL.
                  logoPath: pickedLogoPath ?? latest.logoPath,
                  logoUrl: pickedLogoPath == null ? latest.logoUrl : null,
                );
                context.read<ProfileBloc>().add(SaveProfile(newProfile));
                Navigator.pop(ctx);
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfilePanel extends StatelessWidget {
  final Widget leading;
  final String title;
  final String subtitle;
  final Widget pill;
  final VoidCallback? onEdit;

  const _ProfilePanel({
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.pill,
    this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: AppColors.muted),
                ),
                const SizedBox(height: 10),
                pill,
              ],
            ),
          ),
          if (onEdit != null) ...[
            const SizedBox(width: 10),
            IconButton(
              icon: const Icon(Icons.edit_rounded),
              tooltip: 'Edit',
              onPressed: onEdit,
            ),
          ],
        ],
      ),
    );
  }
}

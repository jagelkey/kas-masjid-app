import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:masjid_app/core/services/pending_changes.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/web_image.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/pending_changes_builder.dart';
import 'package:masjid_app/presentation/widgets/update_widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocListener<ProfileBloc, ProfileState>(
      // The form closes as soon as it dispatches; a failed save used to vanish
      // without a word.
      listenWhen: (_, state) => state is ProfileOperationFailure,
      listener: (context, state) => showAppMessage(
        context,
        'Gagal menyimpan profil masjid: '
        '${(state as ProfileOperationFailure).operationMessage}',
        error: true,
      ),
      child: AppPage(
        title: 'Pengaturan',
        subtitle: 'Akun, masjid, dan aplikasi',
        maxWidth: 1040,
        slivers: (context, width) => [
          sliverBox(
            BlocBuilder<AuthBloc, AuthState>(
              buildWhen: isSettledAuthState,
              builder: (context, state) {
                final session = sessionOf(state);
                final canManage = session?.role.canManageSettings ?? false;
                return AppColumns(
                  width: width,
                  gap: width < 640 ? 14 : 24,
                  leftFlex: 8,
                  rightFlex: 7,
                  left: [
                    if (session != null) _AccountCard(session),
                    _mosqueGroup(context, canManage),
                  ],
                  right: [
                    _group('Data', [
                      BlocBuilder<SyncCubit, SyncState>(
                        builder: (context, sync) => PendingChangesBuilder(
                          builder: (context, count) => AppActionTile(
                            icon: Icons.sync_rounded,
                            tone: count > 0 ? AppTone.warning : AppTone.ok,
                            title: 'Sinkronisasi',
                            subtitle: sync.isSyncing
                                ? 'Sedang menyinkronkan...'
                                : count > 0
                                ? '$count perubahan belum terkirim'
                                : 'Semua perubahan sudah terkirim',
                            onTap: () => context.go('/settings/sync'),
                          ),
                        ),
                      ),
                    ]),
                    _group('Aplikasi', const [UpdateCard()]),
                    OutlinedButton.icon(
                      onPressed: () => _logout(context),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.danger,
                      ),
                      icon: const Icon(Icons.logout_rounded, size: 20),
                      label: const Text('Keluar dari akun'),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _group(String title, List<Widget> tiles) => AppStack(
    gap: 0,
    children: [
      AppSectionTitle(title: title),
      ...tiles,
    ],
  );

  Widget _mosqueGroup(BuildContext context, bool canManage) =>
      _group('Masjid', [
        BlocBuilder<ProfileBloc, ProfileState>(
          builder: (context, state) {
            final profile = state is ProfileLoaded ? state.profile : null;
            final address = profile?.address?.trim() ?? '';
            return AppActionTile(
              icon: Icons.mosque_outlined,
              leading: profile == null ? null : MosqueLogo(profile),
              title: profile?.name ?? 'Memuat profil masjid...',
              subtitle: address.isEmpty ? null : address,
              last: !canManage,
              onTap: canManage && profile != null
                  ? () => _editMosque(context, profile)
                  : null,
            );
          },
        ),
        if (canManage) ...[
          AppActionTile(
            icon: Icons.group_outlined,
            title: 'Pengguna',
            subtitle: 'Akun dan peran pengurus',
            first: false,
            last: false,
            onTap: () => context.go('/settings/users'),
          ),
          AppActionTile(
            icon: Icons.history_rounded,
            title: 'Log aktivitas',
            subtitle: 'Siapa mengubah apa, dan kapan',
            first: false,
            onTap: () => context.go('/settings/audit-logs'),
          ),
        ],
      ]);

  Future<void> _editMosque(BuildContext context, MosqueProfile profile) async {
    final bloc = context.read<ProfileBloc>();
    final form = GlobalKey<_MosqueFormState>();
    final result = await showAppOverlay<_MosqueFormResult>(
      context,
      title: 'Profil masjid',
      body: (_) => _MosqueForm(key: form, profile: profile),
      footer: (overlay) => AppOverlayActions(
        secondary: OutlinedButton(
          onPressed: () => Navigator.of(overlay).pop(),
          child: const Text('Batal'),
        ),
        primary: FilledButton(
          onPressed: () {
            final result = form.currentState!.validated();
            if (result != null) Navigator.of(overlay).pop(result);
          },
          child: const Text('Simpan'),
        ),
      ),
    );
    if (result == null) return;
    // Take id/logo from the profile as it is NOW, not when the form opened: a
    // sync may have pulled the real profile (with its logo) meanwhile.
    final state = bloc.state;
    final latest = state is ProfileLoaded ? state.profile : profile;
    bloc.add(
      SaveProfile(
        MosqueProfile(
          id: latest.id,
          name: result.name,
          address: result.address,
          // A newly picked local file is uploaded to the `logos` bucket by the
          // next sync, which then stores its URL.
          logoPath: result.logoPath ?? latest.logoPath,
          logoUrl: result.logoPath == null ? latest.logoUrl : null,
        ),
      ),
    );
  }

  Future<void> _logout(BuildContext context) async {
    final authBloc = context.read<AuthBloc>();
    final sync = context.read<SyncCubit>();
    final router = GoRouter.of(context);
    var pending = 0;
    try {
      pending = await watchPendingChanges().first;
    } catch (_) {
      // Not knowing the count must not keep anyone signed in.
    }
    if (!context.mounted) return;

    final choice = await showAppOverlay<_LogoutChoice>(
      context,
      title: 'Keluar dari akun?',
      maxWidth: 460,
      body: (_) => Text(
        pending > 0
            ? '$pending perubahan belum terkirim ke server. Data tetap '
                  'tersimpan di perangkat ini, tetapi pengurus lain belum bisa '
                  'melihatnya.'
            : 'Anda perlu masuk lagi untuk membuka data masjid. Data di '
                  'perangkat ini tidak dihapus.',
        style: AppFonts.body(16, height: 1.5),
      ),
      footer: (overlay) {
        void close(_LogoutChoice choice) => Navigator.of(overlay).pop(choice);
        return pending > 0
            ? AppOverlayActions(
                secondary: OutlinedButton(
                  onPressed: () => close(_LogoutChoice.leave),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.danger,
                  ),
                  child: const Text('Tetap keluar'),
                ),
                primary: FilledButton(
                  onPressed: () => close(_LogoutChoice.sync),
                  child: const Text('Sinkronkan'),
                ),
              )
            : AppOverlayActions(
                secondary: OutlinedButton(
                  onPressed: () => Navigator.of(overlay).pop(),
                  child: const Text('Batal'),
                ),
                primary: FilledButton(
                  onPressed: () => close(_LogoutChoice.leave),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.danger,
                  ),
                  child: const Text('Keluar'),
                ),
              );
      },
    );
    if (choice == _LogoutChoice.sync) {
      router.go('/settings/sync');
      await sync.forceSync();
      return;
    }
    if (choice != _LogoutChoice.leave) return;

    // _onLogoutRequested awaits signOut() + clearCredentials() and then emits
    // Unauthenticated outside its try/catch, so that state is the completion
    // signal. Subscribe before dispatching so it cannot be missed.
    final signedOut = authBloc.stream
        .firstWhere((s) => s is Unauthenticated)
        // Bounded only so a signOut() stalled on a dead connection cannot
        // strand the user on this page with no feedback.
        .timeout(
          const Duration(seconds: 10),
          onTimeout: () => Unauthenticated(),
        );
    authBloc.add(LogoutRequested());
    await signedOut;
    router.go('/login');
  }
}

enum _LogoutChoice { leave, sync }

class _AccountCard extends StatelessWidget {
  const _AccountCard(this.session);

  final SessionInfo session;

  @override
  Widget build(BuildContext context) => AppCardRow(
    first: true,
    last: true,
    padding: const EdgeInsets.all(16),
    onTap: () => context.go('/settings/edit-profile'),
    child: Row(
      children: [
        AppAvatar(session.name, size: 52),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppRowText(
                session.name,
                titleSize: 17,
                titleWeight: FontWeight.w700,
                subtitle: session.email,
                subtitleLines: 1,
              ),
              const SizedBox(height: 6),
              AppBadge(
                roleLabel(session.role.name),
                icon: Icons.verified_user_outlined,
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
      ],
    ),
  );
}

/// The mosque's logo from wherever it is available, else an icon.
class MosqueLogo extends StatelessWidget {
  const MosqueLogo(this.profile, {super.key, this.size = 40});

  final MosqueProfile profile;
  final double size;

  ImageProvider? get _image {
    final path = profile.logoPath;
    if (path != null) {
      final web = decodeImageDataUrl(path);
      if (web != null) return MemoryImage(web.bytes);
      if (!kIsWeb && File(path).existsSync()) return FileImage(File(path));
    }
    final url = profile.logoUrl;
    return url == null ? null : NetworkImage(url);
  }

  @override
  Widget build(BuildContext context) {
    final fallback = AppIconTile(Icons.mosque_outlined, size: size);
    final image = _image;
    if (image == null) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size > 60 ? 16 : AppRadii.md),
      child: Image(
        image: image,
        width: size,
        height: size,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

typedef _MosqueFormResult = ({String name, String address, String? logoPath});

class _MosqueForm extends StatefulWidget {
  const _MosqueForm({super.key, required this.profile});

  final MosqueProfile profile;

  @override
  State<_MosqueForm> createState() => _MosqueFormState();
}

class _MosqueFormState extends State<_MosqueForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.profile.name);
  late final _address = TextEditingController(text: widget.profile.address);
  String? _logoPath;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  _MosqueFormResult? validated() => !validateForm(_formKey)
      ? null
      : (
          name: _name.text.trim(),
          address: _address.text.trim(),
          logoPath: _logoPath,
        );

  /// Copies the picked image into app storage: the picker's cache file can
  /// be deleted by the OS before the next sync uploads it.
  Future<String?> _pickLogo() async {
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
      if (mounted) {
        showAppMessage(context, 'Gagal memilih logo: $e', error: true);
      }
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final hasLogo =
        _logoPath != null ||
        profile.logoPath != null ||
        profile.logoUrl != null;
    return Form(
      key: _formKey,
      child: AppStack(
        gap: 18,
        children: [
          Row(
            children: [
              MosqueLogo(
                MosqueProfile(
                  name: profile.name,
                  logoPath: _logoPath ?? profile.logoPath,
                  logoUrl: profile.logoUrl,
                ),
                size: 80,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final path = await _pickLogo();
                        if (path != null && mounted) {
                          setState(() => _logoPath = path);
                        }
                      },
                      icon: const Icon(Icons.image_outlined, size: 20),
                      label: Text(hasLogo ? 'Ganti logo' : 'Pilih logo'),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Tampil di kepala laporan PDF',
                      style: AppFonts.body(14, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          AppTextField(
            label: 'Nama masjid',
            controller: _name,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            validator: (value) {
              final name = (value ?? '').trim();
              if (name.isEmpty) return 'Nama masjid wajib diisi';
              if (name.length < 3) return 'Nama minimal 3 karakter';
              return null;
            },
          ),
          AppTextField(
            label: 'Alamat',
            controller: _address,
            maxLines: 2,
            textCapitalization: TextCapitalization.words,
            validator: (value) =>
                (value ?? '').trim().isEmpty ? 'Alamat wajib diisi' : null,
          ),
        ],
      ),
    );
  }
}

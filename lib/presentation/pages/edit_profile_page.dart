import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/domain/repositories/user_repository.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

class EditProfilePage extends StatefulWidget {
  const EditProfilePage({super.key});

  @override
  State<EditProfilePage> createState() => _EditProfilePageState();
}

class _EditProfilePageState extends State<EditProfilePage> {
  final _formKey = GlobalKey<FormState>();
  final _fullNameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _isLoading = false;
  // Email and password live in Supabase Auth and can only be changed online
  // (AuthBloc rejects them in AuthOffline); lock those fields while offline.
  bool _isOffline = false;
  bool _canChangeEmail = false;
  String? _userId;
  // The name and username the form was filled with.
  String _shownFullName = '';
  String _shownUsername = '';

  @override
  void initState() {
    super.initState();
    // Load data after first frame to access context safely
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadUserData();
    });
  }

  void _loadUserData() {
    final state = context.read<AuthBloc>().state;
    if (state is Authenticated) {
      _canChangeEmail = state.role.canChangeOwnEmail;
      _userId = state.user.id;
      _show(
        state.user.userMetadata?['full_name'],
        state.user.userMetadata?['username'],
      );
      _emailController.text = state.user.email ?? '';
    } else if (state is AuthOffline) {
      _canChangeEmail = state.role.canChangeOwnEmail;
      _userId = state.user.id;
      _show(state.user.metadata['full_name'], state.user.metadata['username']);
      _emailController.text = state.user.email;
      setState(() => _isOffline = true);
    }
    _loadSyncedProfile();
  }

  void _show(Object? fullName, Object? username) {
    _fullNameController.text = _shownFullName = '${fullName ?? ''}';
    _usernameController.text = _shownUsername = '${username ?? ''}';
  }

  /// The users table follows the server on every sync; the session's metadata
  /// can be behind after an admin renamed this account.
  Future<void> _loadSyncedProfile() async {
    final id = _userId;
    if (id == null || !GetIt.I.isRegistered<UserRepository>()) return;
    final user = await GetIt.I<UserRepository>().getUserByRemoteId(id);
    if (!mounted || user == null) return;
    final fullName = user.fullName ?? '';
    final username = user.username ?? '';
    _show(
      fullName.isEmpty ? _shownFullName : fullName,
      username.isEmpty ? _shownUsername : username,
    );
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (validateForm(_formKey)) {
      final password = _passwordController.text.trim();
      final confirmPassword = _confirmPasswordController.text.trim();
      final email = _emailController.text.trim().toLowerCase();
      final username = _usernameController.text.trim().toLowerCase();
      final fullName = _fullNameController.text.trim();

      // Check if anything actually changed
      final state = context.read<AuthBloc>().state;
      String? currentEmail;

      if (state is Authenticated) {
        currentEmail = state.user.email?.toLowerCase();
      } else if (state is AuthOffline) {
        currentEmail = state.user.email.toLowerCase();
      }

      final bool hasChanges =
          email != currentEmail ||
          username != _shownUsername.toLowerCase() ||
          fullName != _shownFullName ||
          password.isNotEmpty;

      if (!hasChanges) {
        showAppMessage(context, 'Tidak ada perubahan untuk disimpan');
        return;
      }

      // Validate password match
      if (password.isNotEmpty && password != confirmPassword) {
        showAppMessage(context, 'Kata sandi baru tidak sama');
        return;
      }

      // Validate password strength
      if (password.isNotEmpty && password.length < 6) {
        showAppMessage(context, 'Kata sandi minimal 6 karakter');
        return;
      }

      // Validate email format
      if (!email.contains('@') || !email.contains('.')) {
        showAppMessage(context, 'Format email tidak valid');
        return;
      }

      // Validate username length
      if (username.length < 3) {
        showAppMessage(context, 'Username minimal 3 karakter');
        return;
      }

      // Validate username (no spaces, alphanumeric only)
      if (username.contains(' ')) {
        showAppMessage(context, 'Username tidak boleh mengandung spasi');
        return;
      }

      if (!RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(username)) {
        showAppMessage(
          context,
          'Username hanya boleh huruf, angka, dan garis bawah',
        );
        return;
      }

      // Validate full name
      if (fullName.isEmpty) {
        showAppMessage(context, 'Nama lengkap tidak boleh kosong');
        return;
      }

      final bloc = context.read<AuthBloc>();
      final confirmed = await showAppConfirm(
        context,
        title: 'Konfirmasi perubahan',
        message: 'Apakah Anda yakin ingin menyimpan perubahan ini?',
        confirmLabel: 'Simpan',
        danger: false,
        item: AppStack(
          gap: 12,
          children: [
            Column(
              children: [
                AppKeyValue('Nama', fullName),
                AppKeyValue('Username', username),
                AppKeyValue('Email', email, last: true),
              ],
            ),
            if (password.isNotEmpty)
              const AppStatusBanner(
                icon: Icons.lock_outline_rounded,
                tone: AppBannerTone.warning,
                title: 'Kata sandi akan diubah',
              ),
          ],
        ),
      );
      if (!confirmed) return;
      bloc.add(
        UpdateProfileRequested(
          fullName: fullName,
          username: username,
          email: email,
          password: password.isNotEmpty ? password : null,
          previousFullName: _shownFullName,
          previousUsername: _shownUsername,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<AuthBloc, AuthState>(
      listener: (context, state) {
        setState(() => _isLoading = state is AuthLoading);
        if (state is AuthSuccess) {
          showAppMessage(context, state.message);
          AppPage.goBack(context, '/settings');
        } else if (state is AuthError) {
          showAppMessage(context, state.message, error: true);
          if (state is AuthProfileConflict) _loadSyncedProfile();
        }
      },
      child: Form(
        key: _formKey,
        child: AppPage(
          title: 'Profil saya',
          backTo: '/settings',
          maxWidth: 1040,
          bottomBar: AppFormBar(
            label: 'Simpan perubahan',
            busy: _isLoading,
            onPressed: _submit,
            onCancel: () => AppPage.goBack(context, '/settings'),
          ),
          slivers: (context, width) => [
            sliverBox(
              AppColumns(
                width: width,
                gap: width < 640 ? 16 : 20,
                left: [_accountCard()],
                right: [_passwordCard()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _accountCard() => AppCard(
    child: AppStack(
      gap: 18,
      children: [
        Semantics(
          header: true,
          child: Text('Data akun', style: AppFonts.heading(17)),
        ),
        AppTextField(
          label: 'Nama lengkap',
          controller: _fullNameController,
          icon: Icons.person_outline_rounded,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          validator: (value) =>
              value == null || value.trim().isEmpty ? 'Wajib diisi' : null,
        ),
        AppTextField(
          label: 'Username',
          controller: _usernameController,
          icon: Icons.alternate_email_rounded,
          help: 'Hanya huruf, angka, dan garis bawah',
          textInputAction: TextInputAction.next,
          validator: (value) {
            if (value == null || value.isEmpty) return 'Wajib diisi';
            if (value.contains(' ')) return 'Tidak boleh ada spasi';
            if (!RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(value)) {
              return 'Hanya huruf, angka, dan garis bawah';
            }
            if (value.length < 3) return 'Minimal 3 karakter';
            return null;
          },
        ),
        AppTextField(
          label: 'Email',
          controller: _emailController,
          enabled: !_isOffline && _canChangeEmail,
          icon: Icons.mail_outline_rounded,
          help: !_canChangeEmail
              ? 'Minta admin masjid untuk menggantinya'
              : _isOffline
              ? 'Ganti email perlu koneksi internet'
              : 'Juga untuk masuk',
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          validator: (value) {
            if (value == null || value.isEmpty) return 'Wajib diisi';
            // The old pattern capped the TLD at 4 letters (rejecting e.g.
            // .online) and refused "+" aliases.
            if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value.trim())) {
              return 'Format email tidak valid';
            }
            return null;
          },
        ),
      ],
    ),
  );

  Widget _passwordCard() => AppCard(
    child: AppStack(
      gap: 18,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text('Ganti kata sandi', style: AppFonts.heading(17)),
            ),
            const SizedBox(height: 2),
            Text(
              _isOffline
                  ? 'Perlu koneksi internet.'
                  : 'Kosongkan jika tidak ingin mengganti.',
              style: AppFonts.body(14, color: AppColors.muted),
            ),
          ],
        ),
        AppTextField(
          label: 'Kata sandi baru',
          controller: _passwordController,
          password: true,
          enabled: !_isOffline,
          icon: Icons.lock_outline_rounded,
          help: 'Minimal 6 karakter',
          textInputAction: TextInputAction.next,
          validator: (value) =>
              value != null && value.isNotEmpty && value.length < 6
              ? 'Kata sandi minimal 6 karakter'
              : null,
        ),
        AppTextField(
          label: 'Ulangi kata sandi baru',
          controller: _confirmPasswordController,
          password: true,
          enabled: !_isOffline,
          icon: Icons.lock_outline_rounded,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          validator: (value) {
            final password = _passwordController.text;
            if (password.isEmpty) return null;
            if (value == null || value.isEmpty) {
              return 'Ulangi kata sandi baru';
            }
            if (value.trim() != password.trim()) return 'Kata sandi tidak sama';
            return null;
          },
        ),
      ],
    ),
  );
}

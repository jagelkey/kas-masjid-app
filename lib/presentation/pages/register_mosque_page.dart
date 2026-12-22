import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/constants/env.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

class RegisterMosquePage extends StatefulWidget {
  const RegisterMosquePage({super.key});

  @override
  State<RegisterMosquePage> createState() => _RegisterMosquePageState();
}

class _RegisterMosquePageState extends State<RegisterMosquePage> {
  final _mosqueNameController = TextEditingController();
  final _mosqueAddressController = TextEditingController();
  final _nameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  // To track if we are in the process of saving profile after auth
  bool _isSavingProfile = false;

  // The real, unbypassable gate lives in the claim_first_admin() DB function
  // (it can only ever succeed once). This is just a UX nicety so a visitor
  // doesn't fill out the whole form only to be rejected at the end.
  bool _checkingEligibility = true;
  bool _registrationBlocked = false;

  @override
  void initState() {
    super.initState();
    _checkEligibility();
  }

  Future<void> _checkEligibility() async {
    if (!Env.hasValidConfig) {
      // Offline/local-only mode has no shared backend to protect against --
      // each device is its own isolated instance.
      if (mounted) setState(() => _checkingEligibility = false);
      return;
    }

    try {
      final alreadyClaimed = await Supabase.instance.client.rpc(
        'mosque_admin_exists',
      );
      if (mounted) {
        setState(() {
          _registrationBlocked = alreadyClaimed == true;
          _checkingEligibility = false;
        });
      }
    } catch (e) {
      // Fail open on network/RPC errors -- the actual security boundary is
      // claim_first_admin() at submit time, not this pre-check.
      if (mounted) setState(() => _checkingEligibility = false);
    }
  }

  @override
  void dispose() {
    _mosqueNameController.dispose();
    _mosqueAddressController.dispose();
    _nameController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _submit() {
    if (!validateForm(_formKey)) return;
    context.read<AuthBloc>().add(
      RegisterRequested(
        name: _nameController.text,
        username: _usernameController.text,
        email: _emailController.text,
        password: _passwordController.text,
        role: UserRole.admin,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingEligibility || _registrationBlocked) {
      return AppPage(
        title: 'Daftarkan masjid',
        backTo: '/login',
        maxWidth: 720,
        slivers: (context, width) => [
          sliverFill(
            _checkingEligibility
                ? const Center(child: CircularProgressIndicator())
                : AppEmptyState(
                    icon: Icons.mosque_outlined,
                    title: 'Masjid ini sudah punya admin',
                    message:
                        'Silakan masuk, atau minta admin masjid menambahkan '
                        'Anda sebagai pengguna.',
                    action: FilledButton(
                      onPressed: () => context.go('/login'),
                      child: const Text('Ke halaman masuk'),
                    ),
                  ),
          ),
        ],
      );
    }

    return MultiBlocListener(
      listeners: [
        BlocListener<AuthBloc, AuthState>(
          listener: (context, state) {
            if (state is Authenticated || state is AuthOffline) {
              // Auth success, now save mosque profile
              setState(() {
                _isSavingProfile = true;
              });
              context.read<ProfileBloc>().add(
                SaveProfile(
                  MosqueProfile(
                    name: _mosqueNameController.text,
                    address: _mosqueAddressController.text,
                  ),
                ),
              );
            } else if (state is AuthError) {
              showAppMessage(context, state.message, error: true);
            }
          },
        ),
        BlocListener<ProfileBloc, ProfileState>(
          listener: (context, state) {
            if (_isSavingProfile) {
              if (state is ProfileLoaded) {
                // Both Auth and Profile Save successful
                context.go('/');
              } else if (state is ProfileError) {
                showAppMessage(
                  context,
                  'Gagal menyimpan profil masjid: ${state.message}',
                  error: true,
                );
                // The account exists at this point; the profile can still be
                // filled in from Pengaturan.
                context.go('/');
              }
            }
          },
        ),
      ],
      child: Form(
        key: _formKey,
        child: AppPage(
          title: 'Daftarkan masjid',
          backTo: '/login',
          maxWidth: 720,
          bottomBar: BlocBuilder<AuthBloc, AuthState>(
            builder: (context, state) => AppFormBar(
              label: 'Daftarkan masjid',
              busyLabel: 'Mendaftarkan...',
              busy: state is AuthLoading || _isSavingProfile,
              onPressed: _submit,
            ),
          ),
          slivers: (context, width) => [
            sliverBox(_buildMosqueCard(), bottom: 16),
            sliverBox(_buildAdminCard(width)),
          ],
        ),
      ),
    );
  }

  Widget _buildMosqueCard() => AppCard(
    child: AppStack(
      children: [
        const _CardTitle(icon: Icons.mosque_outlined, title: 'Data masjid'),
        AppTextField(
          label: 'Nama masjid',
          controller: _mosqueNameController,
          hint: 'Contoh: Masjid Al-Ikhlas',
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          validator: (value) =>
              value!.isEmpty ? 'Nama masjid wajib diisi' : null,
        ),
        AppTextField(
          label: 'Alamat masjid',
          controller: _mosqueAddressController,
          hint: 'Jalan, kelurahan, kota',
          maxLines: 2,
          textCapitalization: TextCapitalization.words,
          validator: (value) =>
              value!.isEmpty ? 'Alamat masjid wajib diisi' : null,
        ),
      ],
    ),
  );

  Widget _buildAdminCard(double width) {
    final username = AppTextField(
      label: 'Username',
      controller: _usernameController,
      help: 'Minimal 3 karakter: huruf, angka, garis bawah',
      textInputAction: TextInputAction.next,
      validator: (value) {
        final username = value?.trim() ?? '';
        if (username.isEmpty) return 'Username wajib diisi';
        if (username.length < 3) {
          return 'Username minimal 3 karakter';
        }
        if (!RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(username)) {
          return 'Username hanya boleh huruf, angka, dan garis bawah';
        }
        return null;
      },
    );
    final email = AppTextField(
      label: 'Email',
      controller: _emailController,
      hint: 'nama@email.com',
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.email],
      validator: (value) {
        final email = value?.trim() ?? '';
        if (email.isEmpty) return 'Email wajib diisi';
        if (!RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$').hasMatch(email)) {
          return 'Format email tidak valid';
        }
        return null;
      },
    );
    return AppCard(
      child: AppStack(
        children: [
          const _CardTitle(
            icon: Icons.admin_panel_settings_outlined,
            title: 'Akun admin pertama',
            subtitle: 'Admin bisa menambah pengurus lain setelah ini.',
          ),
          AppTextField(
            label: 'Nama lengkap',
            controller: _nameController,
            icon: Icons.person_outline_rounded,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.name],
            validator: (value) =>
                value!.isEmpty ? 'Nama admin wajib diisi' : null,
          ),
          AppColumns(
            width: width,
            breakpoint: 560,
            gap: 16,
            left: [username],
            right: [email],
          ),
          AppTextField(
            label: 'Kata sandi',
            controller: _passwordController,
            icon: Icons.lock_outline_rounded,
            password: true,
            help: 'Minimal 6 karakter',
            autofillHints: const [AutofillHints.newPassword],
            validator: (value) {
              if (value == null || value.isEmpty) {
                return 'Kata sandi wajib diisi';
              }
              if (value.length < 6) {
                return 'Kata sandi minimal 6 karakter';
              }
              return null;
            },
          ),
        ],
      ),
    );
  }
}

class _CardTitle extends StatelessWidget {
  const _CardTitle({required this.icon, required this.title, this.subtitle});

  final IconData icon;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      AppIconTile(icon),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(title, style: AppFonts.heading(18)),
            ),
            if (subtitle != null)
              Text(subtitle!, style: AppFonts.body(14, color: AppColors.muted)),
          ],
        ),
      ),
    ],
  );
}

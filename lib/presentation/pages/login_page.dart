import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/domain/repositories/mosque_profile_repository.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;
import 'package:url_launcher/url_launcher.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  bool _isMosqueRegistered = false;

  @override
  void initState() {
    super.initState();
    _checkMosqueRegistration();
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _checkMosqueRegistration() async {
    try {
      final repository = GetIt.I<MosqueProfileRepository>();
      final profile = await repository.getProfile();
      if (profile != null && mounted) {
        setState(() {
          _isMosqueRegistered = true;
        });
        return;
      }
    } catch (e) {
      debugPrint('Error checking local mosque registration: $e');
    }

    try {
      final supabase = Supabase.instance.client;
      final response = await supabase
          .from('mosque_profiles')
          .select('id')
          .limit(1)
          .maybeSingle();

      if (response != null && mounted) {
        setState(() {
          _isMosqueRegistered = true;
        });
      }
    } catch (e) {
      debugPrint('Error checking remote mosque registration: $e');
    }
  }

  Future<void> _launchSocialMedia(String urlString) async {
    final url = Uri.parse(urlString);
    if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
      if (mounted) {
        showAppMessage(context, 'Tautan tidak bisa dibuka', error: true);
      }
    }
  }

  /// The app has no way to reset a password by itself: Supabase only mails a
  /// project's own team unless it has its own SMTP server, and nothing here
  /// takes a reset link. So say who can actually do it.
  Future<void> _showForgotPassword() => showAppOverlay<void>(
    context,
    title: 'Lupa kata sandi?',
    maxWidth: 460,
    body: (context) {
      final style = AppFonts.body(16, height: 1.5);
      return AppStack(
        gap: 14,
        children: [
          Text(
            'Minta admin atau ketua masjid menggantinya lewat menu '
            'Pengaturan, lalu Pengguna.',
            style: style,
          ),
          Text(
            'Akun admin hanya bisa diganti oleh admin lain. Bila Anda masih '
            'masuk di perangkat lain, ganti sendiri di Pengaturan, lalu '
            'Profil saya.',
            style: style,
          ),
          Text(
            'Tidak ada yang bisa membantu? Hubungi penyedia aplikasi.',
            style: style,
          ),
        ],
      );
    },
    footer: (context) => AppOverlayActions(
      secondary: OutlinedButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Tutup'),
      ),
      primary: FilledButton(
        onPressed: () => _launchSocialMedia(_vendorWhatsApp),
        child: const Text('Hubungi lewat WhatsApp'),
      ),
    ),
  );

  void _login() {
    if (!_formKey.currentState!.validate()) return;
    TextInput.finishAutofillContext();
    context.read<AuthBloc>().add(
      LoginRequested(_emailController.text, _passwordController.text),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    // Phones in landscape get the split too: stacked, the header alone would
    // fill the screen.
    final split =
        AppSize.of(context).isExpanded ||
        (isShortScreen(context) && media.width >= 700);

    return AnnotatedRegion(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: Scaffold(
        body: BlocListener<AuthBloc, AuthState>(
          listener: (context, state) {
            if (state is Authenticated || state is AuthOffline) {
              context.go('/');
            } else if (state is AuthError) {
              showAppMessage(context, state.message, error: true);
            }
          },
          child: split ? _buildSplit(context) : _buildStacked(context),
        ),
      ),
    );
  }

  Widget _buildSplit(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final short = isShortScreen(context);
    final pad = short ? 24.0 : 56.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 7,
          child: _BrandBackground(
            padding: EdgeInsets.fromLTRB(
              pad + safe.left,
              pad + safe.top,
              pad,
              pad + safe.bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    _BrandLogo(),
                    SizedBox(width: 14),
                    Flexible(child: _BrandName()),
                  ],
                ),
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Text(
                      _tagline,
                      overflow: TextOverflow.fade,
                      style: AppFonts.heading(
                        short ? 22 : 38,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                if (!short)
                  Row(
                    children: [
                      const Icon(
                        Icons.cloud_done_outlined,
                        size: 22,
                        color: AppColors.onDarkMuted,
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          'Tetap bisa dipakai tanpa internet. '
                          'Data dikirim saat tersambung.',
                          style: AppFonts.body(
                            16,
                            color: AppColors.onDarkMuted,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          flex: 8,
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                24,
                (short ? 16 : 48) + safe.top,
                24 + safe.right,
                (short ? 16 : 48) + safe.bottom,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Column(
                  children: [
                    _buildForm(context),
                    const SizedBox(height: 28),
                    _buildHelpLinks(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStacked(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final compact = AppSize.of(context).isCompact;
    // How far the card reaches up into the header.
    final overlap = compact ? 36.0 : 72.0;
    final side = compact ? 16.0 : 24.0;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          // The links stay at the bottom of tall screens. No IntrinsicHeight and
          // Spacer: intrinsic heights are too small once text wraps inside a
          // maximum width.
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                children: [
                  _BrandBackground(
                    padding: EdgeInsets.fromLTRB(
                      24 + safe.left,
                      (compact ? 28 : 56) + safe.top,
                      24 + safe.right,
                      (compact ? 28 : 48) + overlap,
                    ),
                    child: Column(
                      children: [
                        const _BrandLogo(),
                        const SizedBox(height: 12),
                        const _BrandName(),
                        const SizedBox(height: 14),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: Text(
                            _tagline,
                            textAlign: TextAlign.center,
                            style: AppFonts.body(
                              16,
                              color: AppColors.onDarkMuted,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Transform.translate(
                    offset: Offset(0, -overlap),
                    child: Padding(
                      padding: EdgeInsets.only(
                        left: side + safe.left,
                        right: side + safe.right,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: AppCard(
                          padding: EdgeInsets.all(compact ? 20 : 32),
                          child: _buildForm(context),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(side, 0, side, 16 + safe.bottom),
                child: _buildHelpLinks(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildForm(BuildContext context) {
    return Form(
      key: _formKey,
      child: AutofillGroup(
        child: AppStack(
          gap: 18,
          children: [
            Semantics(
              header: true,
              child: Text('Masuk', style: AppFonts.heading(24)),
            ),
            AppTextField(
              label: 'Email atau username',
              controller: _emailController,
              icon: Icons.person_outline_rounded,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              validator: (value) => (value ?? '').trim().isEmpty
                  ? 'Email atau username wajib diisi'
                  : null,
            ),
            AppTextField(
              label: 'Kata sandi',
              controller: _passwordController,
              icon: Icons.lock_outline_rounded,
              password: true,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => _login(),
              validator: (value) =>
                  (value ?? '').isEmpty ? 'Kata sandi wajib diisi' : null,
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _showForgotPassword,
                child: const Text('Lupa kata sandi?'),
              ),
            ),
            BlocBuilder<AuthBloc, AuthState>(
              builder: (context, state) {
                final busy = state is AuthLoading;
                return FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(64, 52),
                  ),
                  onPressed: busy ? null : _login,
                  child: busy
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 10),
                            Text('Memeriksa akun...'),
                          ],
                        )
                      : const Text('Masuk'),
                );
              },
            ),
            if (!_isMosqueRegistered) ...[
              Row(
                children: [
                  const Expanded(child: Divider()),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                      'Masjid belum terdaftar?',
                      style: AppFonts.body(14, color: AppColors.muted),
                    ),
                  ),
                  const Expanded(child: Divider()),
                ],
              ),
              OutlinedButton.icon(
                onPressed: () => context.push('/register-mosque'),
                icon: const Icon(Icons.mosque_outlined, size: 20),
                label: const Text('Daftarkan masjid baru'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHelpLinks() {
    Widget link(String label, String url) => TextButton(
      onPressed: () => _launchSocialMedia(url),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 9),
        textStyle: AppFonts.body(14, weight: FontWeight.w600),
      ),
      child: Text(label),
    );
    return Column(
      children: [
        Text(
          'Bantuan ZeFa Aplikasi',
          textAlign: TextAlign.center,
          style: AppFonts.body(14, color: AppColors.muted),
        ),
        Wrap(
          alignment: WrapAlignment.center,
          children: [
            link('WhatsApp', _vendorWhatsApp),
            link(
              'TikTok',
              'https://www.tiktok.com/@stmasyithah_?_r=1&_t=ZS-93jticGXkpt',
            ),
            link(
              'Instagram',
              'https://www.instagram.com/rian_aselritz?igsh=MTh5ZG9taW5iNWc5cg==',
            ),
          ],
        ),
      ],
    );
  }
}

const _tagline = 'Kelola kas, kegiatan, dan iuran qurban dalam satu tempat.';
const _vendorWhatsApp = 'https://wa.me/6282187179981';

class _BrandBackground extends StatelessWidget {
  const _BrandBackground({required this.padding, required this.child});

  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: AppColors.primaryDark,
    child: Stack(
      children: [
        const Positioned.fill(child: AppLattice(opacity: 0.16)),
        Padding(
          padding: padding,
          child: SizedBox(width: double.infinity, child: child),
        ),
      ],
    ),
  );
}

class _BrandLogo extends StatelessWidget {
  const _BrandLogo();

  @override
  Widget build(BuildContext context) => Container(
    width: 56,
    height: 56,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
    ),
    child: const Icon(
      Icons.mosque_rounded,
      size: 32,
      color: AppColors.primaryDark,
    ),
  );
}

class _BrandName extends StatelessWidget {
  const _BrandName();

  @override
  Widget build(BuildContext context) =>
      Text('Masjid App', style: AppFonts.heading(24, color: Colors.white));
}

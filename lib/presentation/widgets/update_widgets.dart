import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/update/app_update.dart';
import 'package:masjid_app/core/update/app_updater.dart';
import 'package:masjid_app/presentation/blocs/update/update_cubit.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';

String _mb(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MB';

String _moduleText(MapEntry<String, ModuleMinimum> e) =>
    '${moduleLabels[e.key] ?? e.key} (min ${e.value.label})';

/// Satu baris pembaruan di Pengaturan: "Versi baru X tersedia" bila ada
/// tawaran, selain itu "Versi aplikasi" + tombol periksa.
class UpdateCard extends StatelessWidget {
  const UpdateCard({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<UpdateCubit, UpdateState>(
      builder: (context, s) {
        final offer = s.offer;
        if (offer == null) {
          final installed = s.installed.code > 0
              ? 'Terpasang ${s.installed}'
              : 'Versi tidak terbaca';
          return AppActionTile(
            key: const ValueKey('update_version_tile'),
            icon: Icons.system_update_rounded,
            title: 'Versi aplikasi',
            subtitle: !appUpdateSupported
                ? '$installed · pembaruan otomatis hanya di APK Android'
                : !context.read<UpdateCubit>().configured
                ? '$installed · pembaruan otomatis belum diatur untuk build ini'
                : s.checking
                ? '$installed · memeriksa pembaruan...'
                : '$installed · ketuk untuk memeriksa pembaruan',
            trailing: s.checking
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            onTap:
                s.checking ||
                    !appUpdateSupported ||
                    !context.read<UpdateCubit>().configured
                ? null
                : () async {
                    final cubit = context.read<UpdateCubit>();
                    final messenger = ScaffoldMessenger.of(context);
                    final result = await cubit.check();
                    final pesan = switch (result) {
                      UpdateCheckResult.offer => null,
                      UpdateCheckResult.upToDate =>
                        'Aplikasi sudah versi terbaru.',
                      UpdateCheckResult.failed =>
                        'Gagal memeriksa pembaruan — periksa koneksi internet, '
                            'lalu coba lagi.',
                      UpdateCheckResult.unavailable =>
                        'Pembaruan otomatis tidak tersedia di build ini.',
                    };
                    if (pesan != null) {
                      messenger.showSnackBar(SnackBar(content: Text(pesan)));
                    }
                  },
          );
        }
        final wajib = s.mandatory || s.requiredModules.isNotEmpty;
        final subtitle = switch (s.progress.phase) {
          UpdatePhase.downloading =>
            s.progress.waitingNetwork
                ? 'Menunggu jaringan — unduhan dilanjutkan otomatis'
                : 'Mengunduh ${((s.progress.fraction ?? 0) * 100).round()}% '
                      '(tetap berjalan di latar belakang)',
          UpdatePhase.downloaded ||
          UpdatePhase.ready => 'Siap dipasang — ketuk untuk memasang',
          UpdatePhase.failed when s.retrying =>
            'Jaringan bermasalah — mencoba lagi sendiri '
                '(${s.retryAttempt}/${UpdateCubit.maxRetry})',
          UpdatePhase.failed => 'Unduhan terhenti — ketuk untuk mengulang',
          UpdatePhase.idle when s.mandatory =>
            'Wajib — versi ${s.installed.name} sudah terlalu lama',
          UpdatePhase.idle when s.requiredModules.isNotEmpty =>
            'Wajib untuk modul ${s.requiredModules.map(_moduleText).join(', ')}',
          UpdatePhase.idle =>
            offer.notes ?? 'Ketuk untuk mengunduh dan memasang',
        };
        return AppActionTile(
          key: const ValueKey('update_card'),
          icon: Icons.system_update_rounded,
          title: wajib
              ? 'Pembaruan wajib ${offer.versionName}'
              : 'Versi baru ${offer.versionName} tersedia',
          subtitle: subtitle,
          accentColor: wajib ? AppColors.gold : AppColors.primary,
          onTap: () => showUpdateSheet(context),
        );
      },
    );
  }
}

/// Lembar pembaruan. Menutupnya TIDAK menghentikan unduhan: state-nya hidup
/// di [UpdateCubit] dan byte-nya diunduh DownloadManager.
Future<void> showUpdateSheet(BuildContext context) {
  final cubit = context.read<UpdateCubit>();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) =>
        BlocProvider.value(value: cubit, child: const _UpdateSheet()),
  );
}

class _UpdateSheet extends StatelessWidget {
  const _UpdateSheet();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: BlocBuilder<UpdateCubit, UpdateState>(
        builder: (context, s) {
          final offer = s.offer;
          if (offer == null) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Aplikasi sudah versi terbaru',
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Tutup'),
                    ),
                  ),
                ],
              ),
            );
          }
          final cubit = context.read<UpdateCubit>();
          final p = s.progress;
          final downloading = p.phase == UpdatePhase.downloading;
          final ready =
              p.phase == UpdatePhase.ready || p.phase == UpdatePhase.downloaded;
          final label = s.busy
              ? 'Memeriksa...'
              : ready
              ? (p.phase == UpdatePhase.ready && !s.needsPermission
                    ? 'Pasang lagi'
                    : 'Pasang sekarang')
              : downloading
              ? 'Mengunduh...'
              : p.phase == UpdatePhase.failed
              ? 'Ulangi unduhan'
              : 'Unduh & pasang';
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.mandatory || s.requiredModules.isNotEmpty
                      ? 'Pembaruan wajib'
                      : 'Versi baru tersedia',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '${s.installed} → ${offer.label} · ${_mb(offer.size)}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.muted,
                  ),
                ),
                if (s.mandatory) ...[
                  const SizedBox(height: 12),
                  const AppStatusBanner(
                    icon: Icons.priority_high_rounded,
                    tone: AppBannerTone.warning,
                    title: 'Versi ini sudah di bawah minimum vendor',
                    message:
                        'Perbarui secepatnya agar sinkronisasi tetap aman.',
                  ),
                ],
                if (s.requiredModules.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  AppStatusBanner(
                    icon: Icons.extension_rounded,
                    tone: AppBannerTone.warning,
                    title: 'Diperlukan untuk modul',
                    message: s.requiredModules.map(_moduleText).join('\n'),
                  ),
                ],
                if (offer.notes != null) ...[
                  const SizedBox(height: 12),
                  Text('Yang baru', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Text(offer.notes!),
                ],
                const SizedBox(height: 12),
                Text(
                  'Pastikan data sudah tersinkron sebelum memasang. Unduhan '
                  'tetap berjalan di latar belakang jika lembar ini ditutup.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.muted,
                  ),
                ),
                if (downloading || (s.retrying)) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(
                    value: s.retrying ? null : p.fraction,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    s.retrying
                        ? 'Jaringan bermasalah — mencoba lagi sendiri '
                              '(${s.retryAttempt}/${UpdateCubit.maxRetry})'
                        : p.waitingNetwork
                        ? 'Menunggu jaringan — dilanjutkan otomatis'
                        : '${_mb(p.received)} dari ${_mb(p.total)}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (s.needsPermission) ...[
                  const SizedBox(height: 12),
                  const AppStatusBanner(
                    icon: Icons.security_rounded,
                    tone: AppBannerTone.info,
                    title: 'Izinkan pemasangan dari aplikasi ini',
                    message:
                        'Aktifkan "Izinkan dari sumber ini" di halaman yang '
                        'terbuka, kembali ke aplikasi, lalu ketuk Pasang lagi.',
                  ),
                ],
                if (s.error != null) ...[
                  const SizedBox(height: 12),
                  AppStatusBanner(
                    icon: Icons.error_outline_rounded,
                    tone: AppBannerTone.danger,
                    title: 'Pembaruan bermasalah',
                    message: s.error,
                  ),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('update_primary_button'),
                    onPressed: s.busy || downloading
                        ? null
                        : cubit.downloadAndInstall,
                    icon: const Icon(Icons.system_update_rounded),
                    label: Text(label),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(
                          downloading ? 'Tutup (unduhan lanjut)' : 'Nanti saja',
                        ),
                      ),
                    ),
                    if (downloading || s.retrying) ...[
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: cubit.cancel,
                        child: const Text('Batalkan'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Memberi tahu SEKALI per sesi bahwa versi baru tersedia (snackbar, tidak
/// memotong pekerjaan bendahara). Dipasang di kerangka halaman utama.
class UpdateAnnouncer extends StatelessWidget {
  const UpdateAnnouncer({super.key, required this.child});

  final Widget child;

  static final Set<int> _sudah = {};

  @visibleForTesting
  static void debugReset() => _sudah.clear();

  @override
  Widget build(BuildContext context) {
    return BlocListener<UpdateCubit, UpdateState>(
      listenWhen: (a, b) => b.offer != null && a.offer != b.offer,
      listener: (context, s) {
        final offer = s.offer;
        if (offer == null || !_sudah.add(offer.versionCode)) return;
        final wajib = s.mandatory || s.requiredModules.isNotEmpty;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: Duration(seconds: wajib ? 12 : 8),
            content: Text(
              wajib
                  ? 'Pembaruan WAJIB ${offer.versionName} tersedia.'
                  : 'Versi baru ${offer.versionName} tersedia.',
            ),
            action: SnackBarAction(
              label: 'Perbarui',
              onPressed: () => showUpdateSheet(context),
            ),
          ),
        );
      },
      child: child,
    );
  }
}

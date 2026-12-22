import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/update/app_update.dart';
import 'package:masjid_app/core/update/app_updater.dart';
import 'package:masjid_app/presentation/blocs/update/update_cubit.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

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
              ? 'Terpasang ${s.installed.name}'
              : 'Versi tidak terbaca';
          return AppActionTile(
            key: const ValueKey('update_version_tile'),
            icon: Icons.system_update_rounded,
            title: 'Versi aplikasi',
            subtitle: !appUpdateSupported
                ? '$installed, pembaruan otomatis hanya di Android'
                : !context.read<UpdateCubit>().configured
                ? '$installed, pembaruan otomatis belum diatur'
                : s.checking
                ? '$installed, memeriksa pembaruan...'
                : '$installed, ketuk untuk memeriksa pembaruan',
            trailing: s.checking
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : null,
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
                        'Gagal memeriksa pembaruan. Periksa koneksi internet, '
                            'lalu coba lagi.',
                      UpdateCheckResult.unavailable =>
                        'Pembaruan otomatis tidak tersedia di versi ini.',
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
                ? 'Menunggu jaringan, unduhan dilanjutkan otomatis'
                : 'Mengunduh ${((s.progress.fraction ?? 0) * 100).round()}% '
                      '(tetap berjalan di latar belakang)',
          UpdatePhase.downloaded ||
          UpdatePhase.ready => 'Siap dipasang, ketuk untuk memasang',
          UpdatePhase.failed when s.retrying =>
            'Jaringan bermasalah, mencoba lagi sendiri '
                '(${s.retryAttempt}/${UpdateCubit.maxRetry})',
          UpdatePhase.failed => 'Unduhan terhenti, ketuk untuk mengulang',
          UpdatePhase.idle when s.mandatory =>
            'Wajib: versi ${s.installed.name} sudah terlalu lama',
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
          tone: wajib ? AppTone.warning : AppTone.teal,
          trailing: wajib ? null : const AppBadge('Baru', tone: AppTone.teal),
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
  final s = cubit.state;
  Widget live(Widget child) => BlocProvider.value(value: cubit, child: child);
  return showAppOverlay<void>(
    context,
    title: s.mandatory || s.requiredModules.isNotEmpty
        ? 'Pembaruan wajib'
        : 'Pembaruan tersedia',
    maxWidth: 520,
    body: (_) => live(const _UpdateBody()),
    footer: (_) => live(const _UpdateActions()),
  );
}

class _UpdateBody extends StatelessWidget {
  const _UpdateBody();

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<UpdateCubit, UpdateState>(
      builder: (context, s) {
        final offer = s.offer;
        if (offer == null) {
          return Text(
            'Aplikasi sudah versi terbaru.',
            style: AppFonts.body(16),
          );
        }
        final p = s.progress;
        // The same name with a higher build number is still an update; the
        // number is only worth showing then.
        final sameName = s.installed.name == offer.versionName;
        return AppStack(
          children: [
            Column(
              children: [
                AppKeyValue(
                  'Versi terpasang',
                  s.installed.code == 0
                      ? 'Tidak terbaca'
                      : sameName
                      ? '${s.installed}'
                      : s.installed.name,
                ),
                AppKeyValue(
                  'Versi baru',
                  sameName ? offer.label : offer.versionName,
                  strong: true,
                ),
                AppKeyValue('Ukuran unduhan', _mb(offer.size), last: true),
              ],
            ),
            if (s.mandatory)
              const AppStatusBanner(
                icon: Icons.priority_high_rounded,
                tone: AppBannerTone.warning,
                title: 'Versi ini sudah terlalu lama',
                message: 'Perbarui secepatnya agar sinkronisasi tetap aman.',
              ),
            if (s.requiredModules.isNotEmpty)
              AppStatusBanner(
                icon: Icons.extension_outlined,
                tone: AppBannerTone.warning,
                title: 'Diperlukan untuk modul',
                message: s.requiredModules.map(_moduleText).join('\n'),
              ),
            if (offer.notes != null)
              AppStack(
                gap: 6,
                children: [
                  Text(
                    'Yang baru',
                    style: AppFonts.body(14, weight: FontWeight.w600),
                  ),
                  Text(offer.notes!, style: AppFonts.body(16, height: 1.55)),
                ],
              ),
            if (p.phase == UpdatePhase.downloading || s.retrying)
              AppStack(
                gap: 6,
                children: [
                  LinearProgressIndicator(
                    value: s.retrying ? null : p.fraction,
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  Text(
                    s.retrying
                        ? 'Jaringan bermasalah, mencoba lagi sendiri '
                              '(${s.retryAttempt}/${UpdateCubit.maxRetry})'
                        : p.waitingNetwork
                        ? 'Menunggu jaringan, dilanjutkan otomatis'
                        : '${_mb(p.received)} dari ${_mb(p.total)}',
                    style: AppFonts.body(14, color: AppColors.muted),
                  ),
                ],
              ),
            if (s.needsPermission)
              const AppStatusBanner(
                icon: Icons.security_rounded,
                title: 'Izinkan pemasangan dari aplikasi ini',
                message:
                    'Aktifkan "Izinkan dari sumber ini" di halaman yang '
                    'terbuka, kembali ke aplikasi, lalu ketuk Pasang sekarang.',
              ),
            if (s.error != null)
              AppStatusBanner(
                icon: Icons.error_outline_rounded,
                tone: AppBannerTone.danger,
                title: 'Pembaruan bermasalah',
                message: s.error,
              ),
            const AppStatusBanner(
              icon: Icons.info_outline_rounded,
              title: 'Data Anda tetap aman',
              message:
                  'Pembaruan tidak menghapus catatan di perangkat ini. Unduhan '
                  'tetap berjalan jika jendela ini ditutup.',
            ),
          ],
        );
      },
    );
  }
}

class _UpdateActions extends StatelessWidget {
  const _UpdateActions();

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<UpdateCubit, UpdateState>(
      builder: (context, s) {
        void close() => Navigator.of(context).pop();
        if (s.offer == null) {
          return AppOverlayActions(
            primary: OutlinedButton(
              onPressed: close,
              child: const Text('Tutup'),
            ),
          );
        }
        final cubit = context.read<UpdateCubit>();
        final phase = s.progress.phase;
        final downloading = phase == UpdatePhase.downloading;
        final label = s.busy
            ? 'Memeriksa...'
            : phase == UpdatePhase.ready && !s.needsPermission
            ? 'Pasang lagi'
            : phase == UpdatePhase.ready || phase == UpdatePhase.downloaded
            ? 'Pasang sekarang'
            : downloading
            ? 'Mengunduh...'
            : phase == UpdatePhase.failed
            ? 'Ulangi unduhan'
            : 'Unduh dan pasang';
        final primary = FilledButton.icon(
          key: const ValueKey('update_primary_button'),
          onPressed: s.busy || downloading ? null : cubit.downloadAndInstall,
          icon: const Icon(Icons.download_rounded, size: 20),
          label: Text(label),
        );
        final later = OutlinedButton(
          onPressed: close,
          child: Text(downloading ? 'Tutup (unduhan lanjut)' : 'Nanti'),
        );
        final cancel = downloading || s.retrying
            ? TextButton(onPressed: cubit.cancel, child: const Text('Batalkan'))
            : null;
        if (cancel == null) {
          return AppOverlayActions(secondary: later, primary: primary);
        }
        // Three buttons do not fit next to each other on a phone.
        return AppStack(
          gap: 8,
          children: [
            primary,
            Row(
              children: [
                Expanded(child: later),
                const SizedBox(width: 8),
                cancel,
              ],
            ),
          ],
        );
      },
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

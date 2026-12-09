import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:masjid_app/core/update/app_update.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Operasi native pengunduh (kanal `updater` di MainActivity). Antarmuka
/// supaya tes bisa memalsukan DownloadManager.
abstract class UpdaterPlatform {
  Future<String> updatesDir();
  Future<int> enqueue({
    required String url,
    required String fileName,
    required String title,
  });
  Future<DownloadState?> query(int id);
  Future<void> remove(List<int> ids);

  /// `started` (penginstal terbuka) atau `needs_permission` (halaman izin
  /// "Instal aplikasi tak dikenal" terbuka).
  Future<String> install(String path);
}

class ChannelUpdaterPlatform implements UpdaterPlatform {
  const ChannelUpdaterPlatform();

  @override
  Future<String> updatesDir() async =>
      (await updaterChannel.invokeMethod<String>('updatesDir'))!;

  @override
  Future<int> enqueue({
    required String url,
    required String fileName,
    required String title,
  }) async => (await updaterChannel.invokeMethod<num>('enqueue', {
    'url': url,
    'fileName': fileName,
    'title': title,
  }))!.toInt();

  @override
  Future<DownloadState?> query(int id) async {
    final m = await updaterChannel.invokeMapMethod<String, Object?>('query', {
      'id': id,
    });
    return m == null ? null : DownloadState.fromMap(m);
  }

  @override
  Future<void> remove(List<int> ids) =>
      updaterChannel.invokeMethod<void>('remove', {'ids': ids});

  @override
  Future<String> install(String path) async =>
      (await updaterChannel.invokeMethod<String>('install', {'path': path})) ??
      'started';
}

/// Keadaan satu unduhan DownloadManager.
@immutable
class DownloadState {
  const DownloadState({
    required this.status,
    this.reason = 0,
    this.downloaded = 0,
    this.total = -1,
  });

  // DownloadManager.STATUS_*
  static const pending = 1;
  static const running = 2;
  static const paused = 4;
  static const successful = 8;
  static const failed = 16;

  final int status;
  final int reason;
  final int downloaded;
  final int total;

  factory DownloadState.fromMap(Map<String, Object?> m) => DownloadState(
    status: (m['status'] as num?)?.toInt() ?? failed,
    reason: (m['reason'] as num?)?.toInt() ?? 0,
    downloaded: (m['downloaded'] as num?)?.toInt() ?? 0,
    total: (m['total'] as num?)?.toInt() ?? -1,
  );
}

enum UpdatePhase {
  /// Belum diunduh.
  idle,

  /// DownloadManager sedang mengunduh (atau mengantre / menunggu jaringan).
  downloading,

  /// Unduhan selesai; APK perlu diperiksa SHA-256-nya lalu dipasang.
  downloaded,

  /// APK sudah diperiksa, SHA-256 cocok, siap dipasang.
  ready,

  /// Unduhan gagal (mis. jaringan/GitHub bermasalah) — ulangi.
  failed,
}

@immutable
class UpdateProgress {
  const UpdateProgress(
    this.phase, {
    this.received = 0,
    this.total = 0,
    this.waitingNetwork = false,
  });

  final UpdatePhase phase;
  final int received;
  final int total;

  /// DownloadManager menahan unduhan (jaringan putus) — ia melanjutkan
  /// sendiri, bukan mulai dari awal.
  final bool waitingNetwork;

  double? get fraction =>
      total > 0 ? (received / total).clamp(0, 1).toDouble() : null;
}

class UpdateException implements Exception {
  const UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Mengunduh APK tawaran lewat DownloadManager Android, mencocokkan SHA-256,
/// lalu membuka penginstal.
///
/// Id unduhan disimpan di SharedPreferences ([jobKey]): menutup dialog,
/// meminimize aplikasi, atau membukanya ulang MENYAMBUNG ke unduhan yang
/// sama — DownloadManager tetap mengunduh di luar proses aplikasi dan
/// melanjutkan sendiri saat jaringan kembali. Itulah bedanya dengan unduhan
/// HTTP di dalam dialog, yang putus (galat) begitu dialog ditutup.
class AppUpdater {
  AppUpdater(this._prefs, {UpdaterPlatform? platform})
    : _platform = platform ?? const ChannelUpdaterPlatform();

  final SharedPreferences _prefs;
  final UpdaterPlatform _platform;

  static const jobKey = 'app_update_job';

  String _apkName(UpdateOffer o) => 'update-${o.versionCode}.apk';

  _Job? _readJob() {
    final raw = _prefs.getString(jobKey);
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw) as Map<String, Object?>;
      return _Job(
        versionCode: (m['version_code'] as num).toInt(),
        sha256: m['sha256'] as String,
        id: (m['id'] as num).toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeJob(_Job j) => _prefs.setString(
    jobKey,
    jsonEncode({'version_code': j.versionCode, 'sha256': j.sha256, 'id': j.id}),
  );

  bool _jobFor(_Job? j, UpdateOffer o) =>
      j != null && j.versionCode == o.versionCode && j.sha256 == o.sha256;

  Future<File> _file(String name) async =>
      File('${await _platform.updatesDir()}/$name');

  Future<bool> _shaMatches(File f, String sha) async {
    if (!f.existsSync()) return false;
    return (await sha256.bind(f.openRead()).first).toString() == sha;
  }

  /// Keadaan unduhan untuk [offer] — juga sesudah aplikasi dibuka ulang.
  Future<UpdateProgress> progress(UpdateOffer offer) async {
    final job = _readJob();
    final apk = await _file(_apkName(offer));
    // APK yang sudah lolos pemeriksaan dipakai ulang ("Pasang lagi" tidak
    // mengunduh ulang). Hanya dicek bila tidak ada unduhan yang sedang jalan.
    if (!_jobFor(job, offer) && await _shaMatches(apk, offer.sha256)) {
      return UpdateProgress(
        UpdatePhase.ready,
        received: offer.size,
        total: offer.size,
      );
    }
    if (!_jobFor(job, offer)) return const UpdateProgress(UpdatePhase.idle);

    final s = await _platform.query(job!.id);
    // Unduhan dihapus pengguna dari notifikasi / daftar unduhan, atau gagal.
    if (s == null || s.status == DownloadState.failed) {
      return const UpdateProgress(UpdatePhase.failed);
    }
    if (s.status == DownloadState.successful) {
      return UpdateProgress(
        UpdatePhase.downloaded,
        received: offer.size,
        total: offer.size,
      );
    }
    return UpdateProgress(
      UpdatePhase.downloading,
      received: s.downloaded.clamp(0, offer.size).toInt(),
      total: offer.size,
      waitingNetwork: s.status == DownloadState.paused,
    );
  }

  /// Mulai mengunduh — atau tidak melakukan apa-apa bila unduhan untuk versi
  /// yang sama masih berjalan (inilah yang mencegah "mulai dari awal").
  Future<void> start(
    UpdateOffer offer, {
    String title = 'Pembaruan Aplikasi Masjid',
  }) async {
    final current = await progress(offer);
    if (current.phase != UpdatePhase.idle &&
        current.phase != UpdatePhase.failed) {
      return;
    }
    await cancel();
    final int id;
    try {
      id = await _platform.enqueue(
        url: offer.url,
        fileName: _apkName(offer),
        title: '$title ${offer.versionName}',
      );
    } catch (e) {
      throw UpdateException('Unduhan tidak bisa dimulai: $e');
    }
    await _writeJob(
      _Job(versionCode: offer.versionCode, sha256: offer.sha256, id: id),
    );
  }

  /// Unduhan selesai → periksa SHA-256. Berkas yang rusak dihapus dan
  /// unduhannya harus diulang.
  Future<File> verify(UpdateOffer offer) async {
    final apk = await _file(_apkName(offer));
    if (!await _shaMatches(apk, offer.sha256)) {
      await cancel();
      await apk.delete().catchError((_) => apk);
      throw const UpdateException(
        'APK hasil unduhan tidak cocok (SHA-256) atau tidak lengkap. '
        'Ketuk Unduh lagi.',
      );
    }
    // Catatan unduhan tidak diperlukan lagi; APK dipertahankan untuk
    // "Pasang lagi" (progress() mengenalinya lewat SHA-256).
    await _prefs.remove(jobKey);
    return apk;
  }

  /// true = penginstal terbuka; false = Android meminta izin "Instal
  /// aplikasi tak dikenal" lebih dulu (halamannya sudah dibuka).
  Future<bool> install(File apk) async {
    try {
      return await _platform.install(apk.path) == 'started';
    } on PlatformException catch (e) {
      throw UpdateException(
        'Penginstal tidak bisa dibuka: ${e.message ?? e.code}',
      );
    }
  }

  /// Batalkan unduhan yang tercatat (DownloadManager menghapus berkasnya).
  Future<void> cancel() async {
    final job = _readJob();
    if (job != null) {
      try {
        await _platform.remove([job.id]);
      } catch (_) {}
    }
    await _prefs.remove(jobKey);
  }

  /// Berkas pembaruan: `update-<kode>.apk`. Dicocokkan PERSIS, bukan lewat
  /// awalan (`update-111` juga awalan dari `update-1111`).
  static final _namaBerkas = RegExp(r'^update-(\d+)\.apk$');

  /// APK versi LAIN yang tertinggal (sudah terpasang atau rilisnya diganti).
  /// [keepVersionCode] null = tidak ada tawaran lagi, bersihkan semuanya.
  Future<void> cleanupExcept(int? keepVersionCode) async {
    try {
      final dir = Directory(await _platform.updatesDir());
      if (!dir.existsSync()) return;
      await for (final e in dir.list()) {
        final kode = _namaBerkas.firstMatch(e.uri.pathSegments.last);
        if (kode == null) continue;
        if (int.parse(kode.group(1)!) == keepVersionCode) continue;
        await e.delete().catchError((_) => e);
      }
      final job = _readJob();
      if (job != null && job.versionCode != keepVersionCode) await cancel();
    } catch (_) {}
  }
}

class _Job {
  _Job({required this.versionCode, required this.sha256, required this.id});
  final int versionCode;
  final String sha256;
  final int id;
}

/// Mengambil pengumuman versi (`update.json`) dari repositori vendor.
abstract class UpdateFeed {
  /// Tawaran terbaru, atau null bila tidak ada/rusak. Melempar bila jaringan
  /// gagal — pemanggil memutuskan apakah tawaran lama dipertahankan.
  Future<UpdateOffer?> fetch();
}

class HttpUpdateFeed implements UpdateFeed {
  HttpUpdateFeed({Uri? uri, Duration timeout = const Duration(seconds: 15)})
    : _uri = uri ?? updateManifestUri(),
      _timeout = timeout;

  final Uri? _uri;
  final Duration _timeout;

  bool get configured => _uri != null;

  @override
  Future<UpdateOffer?> fetch() async {
    final uri = _uri;
    if (uri == null) return null;
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final req = await client.getUrl(uri).timeout(_timeout);
      req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final res = await req.close().timeout(_timeout);
      // 404 = vendor belum/tidak lagi menerbitkan untuk klien ini.
      if (res.statusCode == 404) {
        await res.drain<void>();
        return null;
      }
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw HttpException('update.json: HTTP ${res.statusCode}', uri: uri);
      }
      final body = await res.transform(utf8.decoder).join().timeout(_timeout);
      if (body.length > 64 * 1024) return null;
      return UpdateOffer.fromJsonString(body);
    } finally {
      client.close(force: true);
    }
  }
}

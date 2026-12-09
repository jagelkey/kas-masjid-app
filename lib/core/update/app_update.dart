import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:masjid_app/core/constants/env.dart';

/// Kanal native pembaruan APK (MainActivity: `appVersion`, `updatesDir`,
/// `enqueue`/`query`/`remove` DownloadManager, `install`).
const MethodChannel updaterChannel = MethodChannel(
  'com.masjidapp.masjid_app/updater',
);

/// Repositori GitHub (`pemilik/nama`) tempat vendor menerbitkan APK. Diisi
/// saat build lewat `--dart-define=UPDATE_REPO=...`; kosong = pembaruan
/// otomatis nonaktif.
const String updateRepo = String.fromEnvironment('UPDATE_REPO');

/// Pembaruan APK hanya ada di Android.
bool get appUpdateSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// ID klien = ref project Supabase masjid ini (label pertama host). Dipakai
/// vendor sebagai nama rilis `klien-<ref>`, sehingga tiap masjid hanya
/// ditawari APK yang dibangun untuk project-nya.
String? updateClientId([String? supabaseUrl]) {
  final host = Uri.tryParse(supabaseUrl ?? Env.supabaseUrl)?.host ?? '';
  final ref = host.split('.').first.toLowerCase();
  return RegExp(r'^[a-z0-9-]{3,63}$').hasMatch(ref) ? ref : null;
}

/// Alamat pengumuman versi terbaru untuk klien ini, atau null bila fitur
/// tidak dikonfigurasi.
Uri? updateManifestUri({String? repo, String? clientId}) {
  final r = repo ?? updateRepo;
  final c = clientId ?? updateClientId();
  if (c == null || !RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$').hasMatch(r)) {
    return null;
  }
  return Uri.parse(
    'https://github.com/$r/releases/download/klien-$c/update.json',
  );
}

/// Versi APK yang terpasang (dari Android: versionName & versionCode).
@immutable
class AppVersion {
  const AppVersion(this.name, this.code);

  static const unknown = AppVersion('', 0);

  final String name;
  final int code;

  @override
  String toString() => code > 0 ? '$name+$code' : name;
}

AppVersion? _versiTerbaca;

/// Versi terpasang, dibaca sekali per proses. [AppVersion.unknown] di web,
/// tes, atau bila kanal gagal — tidak ada pembaruan yang ditawarkan.
Future<AppVersion> readAppVersion() async {
  final cache = _versiTerbaca;
  if (cache != null) return cache;
  if (!appUpdateSupported) return AppVersion.unknown;
  try {
    final m = await updaterChannel.invokeMapMethod<String, Object?>(
      'appVersion',
    );
    return _versiTerbaca = AppVersion(
      m?['name'] as String? ?? '',
      (m?['code'] as num?)?.toInt() ?? 0,
    );
  } catch (_) {
    return AppVersion.unknown;
  }
}

@visibleForTesting
void debugSetAppVersion(AppVersion? v) => _versiTerbaca = v;

/// Modul aplikasi yang bisa menuntut versi minimum. Kunci = nama di
/// `--min-modul` skrip terbit.
const Map<String, String> moduleLabels = {
  'kas': 'Kas',
  'kegiatan': 'Kegiatan',
  'qurban': 'Qurban',
  'pengguna': 'Pengguna & audit',
  'sinkron': 'Sinkronisasi',
};

/// Versi minimum aplikasi untuk satu modul.
@immutable
class ModuleMinimum {
  const ModuleMinimum({required this.code, required this.name});

  final int code;
  final String name;

  /// Nama versi untuk layar; tanpa nama = nomor build.
  String get label => name.isEmpty ? 'build $code' : name;

  Map<String, Object?> toJson() => {'code': code, 'name': name};
}

/// APK baru yang diumumkan vendor (`update.json`).
@immutable
class UpdateOffer {
  const UpdateOffer({
    required this.versionName,
    required this.versionCode,
    required this.url,
    required this.sha256,
    required this.size,
    this.notes,
    this.minVersionCode = 0,
    this.moduleMin = const {},
  });

  final String versionName;
  final int versionCode;
  final String url;

  /// SHA-256 APK, dicocokkan sesudah diunduh dan sebelum penginstal dibuka.
  final String sha256;
  final int size;
  final String? notes;

  /// Versi terendah yang masih diizinkan vendor; di bawahnya pembaruan WAJIB.
  final int minVersionCode;

  /// Versi minimum per modul (`moduleLabels` kunci → minimum).
  final Map<String, ModuleMinimum> moduleMin;

  String get label => '$versionName+$versionCode';

  /// Pembaruan wajib untuk [installed] menurut `min_version_code` vendor.
  bool isMandatoryFor(AppVersion installed) =>
      installed.code > 0 && installed.code < minVersionCode;

  /// Modul yang menuntut versi di atas [installed], urut abjad kunci.
  List<MapEntry<String, ModuleMinimum>> requiredModules(AppVersion installed) {
    if (installed.code <= 0) return const [];
    return [
      for (final e
          in (moduleMin.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key))))
        if (e.value.code > installed.code) e,
    ];
  }

  /// Tawaran yang SAMA = versi dan isi APK sama.
  @override
  bool operator ==(Object other) =>
      other is UpdateOffer &&
      other.versionCode == versionCode &&
      other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(versionCode, sha256);

  static final _hex64 = RegExp(r'^[0-9a-f]{64}$');
  static final _kunciModul = RegExp(r'^[a-z_]{2,40}$');

  /// Entri minimum yang rusak dibuang satu per satu, bukan tawarannya.
  static Map<String, ModuleMinimum> _bacaMinimum(Object? raw) {
    if (raw is! Map) return const {};
    final hasil = <String, ModuleMinimum>{};
    for (final e in raw.entries) {
      final kunci = e.key;
      final nilai = e.value;
      if (kunci is! String || !_kunciModul.hasMatch(kunci) || nilai is! Map) {
        continue;
      }
      final code = nilai['code'];
      if (code is! num || code.toInt() != code || code <= 0) continue;
      final name = nilai['name'];
      hasil[kunci] = ModuleMinimum(
        code: code.toInt(),
        name: name is String ? name.trim() : '',
      );
    }
    return Map.unmodifiable(hasil);
  }

  /// Tawaran tidak lengkap atau tidak aman (bukan https, hash rusak)
  /// DIABAIKAN — tidak pernah sampai ke layar, apalagi ke penginstal.
  static UpdateOffer? fromJson(Object? j) {
    if (j is! Map) return null;
    final code = j['version_code'];
    final sha = (j['sha256'] as String? ?? '').toLowerCase();
    final size = j['size'];
    final url = j['url'];
    if (code is! num || code.toInt() != code || code <= 0) return null;
    if (url is! String || !url.startsWith('https://')) return null;
    if (!_hex64.hasMatch(sha) ||
        size is! num ||
        size.toInt() != size ||
        size <= 0) {
      return null;
    }
    final notes = (j['notes'] as String?)?.trim();
    final min = j['min_version_code'];
    return UpdateOffer(
      versionName: (j['version_name'] as String? ?? '').trim(),
      versionCode: code.toInt(),
      url: url,
      sha256: sha,
      size: size.toInt(),
      notes: (notes == null || notes.isEmpty) ? null : notes,
      minVersionCode: min is num && min > 0 ? min.toInt() : 0,
      moduleMin: _bacaMinimum(j['module_min']),
    );
  }

  Map<String, Object?> toJson() => {
    'version_name': versionName,
    'version_code': versionCode,
    'url': url,
    'sha256': sha256,
    'size': size,
    'notes': notes,
    'min_version_code': minVersionCode,
    'module_min': {for (final e in moduleMin.entries) e.key: e.value.toJson()},
  };

  static String encode(UpdateOffer o) => jsonEncode(o.toJson());

  static UpdateOffer? fromJsonString(String? raw) {
    if (raw == null) return null;
    try {
      return fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }
}

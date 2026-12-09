import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:masjid_app/core/update/app_update.dart';
import 'package:masjid_app/core/update/app_updater.dart';
import 'package:shared_preferences/shared_preferences.dart';

@immutable
class UpdateState {
  const UpdateState({
    this.installed = AppVersion.unknown,
    this.offer,
    this.progress = const UpdateProgress(UpdatePhase.idle),
    this.checking = false,
    this.busy = false,
    this.needsPermission = false,
    this.error,
    this.retryAttempt = 0,
  });

  final AppVersion installed;

  /// APK yang ditawarkan DAN lebih baru dari yang terpasang; null = tidak ada.
  final UpdateOffer? offer;
  final UpdateProgress progress;

  /// Sedang menanyakan versi terbaru ke server.
  final bool checking;

  /// Memeriksa APK atau membuka penginstal.
  final bool busy;
  final bool needsPermission;
  final String? error;

  /// Percobaan ulang otomatis yang sedang TERJADWAL (1..maxRetry); 0 = tidak
  /// ada.
  final int retryAttempt;

  bool get retrying => retryAttempt > 0;
  bool get hasOffer => offer != null;
  bool get mandatory => offer?.isMandatoryFor(installed) ?? false;

  List<MapEntry<String, ModuleMinimum>> get requiredModules =>
      offer?.requiredModules(installed) ?? const [];

  UpdateState copyWith({
    AppVersion? installed,
    UpdateOffer? offer,
    bool clearOffer = false,
    UpdateProgress? progress,
    bool? checking,
    bool? busy,
    bool? needsPermission,
    String? error,
    bool clearError = false,
    int? retryAttempt,
  }) => UpdateState(
    installed: installed ?? this.installed,
    offer: clearOffer ? null : (offer ?? this.offer),
    progress: progress ?? this.progress,
    checking: checking ?? this.checking,
    busy: busy ?? this.busy,
    needsPermission: needsPermission ?? this.needsPermission,
    error: clearError ? null : (error ?? this.error),
    retryAttempt: retryAttempt ?? this.retryAttempt,
  );
}

/// Menggerakkan pembaruan APK untuk SELURUH aplikasi: memeriksa versi
/// terbaru, mengunduh, memeriksa, memasang.
///
/// Cubit ini hidup selama aplikasi hidup, BUKAN selama dialog pembaruan
/// terbuka. Dialog hanya menampilkan state-nya; menutup atau meminimize
/// dialog tidak menghentikan apa pun, karena byte-nya diunduh DownloadManager
/// Android di luar proses aplikasi.
/// Hasil [UpdateCubit.check] — agar UI tidak berkata "sudah terbaru" padahal
/// pemeriksaan tidak pernah sampai ke server.
enum UpdateCheckResult { offer, upToDate, failed, unavailable }

class UpdateCubit extends Cubit<UpdateState> with WidgetsBindingObserver {
  UpdateCubit({
    required SharedPreferences prefs,
    required UpdateFeed feed,
    AppUpdater? updater,
    Future<AppVersion> Function()? readVersion,
    Duration pollEvery = const Duration(seconds: 1),
    List<Duration>? retryDelays,
    Duration recheckAfter = const Duration(hours: 1),
    DateTime Function()? clock,
  }) : _prefs = prefs,
       _feed = feed,
       _updater = updater ?? AppUpdater(prefs),
       _readVersion = readVersion ?? readAppVersion,
       _pollEvery = pollEvery,
       _jeda = retryDelays ?? jedaUlang,
       _recheckAfter = recheckAfter,
       _clock = clock ?? DateTime.now,
       super(const UpdateState());

  static const offerKey = 'app_update_offer';

  /// Jeda antar percobaan ulang otomatis; menaik karena penyebab paling
  /// sering sesaat (jaringan, gateway GitHub).
  static const jedaUlang = [
    Duration(seconds: 5),
    Duration(seconds: 20),
    Duration(seconds: 60),
    Duration(seconds: 180),
  ];
  static int get maxRetry => jedaUlang.length;

  final SharedPreferences _prefs;
  final UpdateFeed _feed;

  /// False bila build ini tidak punya `UPDATE_REPO` / ID klien: feed tidak
  /// akan pernah mengembalikan apa pun, jadi UI tidak boleh menawarkan cek.
  bool get configured {
    final feed = _feed;
    return feed is! HttpUpdateFeed || feed.configured;
  }

  final AppUpdater _updater;
  final Future<AppVersion> Function() _readVersion;
  final Duration _pollEvery;
  final List<Duration> _jeda;
  final Duration _recheckAfter;
  final DateTime Function() _clock;

  Timer? _timer;
  Timer? _timerUlang;
  DateTime? _lastCheck;
  bool _started = false;
  bool _foreground = true;

  /// Diketuk "Unduh & pasang": begitu unduhan selesai, penginstal dibuka —
  /// sesudah aplikasi kembali ke layar bila sedang di latar belakang
  /// (Android melarang aplikasi latar belakang membuka Activity).
  bool _pasangSesudahUnduh = false;
  bool _bolehUlangOtomatis = false;
  int _percobaan = 0;

  /// Dipanggil sekali saat aplikasi mulai.
  Future<void> start() async {
    if (_started || isClosed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    final installed = await _readVersion();
    if (isClosed) return;
    emit(state.copyWith(installed: installed));
    final saved = _readSaved(installed);
    if (saved != null) {
      emit(state.copyWith(offer: saved));
      await _updater.cleanupExcept(saved.versionCode);
      await refresh();
    } else {
      await _updater.cleanupExcept(null);
    }
    await check();
  }

  UpdateOffer? _readSaved(AppVersion installed) {
    if (installed.code <= 0) return null;
    final offer = UpdateOffer.fromJsonString(_prefs.getString(offerKey));
    if (offer == null || offer.versionCode <= installed.code) return null;
    return offer;
  }

  /// Tanyakan versi terbaru. Galat jaringan MEMPERTAHANKAN tawaran lama
  /// (unduhan yang berjalan tidak boleh batal hanya karena sinyal hilang).
  Future<UpdateCheckResult> check({bool force = true}) async {
    if (isClosed || state.checking) return UpdateCheckResult.failed;
    if (state.installed.code <= 0 || !appUpdateSupportedOrTest || !configured) {
      return UpdateCheckResult.unavailable;
    }
    final last = _lastCheck;
    if (!force && last != null && _clock().difference(last) < _recheckAfter) {
      return state.hasOffer
          ? UpdateCheckResult.offer
          : UpdateCheckResult.upToDate;
    }
    emit(state.copyWith(checking: true));
    try {
      final fetched = await _feed.fetch();
      _lastCheck = _clock();
      if (isClosed) return UpdateCheckResult.failed;
      final newer =
          (fetched != null && fetched.versionCode > state.installed.code)
          ? fetched
          : null;
      if (newer == null) {
        await _prefs.remove(offerKey);
        await _updater.cancel();
        await _updater.cleanupExcept(null);
        _stopPolling();
        emit(
          state.copyWith(
            clearOffer: true,
            progress: const UpdateProgress(UpdatePhase.idle),
            checking: false,
            retryAttempt: 0,
          ),
        );
        return UpdateCheckResult.upToDate;
      }
      await _prefs.setString(offerKey, _encode(newer));
      final changed = state.offer != newer;
      emit(state.copyWith(offer: newer, checking: false));
      if (changed) await _updater.cleanupExcept(newer.versionCode);
      await refresh();
      return UpdateCheckResult.offer;
    } catch (e) {
      debugPrint('Pemeriksaan pembaruan gagal: $e');
      if (!isClosed) emit(state.copyWith(checking: false));
      return UpdateCheckResult.failed;
    }
  }

  /// Tawaran yang masih berlaku sebelum mengunduh ULANG. Vendor menghapus APK
  /// lama begitu menerbitkan versi baru, jadi mengulang URL lama berarti 404
  /// terus sampai aplikasi dimulai ulang. Offline → tetap pakai tawaran lama;
  /// tawaran ditarik → [check] membersihkannya dan hasilnya null.
  Future<UpdateOffer?> _tawaranTerkini(UpdateOffer current) async {
    if (!configured) return current;
    final UpdateOffer? fetched;
    try {
      fetched = await _feed.fetch();
    } catch (_) {
      return current;
    }
    if (isClosed) return null;
    if (fetched == null || fetched.versionCode <= state.installed.code) {
      await check();
      return null;
    }
    if (fetched != current) {
      await _prefs.setString(offerKey, _encode(fetched));
      await _updater.cleanupExcept(fetched.versionCode);
      if (!isClosed) emit(state.copyWith(offer: fetched));
    }
    return fetched;
  }

  static String _encode(UpdateOffer o) => UpdateOffer.encode(o);

  @visibleForTesting
  static bool debugAllowAnyPlatform = false;

  bool get appUpdateSupportedOrTest =>
      debugAllowAnyPlatform || appUpdateSupported;

  Future<void> refresh() async {
    final offer = state.offer;
    if (offer == null || isClosed) return;
    final UpdateProgress p;
    try {
      p = await _updater.progress(offer);
    } catch (e) {
      if (!isClosed) {
        emit(state.copyWith(error: 'Status unduhan tidak terbaca: $e'));
      }
      return;
    }
    if (isClosed) return;
    // Unduhan gagal sementara pengguna memang menunggu: ulangi sendiri,
    // bertahap, dan BERHENTI setelah `maxRetry`.
    if (p.phase == UpdatePhase.failed &&
        _bolehUlangOtomatis &&
        _timerUlang == null &&
        _percobaan < _jeda.length) {
      emit(state.copyWith(progress: p));
      _stopPolling();
      _jadwalkanUlang();
      return;
    }
    // Jatah percobaan dipulihkan hanya oleh KEMAJUAN NYATA, bukan status
    // `running` (DownloadManager running sejak mengantre, sebelum byte pertama).
    if (p.phase == UpdatePhase.downloaded ||
        p.phase == UpdatePhase.ready ||
        (p.phase == UpdatePhase.downloading && p.received > 0)) {
      _percobaan = 0;
    }
    emit(
      state.copyWith(
        progress: p,
        // Gagal tanpa ulang terjadwal = jatah habis: jangan biarkan indikator
        // "mencoba lagi (4/4)" berputar padahal tidak ada yang dijadwalkan.
        retryAttempt:
            state.retrying &&
                (p.phase != UpdatePhase.failed || _timerUlang == null)
            ? 0
            : null,
      ),
    );
    if (p.phase == UpdatePhase.downloading) {
      _timer ??= Timer.periodic(_pollEvery, (_) => refresh());
    } else {
      _stopPolling();
      if (p.phase == UpdatePhase.downloaded && _pasangSesudahUnduh) {
        if (_foreground) {
          _pasangSesudahUnduh = false;
          await install();
        }
        // Di latar belakang: dipasang saat aplikasi kembali (didChange…).
      }
    }
  }

  void _stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  void _jadwalkanUlang() {
    final jeda = _jeda[_percobaan];
    _percobaan++;
    _timerUlang?.cancel();
    emit(state.copyWith(retryAttempt: _percobaan, clearError: true));
    _timerUlang = Timer(jeda, () async {
      _timerUlang = null;
      final saved = state.offer;
      if (isClosed || !_bolehUlangOtomatis || saved == null) return;
      try {
        final offer = await _tawaranTerkini(saved);
        if (offer == null || isClosed || !_bolehUlangOtomatis) return;
        await _updater.start(offer);
      } catch (e) {
        _bolehUlangOtomatis = false;
        if (!isClosed) emit(state.copyWith(error: _pesan(e), retryAttempt: 0));
        return;
      }
      await refresh();
    });
  }

  /// Ketuk "Unduh & pasang".
  Future<void> downloadAndInstall() async {
    final offer = state.offer;
    if (offer == null) return;
    emit(state.copyWith(clearError: true, needsPermission: false));
    switch (state.progress.phase) {
      case UpdatePhase.ready:
      case UpdatePhase.downloaded:
        await install();
        return;
      case UpdatePhase.downloading:
        _pasangSesudahUnduh = true;
        return;
      case UpdatePhase.idle:
      case UpdatePhase.failed:
        try {
          _pasangSesudahUnduh = true;
          _bolehUlangOtomatis = true;
          _percobaan = 0;
          _timerUlang?.cancel();
          _timerUlang = null;
          final terkini = state.progress.phase == UpdatePhase.failed
              ? await _tawaranTerkini(offer)
              : offer;
          if (terkini == null) {
            _pasangSesudahUnduh = false;
            return;
          }
          await _updater.start(terkini);
        } catch (e) {
          _pasangSesudahUnduh = false;
          if (!isClosed) emit(state.copyWith(error: _pesan(e)));
          return;
        }
        await refresh();
    }
  }

  static String _pesan(Object e) => switch (e) {
    UpdateException(:final message) => message,
    FileSystemException() =>
      'Berkas pembaruan tidak bisa ditulis — kosongkan ruang penyimpanan HP, '
          'lalu coba lagi.',
    _ => 'Pembaruan gagal: $e',
  };

  Future<void> install() async {
    final offer = state.offer;
    if (offer == null || isClosed || state.busy) return;
    emit(state.copyWith(busy: true, clearError: true));
    try {
      final apk = await _updater.verify(offer);
      final started = await _updater.install(apk);
      if (isClosed) return;
      emit(
        state.copyWith(
          needsPermission: !started,
          progress: UpdateProgress(
            UpdatePhase.ready,
            received: offer.size,
            total: offer.size,
          ),
        ),
      );
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(error: _pesan(e)));
      await refresh();
    } finally {
      if (!isClosed) emit(state.copyWith(busy: false));
    }
  }

  Future<void> cancel() async {
    _pasangSesudahUnduh = false;
    _bolehUlangOtomatis = false;
    _percobaan = 0;
    _timerUlang?.cancel();
    _timerUlang = null;
    _stopPolling();
    if (!isClosed) emit(state.copyWith(retryAttempt: 0));
    await _updater.cancel();
    await refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground || isClosed) return;
    // Kembali dari latar belakang / dari halaman izin: unduhan mungkin sudah
    // selesai, dan Timer ikut tertahan selama aplikasi tidak tampil.
    unawaited(() async {
      await refresh();
      await check(force: false);
    }());
  }

  @override
  Future<void> close() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _timerUlang?.cancel();
    return super.close();
  }
}

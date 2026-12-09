import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/update/app_update.dart';
import 'package:masjid_app/core/update/app_updater.dart';
import 'package:masjid_app/presentation/blocs/update/update_cubit.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakePlatform implements UpdaterPlatform {
  FakePlatform(this.dir);
  final Directory dir;
  final Map<int, DownloadState> downloads = {};
  final List<String> enqueued = [];
  final List<String> installed = [];
  String installResult = 'started';
  int _next = 1;

  @override
  Future<String> updatesDir() async => dir.path;

  @override
  Future<int> enqueue({
    required String url,
    required String fileName,
    required String title,
  }) async {
    enqueued.add(url);
    final id = _next++;
    downloads[id] = const DownloadState(
      status: DownloadState.running,
      downloaded: 10,
      total: 100,
    );
    return id;
  }

  /// Simulasi DownloadManager selesai: menulis berkas lalu status sukses.
  void finish(int id, String fileName, List<int> bytes) {
    File('${dir.path}/$fileName').writeAsBytesSync(bytes);
    downloads[id] = DownloadState(
      status: DownloadState.successful,
      downloaded: bytes.length,
      total: bytes.length,
    );
  }

  @override
  Future<DownloadState?> query(int id) async => downloads[id];

  @override
  Future<void> remove(List<int> ids) async {
    for (final id in ids) {
      downloads.remove(id);
    }
  }

  @override
  Future<String> install(String path) async {
    installed.add(path);
    return installResult;
  }
}

class FakeFeed implements UpdateFeed {
  UpdateOffer? offer;
  Object? error;
  int calls = 0;

  @override
  Future<UpdateOffer?> fetch() async {
    calls++;
    if (error != null) throw error!;
    return offer;
  }
}

final _bytes = utf8.encode('apk-palsu-untuk-uji');
final _sha = sha256.convert(_bytes).toString();

UpdateOffer offer({int code = 2010, String? sha, int? size, String? url}) =>
    UpdateOffer(
      versionName: '1.0.5',
      versionCode: code,
      url: url ?? 'https://github.com/o/r/releases/download/klien-abc/a.apk',
      sha256: sha ?? _sha,
      size: size ?? _bytes.length,
    );

Map<String, Object?> json({Map<String, Object?> extra = const {}}) => {
  'version_name': '1.0.5',
  'version_code': 2010,
  'url': 'https://github.com/o/r/releases/download/klien-abc/a.apk',
  'sha256': _sha,
  'size': 19,
  'notes': ' Perbaikan ',
  ...extra,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UpdateOffer.fromJson', () {
    test('menerima tawaran valid dan merapikan catatan', () {
      final o = UpdateOffer.fromJson(json())!;
      expect(o.label, '1.0.5+2010');
      expect(o.notes, 'Perbaikan');
      expect(o.minVersionCode, 0);
      expect(UpdateOffer.fromJsonString(UpdateOffer.encode(o)), o);
    });

    test('menolak tawaran tidak aman atau rusak', () {
      expect(UpdateOffer.fromJson(null), isNull);
      expect(
        UpdateOffer.fromJson(json(extra: {'url': 'http://x/a.apk'})),
        isNull,
      );
      expect(UpdateOffer.fromJson(json(extra: {'sha256': 'abc'})), isNull);
      expect(UpdateOffer.fromJson(json(extra: {'sha256': 'G' * 64})), isNull);
      expect(UpdateOffer.fromJson(json(extra: {'size': 0})), isNull);
      expect(UpdateOffer.fromJson(json(extra: {'version_code': 0})), isNull);
      expect(UpdateOffer.fromJson(json(extra: {'version_code': 1.5})), isNull);
      expect(UpdateOffer.fromJsonString('bukan json'), isNull);
    });

    test('minimum modul rusak dibuang satu per satu, bukan tawarannya', () {
      final o = UpdateOffer.fromJson(
        json(
          extra: {
            'min_version_code': 2000,
            'module_min': {
              'qurban': {'code': 2010, 'name': '1.0.5'},
              'kas': {'code': -1},
              'BUKAN': {'code': 5},
              'kegiatan': 'x',
            },
          },
        ),
      )!;
      expect(o.moduleMin.keys, ['qurban']);
      expect(o.minVersionCode, 2000);
    });

    test('wajib per modul dan wajib umum mengikuti versi terpasang', () {
      final o = UpdateOffer.fromJson(
        json(
          extra: {
            'min_version_code': 2005,
            'module_min': {
              'qurban': {'code': 2010, 'name': '1.0.5'},
              'kas': {'code': 2003, 'name': '1.0.2'},
            },
          },
        ),
      )!;
      const lama = AppVersion('1.0.4', 2004);
      expect(o.isMandatoryFor(lama), isTrue);
      expect(o.requiredModules(lama).map((e) => e.key), ['qurban']);
      expect(o.requiredModules(const AppVersion('1.0.5', 2010)), isEmpty);
      expect(o.isMandatoryFor(const AppVersion('', 0)), isFalse);
    });
  });

  group('alamat pengumuman', () {
    test('klien = ref project Supabase', () {
      expect(
        updateClientId('https://dtruttjnezblhotkjfxm.supabase.co'),
        'dtruttjnezblhotkjfxm',
      );
      expect(updateClientId('bukan url'), isNull);
      expect(
        updateManifestUri(repo: 'onsyi/apk', clientId: 'abc').toString(),
        'https://github.com/onsyi/apk/releases/download/klien-abc/update.json',
      );
      expect(updateManifestUri(repo: '', clientId: 'abc'), isNull);
      expect(updateManifestUri(repo: 'a/b', clientId: null), isNull);
    });
  });

  group('AppUpdater (DownloadManager)', () {
    late Directory dir;
    late FakePlatform platform;
    late SharedPreferences prefs;
    late AppUpdater updater;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('upd');
      platform = FakePlatform(dir);
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      updater = AppUpdater(prefs, platform: platform);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('start berulang tidak memulai ulang unduhan yang berjalan', () async {
      await updater.start(offer());
      await updater.start(offer());
      expect(platform.enqueued, hasLength(1));
      final p = await updater.progress(offer());
      expect(p.phase, UpdatePhase.downloading);
      expect(p.fraction, isNotNull);
    });

    test('selesai → verifikasi SHA → siap; berkas dipakai ulang', () async {
      await updater.start(offer());
      platform.finish(1, 'update-2010.apk', _bytes);
      expect((await updater.progress(offer())).phase, UpdatePhase.downloaded);
      final apk = await updater.verify(offer());
      expect(apk.existsSync(), isTrue);
      expect(prefs.getString(AppUpdater.jobKey), isNull);
      // "Pasang lagi": tidak ada unduhan baru, langsung siap.
      expect((await updater.progress(offer())).phase, UpdatePhase.ready);
      await updater.start(offer());
      expect(platform.enqueued, hasLength(1));
    });

    test('SHA salah: berkas dihapus dan galat jelas', () async {
      await updater.start(offer());
      platform.finish(1, 'update-2010.apk', utf8.encode('rusak'));
      await expectLater(
        updater.verify(offer()),
        throwsA(isA<UpdateException>()),
      );
      expect(File('${dir.path}/update-2010.apk').existsSync(), isFalse);
      expect((await updater.progress(offer())).phase, UpdatePhase.idle);
    });

    test(
      'unduhan gagal/dihapus pengguna dilaporkan gagal, bisa diulang',
      () async {
        await updater.start(offer());
        platform.downloads.remove(1);
        expect((await updater.progress(offer())).phase, UpdatePhase.failed);
        await updater.start(offer());
        expect(platform.enqueued, hasLength(2));
      },
    );

    test('unduhan ditahan jaringan dilaporkan menunggu, bukan gagal', () async {
      await updater.start(offer());
      platform.downloads[1] = const DownloadState(
        status: DownloadState.paused,
        downloaded: 5,
      );
      final p = await updater.progress(offer());
      expect(p.phase, UpdatePhase.downloading);
      expect(p.waitingNetwork, isTrue);
    });

    test(
      'cleanupExcept membuang APK versi lain, mempertahankan yang cocok',
      () async {
        File('${dir.path}/update-111.apk').writeAsStringSync('x');
        File('${dir.path}/update-1111.apk').writeAsStringSync('x');
        File('${dir.path}/lain.txt').writeAsStringSync('x');
        await updater.cleanupExcept(1111);
        expect(File('${dir.path}/update-111.apk').existsSync(), isFalse);
        expect(File('${dir.path}/update-1111.apk').existsSync(), isTrue);
        expect(File('${dir.path}/lain.txt').existsSync(), isTrue);
      },
    );
  });

  group('UpdateCubit', () {
    late Directory dir;
    late FakePlatform platform;
    late FakeFeed feed;
    late SharedPreferences prefs;
    late UpdateCubit cubit;

    Future<UpdateCubit> make({int installed = 2005}) async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      return UpdateCubit(
        prefs: prefs,
        feed: feed,
        updater: AppUpdater(prefs, platform: platform),
        readVersion: () async => AppVersion('1.0.4', installed),
        pollEvery: const Duration(hours: 1),
        retryDelays: const [Duration(milliseconds: 1)],
      );
    }

    setUp(() {
      UpdateCubit.debugAllowAnyPlatform = true;
      dir = Directory.systemTemp.createTempSync('cub');
      platform = FakePlatform(dir);
      feed = FakeFeed();
    });
    tearDown(() async {
      await cubit.close();
      UpdateCubit.debugAllowAnyPlatform = false;
      dir.deleteSync(recursive: true);
    });

    test('menampilkan tawaran yang lebih baru dan menyimpannya', () async {
      feed.offer = offer();
      cubit = await make();
      await cubit.start();
      expect(cubit.state.offer, offer());
      expect(prefs.getString(UpdateCubit.offerKey), isNotNull);
    });

    test('versi sama atau lebih lama tidak ditawarkan', () async {
      feed.offer = offer(code: 2005);
      cubit = await make();
      await cubit.start();
      expect(cubit.state.offer, isNull);
    });

    test(
      'tawaran ditarik vendor → hilang; galat jaringan → dipertahankan',
      () async {
        feed.offer = offer();
        cubit = await make();
        await cubit.start();
        feed.error = const SocketException('putus');
        await cubit.check();
        expect(cubit.state.offer, isNotNull);
        feed.error = null;
        feed.offer = null;
        await cubit.check();
        expect(cubit.state.offer, isNull);
        expect(prefs.getString(UpdateCubit.offerKey), isNull);
      },
    );

    test(
      'unduhan tetap berjalan tanpa dialog; dipasang saat app kembali',
      () async {
        feed.offer = offer();
        cubit = await make();
        await cubit.start();
        await cubit.downloadAndInstall();
        expect(cubit.state.progress.phase, UpdatePhase.downloading);
        expect(platform.enqueued, hasLength(1));

        // Pengguna menutup dialog & meminimize aplikasi: tidak ada pembatalan.
        cubit.didChangeAppLifecycleState(AppLifecycleState.paused);
        platform.finish(1, 'update-2010.apk', _bytes);
        await cubit.refresh();
        expect(cubit.state.progress.phase, UpdatePhase.downloaded);
        expect(
          platform.installed,
          isEmpty,
          reason: 'jangan buka penginstal dari latar belakang',
        );
        expect(
          platform.downloads,
          isNotEmpty,
          reason: 'unduhan tidak dibatalkan',
        );

        // Kembali ke aplikasi → penginstal terbuka.
        cubit.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(platform.installed, hasLength(1));
        expect(cubit.state.error, isNull);
      },
    );

    test(
      'belum ada izin pemasangan → needsPermission, bisa dipasang lagi',
      () async {
        feed.offer = offer();
        cubit = await make();
        await cubit.start();
        await cubit.downloadAndInstall();
        platform.finish(1, 'update-2010.apk', _bytes);
        platform.installResult = 'needs_permission';
        await cubit.refresh();
        expect(cubit.state.needsPermission, isTrue);
        platform.installResult = 'started';
        await cubit.downloadAndInstall();
        expect(cubit.state.needsPermission, isFalse);
        expect(platform.installed, hasLength(2));
        expect(
          platform.enqueued,
          hasLength(1),
          reason: 'tidak mengunduh ulang',
        );
      },
    );

    test('unduhan gagal diulang otomatis sesudah pengguna meminta', () async {
      feed.offer = offer();
      cubit = await make();
      await cubit.start();
      await cubit.downloadAndInstall();
      platform.downloads[1] = const DownloadState(
        status: DownloadState.failed,
        reason: 504,
      );
      await cubit.refresh();
      expect(cubit.state.retrying, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(platform.enqueued, hasLength(2));
    });

    test('tanpa permintaan pengguna tidak mengunduh sendiri', () async {
      feed.offer = offer();
      cubit = await make();
      await cubit.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(platform.enqueued, isEmpty);
    });
  });
}

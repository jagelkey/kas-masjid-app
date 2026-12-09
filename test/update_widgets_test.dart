import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/update/app_update.dart';
import 'package:masjid_app/core/update/app_updater.dart';
import 'package:masjid_app/presentation/blocs/update/update_cubit.dart';
import 'package:masjid_app/presentation/widgets/update_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Platform implements UpdaterPlatform {
  _Platform(this.dir);
  final Directory dir;
  int enqueued = 0;
  int removed = 0;

  @override
  Future<String> updatesDir() async => dir.path;
  @override
  Future<int> enqueue({
    required String url,
    required String fileName,
    required String title,
  }) async => ++enqueued;
  @override
  Future<DownloadState?> query(int id) async => const DownloadState(
    status: DownloadState.running,
    downloaded: 50,
    total: 100,
  );
  @override
  Future<void> remove(List<int> ids) async => removed++;
  @override
  Future<String> install(String path) async => 'started';
}

class _Feed implements UpdateFeed {
  @override
  Future<UpdateOffer?> fetch() async => const UpdateOffer(
    versionName: '1.0.5',
    versionCode: 2010,
    url: 'https://github.com/o/r/releases/download/klien-abc/a.apk',
    sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    size: 100,
    notes: 'Perbaikan sinkron',
    moduleMin: {'qurban': ModuleMinimum(code: 2010, name: '1.0.5')},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('menutup lembar pembaruan tidak membatalkan unduhan', (
    tester,
  ) async {
    UpdateCubit.debugAllowAnyPlatform = true;
    addTearDown(() => UpdateCubit.debugAllowAnyPlatform = false);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = Directory.systemTemp.createTempSync('wid');
    addTearDown(() => dir.deleteSync(recursive: true));
    final platform = _Platform(dir);
    final cubit = UpdateCubit(
      prefs: prefs,
      feed: _Feed(),
      updater: AppUpdater(prefs, platform: platform),
      readVersion: () async => const AppVersion('1.0.4', 2005),
      pollEvery: const Duration(hours: 1),
    );
    addTearDown(cubit.close);
    await tester.runAsync(cubit.start);

    await tester.pumpWidget(
      BlocProvider<UpdateCubit>.value(
        value: cubit,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  const UpdateCard(),
                  TextButton(
                    onPressed: () => showUpdateSheet(context),
                    child: const Text('buka'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Pembaruan wajib 1.0.5'), findsOneWidget);

    await tester.tap(find.text('buka'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Qurban (min 1.0.5)'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('update_primary_button')));
    await tester.pump();
    await tester.pump();
    expect(platform.enqueued, 1);
    expect(find.text('Tutup (unduhan lanjut)'), findsOneWidget);

    // Tutup lembar: unduhan tetap tercatat berjalan, tidak dibatalkan.
    await tester.tap(find.text('Tutup (unduhan lanjut)'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('update_primary_button')), findsNothing);
    expect(platform.removed, 0);
    expect(cubit.state.progress.phase, UpdatePhase.downloading);
    expect(find.textContaining('Mengunduh 50%'), findsOneWidget);
    // Hentikan polling sebelum tes berakhir (timer berkala dianggap
    // 'tertunda' oleh flutter_test).
    await tester.runAsync(cubit.close);
  });
}

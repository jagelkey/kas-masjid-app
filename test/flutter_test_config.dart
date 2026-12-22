import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:masjid_app/core/theme/app_theme.dart';

/// Runs before every test file: Indonesian dates as in main.dart, and real
/// fonts. The default test font draws every letter as a wide square, which
/// makes layouts overflow that fit on a device.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('id', null);
  Intl.defaultLocale = 'id';
  AppFonts.testFontFamily = 'Roboto';

  // flutter_tester lives in <sdk>/bin/cache/artifacts/engine/<platform>/.
  final fonts = Directory(
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}'
    '/material_fonts',
  );
  if (fonts.existsSync()) {
    // The capitals in these names differ between Flutter downloads, and Linux
    // (CI) tells them apart.
    final files = {
      for (final file in fonts.listSync().whereType<File>())
        file.uri.pathSegments.last.toLowerCase(): file,
    };
    Future<ByteData> read(String name) async =>
        ByteData.sublistView(await files[name]!.readAsBytes());
    final roboto = FontLoader('Roboto');
    for (final weight in ['regular', 'medium', 'bold']) {
      roboto.addFont(read('roboto-$weight.ttf'));
    }
    await roboto.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(read('materialicons-regular.otf'))).load();
  }

  await testMain();
}

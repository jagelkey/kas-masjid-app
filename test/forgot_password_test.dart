// "Lupa kata sandi?" tidak menjanjikan email: aplikasi menunjukkan siapa yang
// bisa mengganti kata sandi.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

void main() {
  for (final (name, size) in [
    ('phone', const Size(360, 640)),
    ('phone landscape', const Size(740, 360)),
    ('desktop', const Size(1440, 900)),
  ]) {
    testWidgets('the forgotten password help opens and closes ($name)', (
      tester,
    ) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final app = AppHarness(signedIn: false);
      await app.start();
      await tester.pumpWidget(app.app);
      await app.settle(tester);

      await tester.ensureVisible(find.text('Lupa kata sandi?'));
      // Nothing to type first: the old button asked for an e-mail address.
      await tester.tap(find.text('Lupa kata sandi?'));
      await app.settle(tester);

      expect(find.textContaining('Minta admin atau ketua'), findsOneWidget);
      expect(
        find.textContaining('hanya bisa diganti oleh admin'),
        findsOneWidget,
      );
      expect(find.text('Hubungi lewat WhatsApp'), findsOneWidget);
      expect(find.textContaining('dikirim ke email'), findsNothing);

      await tester.tap(find.text('Tutup'));
      await app.settle(tester);

      expect(find.textContaining('Minta admin atau ketua'), findsNothing);
      // A layout overflow anywhere above fails the test by itself.
      await tester.pumpWidget(const SizedBox());
      app.stop();
      await tester.pump(const Duration(seconds: 6));
    });
  }
}

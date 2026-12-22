import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/router/app_router.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';

import 'support/app_harness.dart';

/// Screen sizes from the smallest phone to a large desktop, with the insets a
/// real device has there (status bar, home indicator, notch in landscape).
const _screens = [
  (Size(320, 568), EdgeInsets.only(top: 20)),
  (Size(360, 640), EdgeInsets.only(top: 24, bottom: 48)),
  (Size(390, 844), EdgeInsets.only(top: 47, bottom: 34)),
  (Size(412, 915), EdgeInsets.only(top: 32, bottom: 24)),
  (Size(599, 960), EdgeInsets.only(top: 24)),
  (Size(600, 960), EdgeInsets.only(top: 24, bottom: 24)),
  (Size(768, 1024), EdgeInsets.only(top: 24, bottom: 20)),
  (Size(820, 1180), EdgeInsets.only(top: 24, bottom: 20)),
  (Size(844, 390), EdgeInsets.fromLTRB(47, 0, 47, 21)),
  (Size(667, 375), EdgeInsets.zero),
  (Size(1023, 768), EdgeInsets.zero),
  (Size(1024, 768), EdgeInsets.only(top: 24, bottom: 20)),
  (Size(1180, 820), EdgeInsets.only(top: 24, bottom: 20)),
  (Size(1280, 720), EdgeInsets.zero),
  (Size(1440, 900), EdgeInsets.zero),
  (Size(1920, 1080), EdgeInsets.zero),
];

/// Text that does not scroll must be clear of notches and system bars.
/// Scrolling content may pass underneath them.
Iterable<String> _outsideSafeArea(WidgetTester tester) sync* {
  final view = tester.view;
  final safe = Rect.fromLTRB(
    view.padding.left,
    view.padding.top,
    view.physicalSize.width - view.padding.right,
    view.physicalSize.height - view.padding.bottom,
  ).inflate(0.5);
  for (final element in find.byType(RichText).hitTestable().evaluate()) {
    if (element.findAncestorWidgetOfExactType<Scrollable>() != null) continue;
    final box = element.renderObject! as RenderBox;
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    if (safe.contains(rect.topLeft) && safe.contains(rect.bottomRight)) {
      continue;
    }
    final text = (element.widget as RichText).text.toPlainText();
    yield '"$text" at $rect is outside the safe area $safe';
  }
}

void main() {
  Future<void> check(
    WidgetTester tester,
    String path, {
    Object? Function(AppHarness)? extra,
    Future<void> Function()? act,
    UserRole role = UserRole.admin,
    bool empty = false,
    bool signedIn = true,
    double keyboard = 0,
  }) async {
    final harness = AppHarness(role: role, empty: empty, signedIn: signedIn);
    await harness.start();
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final problems = <String>[];
    for (final scale in [1.0, 1.3]) {
      for (final (size, insets) in _screens) {
        tester.view.physicalSize = size;
        final padding = FakeViewPadding(
          left: insets.left,
          top: insets.top,
          right: insets.right,
          bottom: insets.bottom,
        );
        tester.view.padding = padding;
        tester.view.viewPadding = padding;
        if (keyboard > 0) {
          // The keyboard covers the system bar at the bottom.
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          tester.view.padding = FakeViewPadding(
            left: insets.left,
            top: insets.top,
            right: insets.right,
          );
        }
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        final where =
            '$path at ${size.width.toInt()}x${size.height.toInt()} x$scale';
        await tester.pumpWidget(harness.app);
        await harness.open(tester, path, extra: extra?.call(harness));
        expect(
          appRouter.routerDelegate.currentConfiguration.uri.path,
          path,
          reason: 'the page did not open',
        );
        if (act != null) {
          await act();
          await harness.settle(tester);
        }
        for (
          Object? error = tester.takeException();
          error != null;
          error = tester.takeException()
        ) {
          problems.add('$where: ${'$error'.split('\n').take(4).join(' ')}');
        }
        for (final text in _outsideSafeArea(tester)) {
          problems.add('$where: $text');
        }
        // A fresh tree per size: nothing may depend on having been resized.
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      }
    }
    harness.stop();
    expect(problems, isEmpty, reason: problems.join('\n'));
  }

  const plain = [
    '/',
    '/transactions',
    '/transactions/add',
    '/activities',
    '/activities/add',
    '/qurban',
    '/qurban/packages',
    '/qurban/participant/add',
    '/settings',
    '/settings/edit-profile',
    '/settings/users',
    '/settings/audit-logs',
    '/settings/sync',
  ];
  for (final path in plain) {
    testWidgets('$path fits every screen', (t) => check(t, path));
  }
  for (final path in const [
    '/',
    '/transactions',
    '/activities',
    '/qurban',
    '/qurban/packages',
    '/settings/users',
    '/settings/audit-logs',
    '/settings/sync',
  ]) {
    testWidgets(
      '$path without data fits every screen',
      (t) => check(t, path, empty: true),
    );
  }
  for (final path in const ['/', '/transactions', '/qurban', '/settings']) {
    testWidgets(
      '$path for a viewer fits every screen',
      (t) => check(t, path, role: UserRole.viewer),
    );
  }

  for (final path in const ['/login', '/register-mosque']) {
    testWidgets(
      '$path fits every screen',
      (t) => check(t, path, signedIn: false),
    );
  }
  for (final path in const [
    '/transactions/add',
    '/activities/add',
    '/qurban/participant/add',
    '/settings/edit-profile',
  ]) {
    testWidgets(
      '$path with the keyboard open fits every screen',
      (t) => check(t, path, keyboard: 260),
    );
  }
  testWidgets(
    '/login with the keyboard open fits every screen',
    (t) => check(t, '/login', signedIn: false, keyboard: 260),
  );

  testWidgets(
    'participant detail fits every screen',
    (t) => check(
      t,
      '/qurban/participant/detail',
      extra: (h) => h.qurban.progress.first,
    ),
  );
  testWidgets(
    'participant form fits every screen',
    (t) => check(
      t,
      '/qurban/participant/edit',
      extra: (h) => h.qurban.progress.first.participant,
    ),
  );
  testWidgets(
    'payment form fits every screen',
    (t) => check(
      t,
      '/qurban/payment/add',
      extra: (h) => h.qurban.progress.first.participant,
    ),
  );

  Finder inkWithText(String text) => find.textContaining(text).hitTestable();

  testWidgets('transaction detail fits every screen', (t) async {
    await check(
      t,
      '/transactions',
      act: () async {
        final row = find.textContaining('Kotak infak Jumat');
        for (var i = 0; i < 20 && row.hitTestable().evaluate().isEmpty; i++) {
          await t.drag(find.byType(CustomScrollView), const Offset(0, -60));
          await t.pump();
        }
        await t.tap(row.first);
      },
    );
  });
  testWidgets('user form fits every screen', (t) async {
    await check(
      t,
      '/settings/users',
      act: () async {
        final button = inkWithText('Tambah pengguna');
        await t.tap(
          button.evaluate().isNotEmpty
              ? button.first
              : find.byType(FloatingActionButton),
        );
      },
    );
  });
  testWidgets('package form fits every screen', (t) async {
    await check(
      t,
      '/qurban/packages',
      act: () async {
        final button = inkWithText('Tambah paket');
        await t.tap(
          button.evaluate().isNotEmpty
              ? button.first
              : find.byType(FloatingActionButton),
        );
      },
    );
  });
}

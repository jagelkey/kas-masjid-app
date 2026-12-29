import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/router/app_router.dart';
import 'package:masjid_app/domain/entities/transaction.dart' show SyncStatus;
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';

import 'support/app_harness.dart';

const _phone = Size(390, 844);
const _tablet = Size(820, 1180);
const _desktop = Size(1440, 900);

void main() {
  late AppHarness harness;

  Future<void> launch(
    WidgetTester tester,
    Size size, {
    UserRole role = UserRole.admin,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    harness = AppHarness(role: role);
    await harness.start();
    await tester.pumpWidget(harness.app);
    await harness.settle(tester);
  }

  Finder field(String label) => find.descendant(
    of: find.widgetWithText(AppTextField, label),
    matching: find.byType(TextFormField),
  );
  String path() =>
      appRouter.routerDelegate.currentConfiguration.last.matchedLocation;

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await harness.settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    harness.stop();
    await tester.pump(const Duration(seconds: 6));
  }

  testWidgets('phones navigate with the bottom bar, forms hide it', (t) async {
    await launch(t, _phone);
    await tap(t, find.text('Kas'));
    expect(path(), '/transactions');
    await tap(t, find.byType(FloatingActionButton));
    expect(path(), '/transactions/add');
    expect(find.text('Pengaturan'), findsNothing);
    await tap(t, find.byTooltip('Kembali'));
    expect(path(), '/transactions');
    expect(find.text('Pengaturan'), findsOneWidget);
    await close(t);
  });

  testWidgets('larger screens keep the menu next to a form', (t) async {
    for (final size in [_tablet, _desktop]) {
      await launch(t, size);
      await harness.open(t, '/transactions/add');
      expect(find.text('Pengaturan'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      await close(t);
    }
  });

  testWidgets('a viewer is not offered any changes', (t) async {
    await launch(t, _desktop, role: UserRole.viewer);
    for (final (route, action) in [
      ('/transactions', 'Catat transaksi'),
      ('/activities', 'Tambah kegiatan'),
      ('/qurban', 'Tambah peserta'),
      ('/settings', 'Log aktivitas'),
    ]) {
      await harness.open(t, route);
      expect(find.text(action), findsNothing, reason: route);
    }
    await close(t);
  });

  testWidgets('recording a transaction saves the typed amount', (t) async {
    await launch(t, _phone);
    await harness.open(t, '/transactions/add');
    await tap(t, find.text('Simpan transaksi'));
    expect(harness.transactions.added, isEmpty);

    await t.enterText(field('Nominal'), '1250000');
    await t.pump();
    expect(find.text('1.250.000'), findsOneWidget);
    expect(
      find.text('Satu juta dua ratus lima puluh ribu rupiah'),
      findsOneWidget,
    );
    final category = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is AppChipsField && w.label == 'Kategori',
      ),
      matching: find.byType(AppChoiceChip),
    );
    await tap(t, category.first);
    await tap(t, find.text('Simpan transaksi'));
    expect(harness.transactions.added.single.amount, 1250000);
    expect(path(), '/transactions');
    await close(t);
  });

  testWidgets('a participant gets the amount of the chosen package', (t) async {
    await launch(t, _tablet);
    await harness.open(t, '/qurban/participant/add');
    await t.enterText(field('Nama peserta'), 'Nur Halimah');
    await tap(t, find.text('Sapi 1/7'));
    // Inactive packages are not offered.
    expect(find.text('Sapi 1/7 premium'), findsNothing);
    await tap(t, find.text('Simpan peserta'));
    final saved = harness.qurban.addedParticipants.single;
    expect(saved.name, 'Nur Halimah');
    expect(saved.monthlyAmount, 350000);
    expect(saved.totalMonths, 10);
    await close(t);
  });

  testWidgets('an own amount replaces the package', (t) async {
    await launch(t, _phone);
    await harness.open(t, '/qurban/participant/add');
    await t.enterText(field('Nama peserta'), 'Nur Halimah');
    await tap(t, find.text('Kambing'));
    await tap(t, find.text('Nominal lain'));
    await t.enterText(field('Nominal per bulan'), '275000');
    await tap(t, find.text('Simpan peserta'));
    expect(harness.qurban.addedParticipants.single.monthlyAmount, 275000);
    await close(t);
  });

  testWidgets('a payment can settle the arrears but not exceed the debt', (
    t,
  ) async {
    await launch(t, _phone);
    // Three of ten months paid, two overdue, 350.000 each.
    final participant = harness.qurban.progress.first.participant;
    await harness.open(t, '/qurban/payment/add', extra: participant);

    await t.enterText(field('Nominal pembayaran'), '2450001');
    await tap(t, find.text('Simpan pembayaran'));
    expect(find.textContaining('Melebihi sisa tagihan'), findsOneWidget);
    expect(harness.qurban.addedPayments, isEmpty);

    await tap(t, find.textContaining('Lunasi tunggakan'));
    await tap(t, find.text('Simpan pembayaran'));
    expect(harness.qurban.addedPayments.single.amount, 700000);
    expect(harness.qurban.addedPayments.single.participantId, 1);
    await close(t);
  });

  testWidgets('participants with payments cannot be deleted', (t) async {
    await launch(t, _phone);
    await harness.open(
      t,
      '/qurban/participant/detail',
      extra: harness.qurban.progress.first,
    );
    await tap(t, find.byTooltip('Hapus peserta'));
    expect(find.textContaining('tidak bisa dihapus'), findsOneWidget);
    expect(find.text('Hapus peserta ini?'), findsNothing);
    await close(t);
  });

  testWidgets('a package is saved from its form', (t) async {
    await launch(t, _desktop);
    await harness.open(t, '/qurban/packages');
    await tap(t, find.text('Tambah paket'));
    await tap(t, find.text('Simpan paket'));
    expect(find.text('Nama paket tidak boleh kosong'), findsOneWidget);
    await t.enterText(field('Nama paket'), 'Domba');
    await t.enterText(field('Nominal per bulan'), '280000');
    await tap(t, find.text('Simpan paket'));
    expect(harness.qurban.addedPackages.single.name, 'Domba');
    expect(harness.qurban.addedPackages.single.monthlyAmount, 280000);
    expect(find.text('Simpan paket'), findsNothing);
    await close(t);
  });

  testWidgets('signing out warns about unsent changes', (t) async {
    await launch(t, _phone);
    await harness.open(t, '/settings');
    await tap(t, find.text('Keluar dari akun'));
    expect(
      find.textContaining('perubahan belum terkirim ke server'),
      findsOneWidget,
    );
    expect(find.text('Tetap keluar'), findsOneWidget);
    await tap(t, find.byTooltip('Tutup'));
    expect(path(), '/settings');
    await close(t);
  });

  testWidgets('saving the mosque profile keeps its record', (t) async {
    await launch(t, _tablet);
    await harness.open(t, '/settings');
    await tap(t, find.widgetWithText(AppActionTile, 'Masjid Al-Ikhlas'));
    await t.enterText(field('Nama masjid'), 'Masjid An-Nur');
    await tap(t, find.text('Simpan'));
    expect(harness.profiles.saved.single.name, 'Masjid An-Nur');
    expect(harness.profiles.saved.single.id, 1);
    await close(t);
  });

  testWidgets('your own role is locked and other users can be removed', (
    t,
  ) async {
    await launch(t, _desktop);
    await harness.open(t, '/settings/users');
    await tap(t, find.byTooltip('Ubah Fajar Nugraha'));
    expect(find.text('Peran akun sendiri tidak bisa diubah.'), findsOneWidget);
    expect(find.text('Hapus'), findsNothing);
    await tap(t, find.byTooltip('Tutup'));

    await tap(t, find.byTooltip('Ubah Hasan Basri'));
    await tap(t, find.text('Hapus'));
    expect(harness.users.deleted, isEmpty);
    await tap(t, find.text('Hapus pengguna'));
    expect(harness.users.deleted, [3]);
    await close(t);
  });

  Finder chip(String role) => find.widgetWithText(AppChoiceChip, role);

  testWidgets('a ketua cannot touch accounts with cash access', (t) async {
    await launch(t, _desktop, role: UserRole.ketua);
    // As pulled from the server (the harness row is otherwise still unsent).
    harness.users.rows = [
      for (final u in harness.users.rows) u.copyWith(syncStatus: 0),
    ];
    await harness.open(t, '/settings/users');
    final withCash = harness.users.rows.where(
      (u) => u.role == 'admin' || u.role == 'bendahara',
    );
    expect(withCash.map((u) => u.role).toSet(), {'admin', 'bendahara'});
    for (final user in withCash) {
      expect(find.byTooltip('Ubah ${user.fullName}'), findsNothing);
    }

    // Nor hand out either role.
    await tap(t, find.byTooltip('Ubah Hasan Basri'));
    expect(chip('Sekretaris'), findsOneWidget);
    expect(chip('Bendahara'), findsNothing);
    expect(chip('Admin'), findsNothing);
    await close(t);
  });

  testWidgets('a ketua can still remove an account that was never sent', (
    t,
  ) async {
    await launch(t, _desktop, role: UserRole.ketua);
    await harness.open(t, '/settings/users');
    final unsent = harness.users.rows.firstWhere((u) => u.role == 'bendahara');
    expect(unsent.syncStatus, SyncStatus.pendingCreate.index);
    expect(find.byTooltip('Ubah ${unsent.fullName}'), findsOneWidget);
    await close(t);
  });

  testWidgets('an admin manages accounts with cash access', (t) async {
    await launch(t, _desktop, role: UserRole.admin);
    await harness.open(t, '/settings/users');
    await tap(t, find.byTooltip('Ubah Hasan Basri'));
    expect(chip('Bendahara'), findsOneWidget);
    expect(chip('Admin'), findsOneWidget);
    await close(t);
  });
}

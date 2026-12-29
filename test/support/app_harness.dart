import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:drift/drift.dart'
    show DatabaseConnection, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/router/app_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/update/app_update.dart';
import 'package:masjid_app/core/update/app_updater.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart'
    show AppDatabase, TransactionsCompanion;
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/domain/entities/activity.dart';
import 'package:masjid_app/domain/entities/audit_log.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/domain/entities/user.dart';
import 'package:masjid_app/domain/repositories/activity_repository.dart';
import 'package:masjid_app/domain/repositories/audit_log_repository.dart';
import 'package:masjid_app/domain/repositories/mosque_profile_repository.dart';
import 'package:masjid_app/domain/repositories/qurban_repository.dart';
import 'package:masjid_app/domain/repositories/transaction_repository.dart';
import 'package:masjid_app/domain/repositories/user_repository.dart';
import 'package:masjid_app/presentation/blocs/activity/activity_bloc.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';
import 'package:masjid_app/presentation/blocs/update/update_cubit.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The whole app (real router, shell, pages and blocs) on made-up data and
/// without a server.
class AppHarness {
  AppHarness({
    this.role = UserRole.admin,
    this.empty = false,
    this.signedIn = true,
  });

  final bool signedIn;

  final UserRole role;

  /// A freshly set up mosque: nothing recorded yet.
  final bool empty;

  late final AppDatabase db;
  late final Widget app;
  final auth = _AuthBloc();
  final sync = _SyncCubit();
  final transactions = FakeTransactions();
  final activities = FakeActivities();
  final qurban = FakeQurban();
  final users = FakeUsers();
  final profiles = FakeProfiles();
  late final _blocs = [
    TransactionBloc(transactions)..add(LoadTransactions()),
    ActivityBloc(activities)..add(LoadActivities()),
    QurbanBloc(qurban)..add(LoadQurban()),
    ProfileBloc(profiles)..add(LoadProfile()),
  ];
  late final UpdateCubit _update;

  Future<void> start() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final getIt = GetIt.I;
    await getIt.reset();
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    if (empty) {
      transactions.rows = [];
      activities.rows = [];
      qurban
        ..packages = []
        ..progress = [];
      users.rows = [];
    } else {
      await _seedQueue();
    }
    getIt
      ..registerSingleton<AppDatabase>(db)
      ..registerSingleton<UserRepository>(users)
      ..registerSingleton<MosqueProfileRepository>(profiles)
      ..registerSingleton<AuditLogRepository>(FakeLogs(empty ? [] : _logs))
      ..registerSingleton<AuthLocalDatasource>(_LocalAuth());

    final session = AuthOffline(
      LocalUser(
        id: 'u1',
        email: 'fajar@contoh.id',
        role: role,
        metadata: {'full_name': 'Fajar Nugraha', 'username': 'fajar_nugraha'},
      ),
    );
    whenListen(
      auth,
      const Stream<AuthState>.empty(),
      initialState: signedIn ? session : Unauthenticated(),
    );
    whenListen(
      sync,
      const Stream<SyncState>.empty(),
      initialState: const SyncState(),
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    _update = UpdateCubit(
      prefs: prefs,
      feed: _Feed(),
      updater: AppUpdater(prefs),
      readVersion: () async => const AppVersion('1.0.7', 2008),
    );
    globalAuthNotifier
      ..setRole(signedIn ? role : null)
      ..setOffline(signedIn);
    // The router is a top-level singleton; start each test at the front door.
    appRouter.go(signedIn ? '/' : '/login');

    app = MultiBlocProvider(
      providers: [
        BlocProvider<AuthBloc>.value(value: auth),
        BlocProvider<SyncCubit>.value(value: sync),
        BlocProvider<UpdateCubit>.value(value: _update),
        BlocProvider.value(value: _blocs[0] as TransactionBloc),
        BlocProvider.value(value: _blocs[1] as ActivityBloc),
        BlocProvider.value(value: _blocs[2] as QurbanBloc),
        BlocProvider.value(value: _blocs[3] as ProfileBloc),
      ],
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        routerConfig: appRouter,
        locale: const Locale('id'),
        supportedLocales: const [Locale('id')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
      ),
    );
  }

  /// Not awaited: inside a widget test time only moves when the test pumps, so
  /// closing would never finish.
  void stop() {
    for (final bloc in _blocs) {
      unawaited(Future.value(bloc.close()));
    }
    unawaited(_update.close());
    unawaited(db.close());
  }

  /// Opens [path] on top of its parent, the way the app itself gets there.
  Future<void> open(WidgetTester tester, String path, {Object? extra}) async {
    appRouter.go(path, extra: extra);
    await settle(tester);
  }

  /// pumpAndSettle would wait forever for a spinner; a bounded number of
  /// frames is enough for the streams and page transitions.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> _seedQueue() async {
    await db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            type: TransactionType.expense,
            amount: 850000,
            category: 'Perawatan',
            date: DateTime.now(),
            syncStatus: const Value(SyncStatus.pendingCreate),
            syncError: const Value('Akun ini tidak punya izin mencatat kas.'),
          ),
        );
  }
}

class _AuthBloc extends MockBloc<AuthEvent, AuthState> implements AuthBloc {}

class _SyncCubit extends MockCubit<SyncState> implements SyncCubit {}

class _LocalAuth extends Fake implements AuthLocalDatasource {}

class _Feed implements UpdateFeed {
  @override
  Future<UpdateOffer?> fetch() async => null;
}

final _now = DateTime.now();
DateTime _day(int offset, [int hour = 9, int minute = 0]) =>
    DateTime(_now.year, _now.month, _now.day + offset, hour, minute);

class FakeTransactions implements TransactionRepository {
  final added = <Transaction>[];
  final deleted = <int>[];
  List<Transaction> rows = [
    for (final (i, (type, amount, category, note)) in const [
      (TransactionType.income, 2450000.0, 'Infak', 'Kotak infak Jumat'),
      (TransactionType.expense, 850000.0, 'Perawatan', 'Servis pompa air'),
      (TransactionType.income, 125000000.0, 'Donasi', 'Renovasi tempat wudu'),
      (TransactionType.expense, 325000.0, 'Listrik', null),
      (
        TransactionType.expense,
        1250000.0,
        'Honor',
        'Honor imam, muazin, dan petugas kebersihan bulan ini termasuk lembur',
      ),
      (TransactionType.income, 250000.0, 'Qurban', 'Cicilan Ahmad Fauzi'),
    ].indexed)
      Transaction(
        id: i + 1,
        type: type,
        amount: amount,
        category: category,
        description: note,
        // Always inside the current month, which the list shows by default.
        date: DateTime(_now.year, _now.month, i < 2 ? _now.day : 1, 10, i),
        source: category == 'Qurban'
            ? TransactionSource.qurban
            : TransactionSource.manual,
        syncStatus: i == 1 ? SyncStatus.pendingCreate : SyncStatus.synced,
      ),
  ];

  @override
  Stream<List<Transaction>> watchTransactions({
    DateTimeRange? dateRange,
    TransactionType? type,
    String? category,
  }) => Stream.value(rows);
  @override
  Future<List<Transaction>> getTransactions() async => rows;
  @override
  Future<void> addTransaction(Transaction t) async => added.add(t);
  @override
  Future<void> updateTransaction(Transaction t) async {}
  @override
  Future<void> deleteTransaction(int id) async => deleted.add(id);

  double _sum(TransactionType type) =>
      rows.where((t) => t.type == type).fold(0, (sum, t) => sum + t.amount);
  @override
  Future<double> getTotalBalance() async =>
      _sum(TransactionType.income) - _sum(TransactionType.expense);
  @override
  Future<double> getIncomeThisMonth() async => _sum(TransactionType.income);
  @override
  Future<double> getExpenseThisMonth() async => _sum(TransactionType.expense);
}

class FakeActivities implements ActivityRepository {
  final added = <Activity>[];
  List<Activity> rows = [
    Activity(
      id: 1,
      title: 'Pengajian rutin malam Rabu bersama jamaah dan warga sekitar',
      type: 'Pengajian',
      date: _day(1, 19, 30),
      picName: 'Ust. Hasan Basri',
      description: 'Kajian kitab, dilanjutkan tanya jawab.',
      syncStatus: SyncStatus.synced,
    ),
    Activity(
      id: 2,
      title: 'Rapat pengurus',
      type: 'Rapat',
      date: _day(4, 20),
      picName: 'Fajar Nugraha',
    ),
    Activity(
      id: 3,
      title: 'Kerja bakti',
      type: 'Sosial',
      date: _day(-6, 7),
      syncStatus: SyncStatus.synced,
    ),
  ];

  @override
  Stream<List<Activity>> watchActivities() => Stream.value(rows);
  @override
  Future<List<Activity>> getActivities() async => rows;
  @override
  Future<void> addActivity(Activity a) async => added.add(a);
  @override
  Future<void> updateActivity(Activity a) async {}
  @override
  Future<void> deleteActivity(int id) async {}
}

class FakeQurban implements QurbanRepository {
  final addedParticipants = <QurbanParticipant>[];
  final addedPayments = <QurbanPayment>[];
  final addedPackages = <QurbanPackage>[];

  List<QurbanPackage> packages = const [
    QurbanPackage(
      id: 1,
      name: 'Kambing',
      monthlyAmount: 300000,
      syncStatus: SyncStatus.synced,
    ),
    QurbanPackage(
      id: 2,
      name: 'Sapi 1/7',
      monthlyAmount: 350000,
      syncStatus: SyncStatus.synced,
    ),
    QurbanPackage(
      id: 3,
      name: 'Sapi 1/7 premium',
      monthlyAmount: 450000,
      isActive: false,
      syncStatus: SyncStatus.synced,
    ),
  ];

  static QurbanParticipantProgress _progress(
    int id,
    String name, {
    required int started,
    required int paid,
    double monthly = 350000,
  }) {
    final start = DateTime(_now.year, _now.month - started);
    return QurbanParticipantProgress(
      participant: QurbanParticipant(
        id: id,
        name: name,
        phone: '0812-0000-000$id',
        address: 'Jl. Masjid Raya No. $id, RT 02 RW 05',
        notes: id == 1 ? 'Titip lewat bendahara' : null,
        startMonth: start,
        monthlyAmount: monthly,
        syncStatus: id == 2 ? SyncStatus.pendingCreate : SyncStatus.synced,
      ),
      payments: [
        for (var i = 0; i < paid; i++)
          QurbanPayment(
            id: id * 100 + i,
            participantId: id,
            amount: monthly,
            paymentDate: DateTime(start.year, start.month + i, 5),
            note: i == 0 ? 'Transfer' : null,
            syncStatus: SyncStatus.synced,
          ),
      ],
      paidAmount: monthly * paid,
      dueAmount: monthly * started.clamp(0, 10),
    );
  }

  List<QurbanParticipantProgress> progress = [
    _progress(1, 'H. Ahmad Fauzi Rahman Hakim', started: 5, paid: 3),
    _progress(2, 'Siti Aminah', started: 4, paid: 4),
    _progress(3, 'Budi Santoso', started: 11, paid: 10, monthly: 300000),
    _progress(4, 'Dewi Lestari', started: -2, paid: 0),
    _progress(5, 'Rahmat Hidayatullah', started: 11, paid: 11),
  ];

  @override
  Stream<List<QurbanPackage>> watchPackages() => Stream.value(packages);
  @override
  Stream<List<QurbanParticipantProgress>> watchParticipantProgress() =>
      Stream.value(progress);
  @override
  Stream<List<QurbanPayment>> watchPaymentsForParticipant(int id) =>
      Stream.value(const []);
  @override
  Future<List<QurbanPackage>> getPackages() async => packages;
  @override
  Future<List<QurbanParticipantProgress>> getParticipantProgress() async =>
      progress;
  @override
  Future<List<QurbanPayment>> getPaymentsForParticipant(int id) async => [];
  @override
  Future<void> addPackage(QurbanPackage p) async => addedPackages.add(p);
  @override
  Future<void> updatePackage(QurbanPackage p) async {}
  @override
  Future<void> deletePackage(int id) async {}
  @override
  Future<void> addParticipant(QurbanParticipant p) async =>
      addedParticipants.add(p);
  @override
  Future<void> updateParticipant(QurbanParticipant p) async {}
  @override
  Future<void> deleteParticipant(int id) async {}
  @override
  Future<void> addPayment(QurbanPayment p) async => addedPayments.add(p);
  @override
  Future<void> updatePayment(QurbanPayment p) async {}
  @override
  Future<void> deletePayment(int id) async {}
}

class FakeProfiles implements MosqueProfileRepository {
  static const _profile = MosqueProfile(
    id: 1,
    name: 'Masjid Al-Ikhlas',
    address: 'Jl. Masjid Raya No. 1',
  );
  final saved = <MosqueProfile>[];

  @override
  Future<MosqueProfile?> getProfile() async => _profile;
  @override
  Stream<MosqueProfile?> watchProfile() => Stream.value(_profile);
  @override
  Future<void> saveProfile(MosqueProfile profile) async => saved.add(profile);
}

class FakeUsers implements UserRepository {
  final deleted = <int>[];
  final updated = <UserEntity>[];
  List<UserEntity> rows = const [
    UserEntity(
      id: 1,
      remoteId: 'u1',
      email: 'fajar@contoh.id',
      username: 'fajar_nugraha',
      fullName: 'Fajar Nugraha',
      role: 'admin',
      syncStatus: 0,
    ),
    UserEntity(
      id: 2,
      remoteId: 'u2',
      email: 'nama.yang.sangat.panjang.sekali@contoh.id',
      username: 'siti_aminah',
      fullName: 'Siti Aminah Nur Rahmawati Kusumaningrum',
      role: 'bendahara',
    ),
    UserEntity(
      id: 3,
      remoteId: 'u3',
      email: 'hasan@contoh.id',
      username: 'hasan',
      fullName: 'Hasan Basri',
      role: 'sekretaris',
      syncStatus: 0,
    ),
  ];

  @override
  Stream<List<UserEntity>> watchUsers() => Stream.value(rows);
  @override
  Future<List<UserEntity>> getUsers() async => rows;
  @override
  Future<void> addUser(UserEntity user) async {}
  @override
  Future<void> updateUser(UserEntity user) async => updated.add(user);
  @override
  Future<void> deleteUser(int id) async => deleted.add(id);
  @override
  Future<UserEntity?> getUserByRemoteId(String remoteId) async => null;
  @override
  Future<UserEntity?> getUserByUsername(String username) async => null;
  @override
  Future<UserEntity?> getUserByEmail(String email) async => null;
  @override
  Future<UserEntity?> getUserById(int id) async => null;
}

final _logs = [
  for (final (i, (action, text)) in const [
    ('CREATE', 'Transaction: Infak - 2450000.0'),
    ('UPDATE', 'Updated Activity: Pengajian rutin malam Rabu'),
    ('DELETE', 'Hapus paket qurban: Kambing hemat'),
    ('CREATE', 'Pembayaran qurban: 350000.0'),
  ].indexed)
    AuditLog(
      id: i,
      userId: 'u1',
      userName: 'Fajar Nugraha',
      action: action,
      description: text,
      createdAt: _day(-(i ~/ 2), 14, 10 + i),
    ),
];

class FakeLogs implements AuditLogRepository {
  FakeLogs(this.logs);

  final List<AuditLog> logs;

  @override
  Future<void> logActivity({
    required String action,
    String? targetTable,
    String? recordId,
    String? description,
  }) async {}
  @override
  Stream<List<AuditLog>> watchLogs() => Stream.value(logs);
}

// End-to-end sync: repository -> local database -> SyncService -> HTTP ->
// (fake) Supabase -> second device -> repository/bloc output.
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart'
    hide UserEntity;
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/data/repositories/activity_repository_impl.dart';
import 'package:masjid_app/data/repositories/audit_log_repository_impl.dart';
import 'package:masjid_app/data/repositories/mosque_profile_repository_impl.dart';
import 'package:masjid_app/data/repositories/qurban_repository_impl.dart';
import 'package:masjid_app/data/repositories/transaction_repository_impl.dart';
import 'package:masjid_app/data/repositories/user_repository_impl.dart';
import 'package:masjid_app/domain/entities/activity.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/domain/entities/user.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';

import 'helpers/fake_supabase.dart';

class Device {
  final AppDatabase db;
  final SyncService sync;
  final TransactionRepositoryImpl transactions;
  final QurbanRepositoryImpl qurban;
  final ActivityRepositoryImpl activities;
  final MosqueProfileRepositoryImpl profile;
  final UserRepositoryImpl users;
  final AuthLocalDatasource auth;

  Device._(
    this.db,
    this.sync,
    this.transactions,
    this.qurban,
    this.activities,
    this.profile,
    this.users,
    this.auth,
  );

  static Future<Device> create(
    FakeSupabase server, {
    String userId = 'user-admin',
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final auth = AuthLocalDatasource();
    final audit = AuditLogRepositoryImpl(db, auth);
    final client = await server.signedInClient(id: userId);
    return Device._(
      db,
      SyncService.withClient(db, client, authLocalDatasource: auth),
      TransactionRepositoryImpl(db, audit),
      QurbanRepositoryImpl(db, audit),
      ActivityRepositoryImpl(db, audit),
      MosqueProfileRepositoryImpl(db, audit),
      UserRepositoryImpl(db, audit),
      auth,
    );
  }

  Future<void> syncOk() async {
    final result = await sync.syncData();
    expect(result.errors, isEmpty);
  }
}

Transaction income(double amount, {DateTime? date, String category = 'Infaq'}) {
  return Transaction(
    type: TransactionType.income,
    amount: amount,
    category: category,
    date: date ?? DateTime(2026, 11, 30, 19, 30),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FakeSupabase server;
  final devices = <Device>[];

  Future<Device> device({String userId = 'user-admin'}) async {
    final d = await Device.create(server, userId: userId);
    devices.add(d);
    return d;
  }

  setUp(() {
    mockSecureStorage();
    server = FakeSupabase();
  });

  tearDown(() async {
    for (final d in devices) {
      await d.db.close();
    }
    devices.clear();
  });

  group('dates', () {
    test('are uploaded as UTC instants and survive the round trip', () async {
      final a = await device();
      final when = DateTime(2026, 11, 30, 19, 30);
      await a.transactions.addTransaction(income(1000, date: when));
      await a.activities.addActivity(
        Activity(title: 'Kajian', type: 'Pengajian', date: when),
      );
      await a.syncOk();

      for (final stored in [
        server.tables['transactions']!.single['transaction_date'] as String,
        server.tables['activities']!.single['activity_date'] as String,
      ]) {
        expect(stored, endsWith('Z'));
        expect(DateTime.parse(stored).isAtSameMomentAs(when), isTrue);
      }

      final b = await device();
      await b.syncOk();
      expect((await b.transactions.getTransactions()).single.date, when);
      expect((await b.activities.getActivities()).single.date, when);
    });
  });

  group('incremental pull', () {
    test(
      'a device still receives older remote changes after its own push',
      () async {
        final a = await device();
        final b = await device();
        server.seed('transactions', {
          'type': 'income',
          'amount': 1,
          'category': 'Infaq',
          'transaction_date': '2026-11-01T00:00:00Z',
          'source': 'manual',
        });
        await b.syncOk();

        await a.transactions.addTransaction(income(500));
        await a.syncOk();
        // B writes after A, then syncs: B's own row has the newest stamp.
        await b.transactions.addTransaction(income(700));
        await b.syncOk();

        expect(
          (await b.transactions.getTransactions()).map((t) => t.amount),
          unorderedEquals([1, 500, 700]),
        );
      },
    );

    test('pages through many rows that share one timestamp', () async {
      const stamp = '2026-11-01T00:00:00.123456+00:00';
      for (var i = 0; i < 1203; i++) {
        server.seed('transactions', {
          'id': 'bulk-${i.toString().padLeft(5, '0')}',
          'type': 'income',
          'amount': 1,
          'category': 'Infaq',
          'transaction_date': '2026-11-01T00:00:00Z',
          'source': 'manual',
          'updated_at': stamp,
        });
      }
      final a = await device();
      await a.syncOk();
      expect(await a.transactions.getTotalBalance(), 1203);
    });
  });

  group('edits that race a push', () {
    test('an edit made while uploading is kept and sent next time', () async {
      final a = await device();
      await a.transactions.addTransaction(income(100));
      var edited = false;
      server.onWrite = (method, table) async {
        if (table != 'transactions' || edited) return;
        edited = true;
        final current = (await a.transactions.getTransactions()).single;
        await a.transactions.updateTransaction(
          Transaction(
            id: current.id,
            remoteId: current.remoteId,
            type: current.type,
            amount: 999,
            category: current.category,
            date: current.date,
          ),
        );
      };
      await a.syncOk();

      // The pull in that same run must not clobber the newer local value.
      final local = (await a.transactions.getTransactions()).single;
      expect(local.amount, 999);
      expect(local.syncStatus, SyncStatus.pendingUpdate);

      await a.syncOk();
      expect(server.tables['transactions']!.single['amount'], 999);
      expect(
        (await a.transactions.getTransactions()).single.syncStatus,
        SyncStatus.synced,
      );
    });

    test('a delete made while uploading reaches the server', () async {
      final a = await device();
      await a.activities.addActivity(
        Activity(title: 'Rapat', type: 'Lainnya', date: DateTime(2026, 12, 2)),
      );
      var deleted = false;
      server.onWrite = (method, table) async {
        if (table != 'activities' || method != 'POST' || deleted) return;
        deleted = true;
        await a.activities.deleteActivity(
          (await a.activities.getActivities()).single.id!,
        );
      };
      await a.syncOk();
      await a.syncOk();

      expect(server.tables['activities']!.single['deleted_at'], isNotNull);
      expect(await a.activities.getActivities(), isEmpty);
    });

    test('a delete the server refuses is reported and not lost', () async {
      final a = await device();
      await a.transactions.addTransaction(income(100));
      await a.syncOk();
      await a.transactions.deleteTransaction(
        (await a.transactions.getTransactions()).single.id!,
      );
      server.updateForbidden.add('transactions');

      final result = await a.sync.syncData();

      expect(result.isSuccess, isFalse);
      final row = await a.db.select(a.db.transactions).getSingle();
      expect(row.syncStatus, SyncStatus.pendingDelete);
    });
  });

  group('qurban', () {
    Future<(Device, int)> participantWithPayment() async {
      final a = await device();
      await a.qurban.addParticipant(
        QurbanParticipant(
          name: 'Ahmad',
          startMonth: DateTime(2026, 11),
          monthlyAmount: 250000,
        ),
      );
      final id =
          (await a.qurban.getParticipantProgress()).single.participant.id!;
      await a.qurban.addPayment(
        QurbanPayment(
          participantId: id,
          amount: 250000,
          paymentDate: DateTime(2026, 11, 30),
        ),
      );
      return (a, id);
    }

    test('payment, linked cash entry and month reach another device', () async {
      final (a, _) = await participantWithPayment();
      await a.syncOk();

      final b = await device();
      await b.syncOk();

      final progress = (await b.qurban.getParticipantProgress()).single;
      expect(progress.paidAmount, 250000);
      expect(progress.participant.startMonth, DateTime(2026, 11));
      expect(progress.payments.single.transactionId, isNotNull);
      expect(await b.transactions.getTotalBalance(), 250000);
    });

    test('deleting payment then participant offline syncs both', () async {
      final (a, id) = await participantWithPayment();
      await a.syncOk();

      await a.qurban.deletePayment(
        (await a.qurban.getPaymentsForParticipant(id)).single.id!,
      );
      await a.qurban.deleteParticipant(id);
      await a.syncOk();

      for (final table in [
        'qurban_participants',
        'qurban_payments',
        'transactions',
      ]) {
        expect(
          server.tables[table]!.single['deleted_at'],
          isNotNull,
          reason: table,
        );
      }
      expect(await a.qurban.getParticipantProgress(), isEmpty);
    });

    test('a legitimate deletion reaches a device with synced copies', () async {
      final (a, id) = await participantWithPayment();
      await a.syncOk();
      final b = await device();
      await b.syncOk();

      await a.qurban.deletePayment(
        (await a.qurban.getPaymentsForParticipant(id)).single.id!,
      );
      await a.qurban.deleteParticipant(id);
      await a.syncOk();
      await b.syncOk();

      expect(
        server.tables['qurban_participants']!.single['deleted_at'],
        isNotNull,
      );
      expect(await b.qurban.getParticipantProgress(), isEmpty);
      expect(await b.transactions.getTransactions(), isEmpty);
    });

    test(
      'participant deleted elsewhere is revived for an unsent payment',
      () async {
        final a = await device();
        await a.qurban.addParticipant(
          QurbanParticipant(
            name: 'Budi',
            startMonth: DateTime(2026, 11),
            monthlyAmount: 250000,
          ),
        );
        await a.syncOk();
        final b = await device();
        await b.syncOk();

        await a.qurban.deleteParticipant(
          (await a.qurban.getParticipantProgress()).single.participant.id!,
        );
        await a.syncOk();
        await b.qurban.addPayment(
          QurbanPayment(
            participantId: (await b.qurban.getParticipantProgress())
                .single
                .participant
                .id!,
            amount: 250000,
            paymentDate: DateTime(2026, 11, 30),
          ),
        );
        await b.syncOk();

        expect(
          server.tables['qurban_participants']!.single['deleted_at'],
          isNull,
        );
        expect(server.tables['qurban_payments'], hasLength(1));
        expect(await b.qurban.getParticipantProgress(), hasLength(1));
      },
    );

    test('untouched default packages need no write permission', () async {
      server.insertForbidden.add('qurban_packages');
      final viewer = await device();
      await viewer.syncOk();
    });

    test('server values replace the seeded defaults', () async {
      server.seed('qurban_packages', {
        'id': '00000000-0000-4000-8000-000000250000',
        'name': 'Paket Hemat',
        'monthly_amount': 260000,
        'is_active': true,
      });
      final a = await device();
      await a.syncOk();
      expect(
        (await a.qurban.getPackages()).map((p) => p.name),
        contains('Paket Hemat'),
      );
    });

    test('rejects invalid amounts and duplicate package names', () async {
      final a = await device();
      expect(
        a.qurban.addPackage(
          const QurbanPackage(name: 'paket qurban 250k', monthlyAmount: 1),
        ),
        throwsException,
      );
      expect(a.transactions.addTransaction(income(0)), throwsException);
    });
  });

  group('proof upload', () {
    test('uploads the file and shares its URL', () async {
      final dir = await Directory.systemTemp.createTemp('proof');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/nota 1.jpg')..writeAsBytesSync([1, 2, 3]);

      final a = await device();
      await a.transactions.addTransaction(
        Transaction(
          type: TransactionType.expense,
          amount: 10,
          category: 'Operasional',
          date: DateTime(2026, 11, 30),
          proofPaths: [file.path],
        ),
      );
      await a.syncOk();

      expect(server.uploads.single, 'proofs/user-admin/nota_1.jpg');
      final tx = (await a.transactions.getTransactions()).single;
      expect(tx.proofPaths, isEmpty);
      expect(tx.proofUrls.single, contains('nota_1.jpg'));
    });
  });

  group('mosque profile', () {
    test('the profile bloc updates when a sync brings the profile', () async {
      server.seed('mosque_profiles', {
        'name': 'Masjid Al-Ikhlas',
        'address': 'Jl. Merdeka 1',
        'logo_url': null,
      });
      final a = await device();
      final bloc = ProfileBloc(a.profile)..add(LoadProfile());
      addTearDown(bloc.close);

      final loaded = expectLater(
        bloc.stream,
        emitsThrough(
          isA<ProfileLoaded>().having(
            (s) => s.profile.name,
            'name',
            'Masjid Al-Ikhlas',
          ),
        ),
      );
      await a.syncOk();
      await loaded;
    });

    test('a device without a logo does not erase the server logo', () async {
      server.seed('mosque_profiles', {
        'name': 'Lama',
        'address': 'x',
        'logo_url': 'http://localhost/logo.png',
      });
      final a = await device();
      await a.profile.saveProfile(
        const MosqueProfile(name: 'Baru', address: 'y'),
      );
      await a.syncOk();

      final row = server.tables['mosque_profiles']!.single;
      expect(row['name'], 'Baru');
      expect(row['logo_url'], 'http://localhost/logo.png');
    });
  });

  group('users', () {
    test('an offline-created account is created once, with password', () async {
      final a = await device();
      await a.auth.savePendingUserPassword('temp-1', 'rahasia1');
      await a.users.addUser(
        const UserEntity(
          remoteId: 'temp-1',
          email: 'bendahara@masjid.test',
          username: 'bendahara',
          fullName: 'Bendahara',
          role: 'bendahara',
        ),
      );
      await a.syncOk();
      await a.syncOk();

      expect(server.passwords['bendahara@masjid.test'], 'rahasia1');
      final local = await a.users.getUserByEmail('bendahara@masjid.test');
      expect(local!.syncStatus, SyncStatus.synced.index);
      expect(local.remoteId, isNot('temp-1'));
      expect(await a.auth.getPendingUserPassword('temp-1'), isNull);
    });

    test('a row an older build wrongly queued heals itself', () async {
      final a = await device();
      await a.db
          .into(a.db.users)
          .insert(
            UsersCompanion.insert(
              remoteId: const Value('user-admin'),
              email: 'user-admin@masjid.test',
              syncStatus: const Value(SyncStatus.pendingCreate),
            ),
          );
      await a.syncOk();
      final users = await a.users.getUsers();
      expect(users.single.syncStatus, SyncStatus.synced.index);
    });

    test(
      'a removed account disappears with its offline login elsewhere',
      () async {
        server.addAccount('user-2', 'staf@masjid.test', role: 'viewer');
        final a = await device();
        await a.syncOk();
        await a.auth.saveCredentials(
          email: 'staf@masjid.test',
          password: 'secret123',
          role: 'viewer',
          userId: 'user-2',
          metadata: {},
          markAsLastLoggedIn: false,
        );

        server.tables['profiles']!.removeWhere((p) => p['id'] == 'user-2');
        await a.syncOk();

        expect(await a.users.getUserByEmail('staf@masjid.test'), isNull);
        expect(
          await a.auth.verifyCredentials('staf@masjid.test', 'secret123'),
          isNull,
        );
      },
    );
  });

  group('audit log', () {
    test('uploads with a plain insert, tolerating a lost response', () async {
      final a = await device();
      await a.transactions.addTransaction(income(5));
      final log = await a.db.select(a.db.auditLogs).getSingle();
      await (a.db.update(a.db.auditLogs)..where((t) => t.id.equals(log.id)))
          .write(const AuditLogsCompanion(remoteId: Value('log-1')));
      server.seed('audit_logs', {
        'id': 'log-1',
        'user_id': 'user-admin',
        'action': 'CREATE',
        'created_at': '2026-11-30T00:00:00Z',
      });

      await a.syncOk();

      expect(server.tables['audit_logs'], hasLength(1));
      expect(
        server.requests.where(
          (r) => r.startsWith('POST') && r.contains('audit_logs?on_conflict'),
        ),
        isEmpty,
      );
    });

    test('a late upload with an old action time is still downloaded', () async {
      server.seed('audit_logs', {
        'user_id': 'x',
        'action': 'CREATE',
        'created_at': '2026-11-30T00:00:00Z',
      });
      final a = await device();
      await a.syncOk();

      server.seed('audit_logs', {
        'user_id': 'x',
        'action': 'DELETE',
        'created_at': '2026-01-01T00:00:00Z',
      });
      await a.syncOk();

      expect(await a.db.select(a.db.auditLogs).get(), hasLength(2));
    });

    test('still pulls when the new column is not there yet', () async {
      server.hasReceivedAt = false;
      server.seed('audit_logs', {
        'user_id': 'x',
        'action': 'CREATE',
        'created_at': '2026-11-30T00:00:00Z',
      });
      final a = await device();
      await a.syncOk();
      expect(await a.db.select(a.db.auditLogs).get(), hasLength(1));
    });
  });
}

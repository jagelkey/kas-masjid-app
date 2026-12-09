import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/repositories/qurban_repository_impl.dart';
import 'package:masjid_app/domain/entities/audit_log.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/repositories/audit_log_repository.dart';

class _NoopAuditLogRepository implements AuditLogRepository {
  @override
  Future<void> logActivity({
    required String action,
    String? targetTable,
    String? recordId,
    String? description,
  }) async {}

  @override
  Stream<List<AuditLog>> watchLogs() => Stream.value([]);
}

void main() {
  late AppDatabase db;
  late QurbanRepositoryImpl repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = QurbanRepositoryImpl(db, _NoopAuditLogRepository());
  });

  tearDown(() async {
    await db.close();
  });

  // Target = 100.000 x 3 = 300.000
  Future<QurbanParticipant> seedParticipant({String name = 'Ahmad'}) async {
    await repo.addParticipant(
      QurbanParticipant(
        name: name,
        startMonth: DateTime(2026, 1),
        monthlyAmount: 100000,
        totalMonths: 3,
      ),
    );
    return (await repo.getParticipantProgress())
        .firstWhere((p) => p.participant.name == name)
        .participant;
  }

  group('Fix 1: overpayment guard', () {
    test('addPayment rejects an amount above the remaining target', () async {
      final p = await seedParticipant();
      await repo.addPayment(
        QurbanPayment(
          participantId: p.id!,
          amount: 250000,
          paymentDate: DateTime(2026, 2, 1),
        ),
      );

      await expectLater(
        repo.addPayment(
          QurbanPayment(
            participantId: p.id!,
            amount: 60000,
            paymentDate: DateTime(2026, 2, 5),
          ),
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('melebihi sisa tagihan'),
          ),
        ),
      );

      // Exactly settling the balance is allowed.
      await repo.addPayment(
        QurbanPayment(
          participantId: p.id!,
          amount: 50000,
          paymentDate: DateTime(2026, 2, 5),
        ),
      );
      final progress = (await repo.getParticipantProgress()).single;
      expect(progress.paidAmount, 300000);
      expect(progress.remainingAmount, 0);

      // Once paid off, any further payment is rejected.
      await expectLater(
        repo.addPayment(
          QurbanPayment(
            participantId: p.id!,
            amount: 1000,
            paymentDate: DateTime(2026, 3, 1),
          ),
        ),
        throwsA(isA<Exception>()),
      );
    });

    test(
      'updatePayment excludes the edited payment old amount from paid',
      () async {
        final p = await seedParticipant();
        await repo.addPayment(
          QurbanPayment(
            participantId: p.id!,
            amount: 100000,
            paymentDate: DateTime(2026, 2, 1),
          ),
        );
        await repo.addPayment(
          QurbanPayment(
            participantId: p.id!,
            amount: 100000,
            paymentDate: DateTime(2026, 3, 1),
          ),
        );
        final payment = (await repo.getPaymentsForParticipant(p.id!)).first;

        // Remaining for this payment = 300k - (200k - 100k) = 200k.
        await repo.updatePayment(payment.copyWith(amount: 200000));
        expect((await repo.getParticipantProgress()).single.paidAmount, 300000);

        await expectLater(
          repo.updatePayment(payment.copyWith(amount: 200001)),
          throwsA(isA<Exception>()),
        );
        expect((await repo.getParticipantProgress()).single.paidAmount, 300000);
      },
    );
  });

  group('Fix 2: summary remaining', () {
    test('one participant overpaying does not cancel another debt', () {
      QurbanParticipantProgress progress(int id, double paid) =>
          QurbanParticipantProgress(
            participant: QurbanParticipant(
              id: id,
              name: 'P$id',
              startMonth: DateTime(2026, 1),
              monthlyAmount: 100000,
              totalMonths: 3,
            ),
            payments: const [],
            paidAmount: paid,
            dueAmount: 0,
          );

      final summary = QurbanSummary.fromProgress([
        progress(1, 400000), // overpaid by 100k
        progress(2, 200000), // still owes 100k
      ]);

      expect(summary.totalTarget, 600000);
      expect(summary.totalCollected, 600000);
      expect(summary.totalRemaining, 100000);
    });
  });

  group('Fix 3: duplicate-payment guard day range', () {
    test('same amount on the next calendar day is not a duplicate', () async {
      final p = await seedParticipant();
      await repo.addPayment(
        QurbanPayment(
          participantId: p.id!,
          amount: 50000,
          paymentDate: DateTime(2026, 2, 1),
        ),
      );
      // Midnight of the next day used to fall inside the inclusive BETWEEN.
      await repo.addPayment(
        QurbanPayment(
          participantId: p.id!,
          amount: 50000,
          paymentDate: DateTime(2026, 2, 2),
        ),
      );
      expect((await repo.getPaymentsForParticipant(p.id!)).length, 2);
    });

    test('same amount on the same day is still rejected', () async {
      final p = await seedParticipant();
      await repo.addPayment(
        QurbanPayment(
          participantId: p.id!,
          amount: 50000,
          paymentDate: DateTime(2026, 2, 1),
        ),
      );
      await expectLater(
        repo.addPayment(
          QurbanPayment(
            participantId: p.id!,
            amount: 50000,
            paymentDate: DateTime(2026, 2, 1, 15, 30),
          ),
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('sudah ada'),
          ),
        ),
      );
    });
  });
}

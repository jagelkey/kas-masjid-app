// A long description must wrap in its own column, not squeeze the date and
// amounts until they break letter by letter. Squeezed like that each row is
// several times taller, which shows as extra pages. And no table may make the
// export fail by outgrowing a page.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:masjid_app/core/services/pdf_service.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';

const _long =
    'Pembelian karpet baru untuk ruang utama masjid beserta ongkos pasang dan '
    'ongkos kirim dari Makassar, sebagian disumbang oleh jamaah RT 03';

int _pages(Uint8List pdf) =>
    RegExp(r'/Type\s*/Page\b').allMatches(String.fromCharCodes(pdf)).length;

void main() {
  setUpAll(() => initializeDateFormatting('id_ID'));

  test('cash report: one long note does not squeeze the other rows', () async {
    final pdf = await PdfService().buildReport(
      period: 'Desember 2026',
      totalIncome: 75000000000,
      totalExpense: 0,
      transactions: [
        for (var i = 0; i < 40; i++)
          Transaction(
            type: TransactionType.income,
            amount: 1250000000,
            category: 'Infak',
            description: i == 0 ? '$_long. $_long. $_long' : 'Kotak Jumat',
            date: DateTime(2026, 12, 25),
          ),
      ],
    );
    expect(_pages(pdf), lessThanOrEqualTo(4));
  });

  test('qurban report: both tables keep their rows short', () async {
    final pdf = await PdfService().buildQurbanReport(
      progress: [
        for (var i = 0; i < 40; i++)
          QurbanParticipantProgress(
            participant: QurbanParticipant(
              name: 'Haji Muhammad Abdurrahman Wahid Kusumaningrat $i',
              startMonth: DateTime(2026),
              monthlyAmount: 12500000,
            ),
            payments: [
              QurbanPayment(
                participantId: i,
                amount: 125000000,
                paymentDate: DateTime(2026, 12, 25),
                note: _long,
              ),
            ],
            paidAmount: 125000000,
            dueAmount: 150000000,
          ),
      ],
      summary: const QurbanSummary(
        totalTarget: 2400000000,
        totalCollected: 1000000000,
        totalRemaining: 200000000,
        participantCount: 40,
        paidOffCount: 0,
        overdueCount: 40,
        overpaidCount: 0,
      ),
    );
    expect(_pages(pdf), lessThanOrEqualTo(8));
  });

  test('a note longer than a page is cut instead of failing', () async {
    final pdf = await PdfService().buildReport(
      period: 'Desember 2026',
      totalIncome: 100000,
      totalExpense: 0,
      transactions: [
        for (final note in ['kata ' * 2000, 'baris\n' * 200])
          Transaction(
            type: TransactionType.income,
            amount: 50000,
            category: 'Infak',
            description: note,
            date: DateTime(2026, 12, 25),
          ),
      ],
    );
    expect(_pages(pdf), lessThanOrEqualTo(3));
  });
}

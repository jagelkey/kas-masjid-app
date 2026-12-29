// The reports as a mosque fills them in: Arabic, emoji and the curly quotes a
// phone keyboard types. flutter_test refuses every network request, so these
// also stand for an export without a connection.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/services/pdf_font.dart';
import 'package:masjid_app/core/services/pdf_service.dart';
import 'package:masjid_app/core/services/pdf_text.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const _profile = MosqueProfile(
  name: 'Masjid مسجد النور “Al-Nur”',
  address: 'Jl. Jum’at No. 1 🕌',
);

const _notes = [
  'Kutip “lengkung” dan ‘tunggal’ — strip – titik …',
  'بِسْمِ اللَّهِ الرَّحْمَٰنِ الرَّحِيمِ',
  'Infaq الجمعة dari Bapak Ahmad (١٢ orang)',
  'أَحْمَدُ إِلَى آخِرِهِ، لَا إِلٰهَ إِلَّا اللَّهُ؟',
  'Terima kasih 🙏 😊👍🏽 ❤️ ✅ 👨‍👩‍👧 🇮🇩 🐄',
  'baris satu\nالسطر الثاني',
];

/// Runs [export] and returns the characters the `pdf` package found no font
/// for. Each of those prints as a crossed box.
Future<List<String>> _boxes(Future<Uint8List> Function() export) async {
  final boxes = <String>[];
  final bytes = await runZoned(
    export,
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {
        if (line.startsWith('Unable to find a font')) boxes.add(line);
      },
    ),
  );
  expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  return boxes;
}

Future<PdfFontSet> _fonts() async {
  final [regular, bold, arabic, arabicBold, emoji] = [
    for (final data in await PdfService().preloadFonts()) ReportFont(data),
  ];
  return PdfFontSet(
    regular: regular,
    bold: bold,
    arabic: arabic,
    arabicBold: arabicBold,
    emoji: emoji,
  );
}

void main() {
  test('the cash report has a glyph for everything typed into it', () async {
    final boxes = await _boxes(
      () => PdfService().buildReport(
        profile: _profile,
        period: 'Desember 2026 – “akhir tahun”',
        totalIncome: 5000000,
        totalExpense: 1250000,
        transactions: [
          for (final note in _notes)
            Transaction(
              type: TransactionType.income,
              amount: 1250000,
              category: 'صدقة',
              description: note,
              date: DateTime(2026, 12, 25),
            ),
        ],
      ),
    );
    expect(boxes, isEmpty);
  });

  test('the qurban report does too', () async {
    final progress = [
      for (final (i, note) in _notes.indexed)
        QurbanParticipantProgress(
          participant: QurbanParticipant(
            name: 'عبد الرحمن “Aman” $i',
            startMonth: DateTime(2026),
            monthlyAmount: 350000,
          ),
          paidAmount: 350000,
          dueAmount: 700000,
          payments: [
            QurbanPayment(
              participantId: i,
              amount: 350000,
              paymentDate: DateTime(2026, 2),
              note: note,
            ),
          ],
        ),
    ];
    final boxes = await _boxes(
      () => PdfService().buildQurbanReport(
        profile: _profile,
        progress: progress,
        summary: QurbanSummary.fromProgress(progress),
      ),
    );
    expect(boxes, isEmpty);
  });

  test('a long Arabic note wraps inside its table column', () async {
    final fonts = await _fonts();
    final note = fonts.text(
      'السلام عليكم ورحمة الله وبركاته ' * 8,
      tableCell: true,
    );
    final doc = pw.Document()
      ..addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          theme: fonts.theme,
          build: (_) => pw.TableHelper.fromTextArray(
            data: [
              ['Tanggal', note],
            ],
          ),
        ),
      );
    await doc.save();

    // A column is measured before it has a width. The note used to keep that
    // one-line layout and run off the page.
    expect(note.box!.width, lessThan(PdfPageFormat.a4.availableWidth));
    expect(note.box!.height, greaterThan(30));
  });

  test('characters sharing a glyph are embedded as one', () async {
    final data = await rootBundle.load(
      'assets/fonts/NotoNaskhArabic-Regular.ttf',
    );
    final font = ReportFont(data);
    late PdfTtfFont embedded;
    final doc = pw.Document()
      ..addPage(
        pw.Page(
          build: (context) {
            embedded = font.getFont(context) as PdfTtfFont;
            // The package gives alef and its standalone form the same glyph,
            // then draws an unrelated one for whichever came second.
            return pw.Text('\u0627 \uFE8D', style: pw.TextStyle(font: font));
          },
        ),
      );
    await doc.save();

    final glyphs = [
      for (final rune in embedded.unicodeCMap.cmap.skip(1))
        embedded.font.charToGlyphIndexMap[rune],
    ];
    expect(glyphs.toSet().length, glyphs.length);
  });
}

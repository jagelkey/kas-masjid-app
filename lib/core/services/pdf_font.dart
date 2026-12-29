import 'package:pdf/pdf.dart';
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/stream.dart' show PdfStream;
import 'package:pdf/widgets.dart' as pw;

/// Harakat and Quranic marks, which sit on a letter and take no width.
bool isArabicMark(int rune) =>
    (rune >= 0x064B && rune <= 0x065F) ||
    rune == 0x0670 ||
    (rune >= 0x06D6 && rune <= 0x06DC) ||
    (rune >= 0x06DF && rune <= 0x06E4) ||
    (rune >= 0x06E7 && rune <= 0x06E8) ||
    (rune >= 0x06EA && rune <= 0x06ED) ||
    (rune >= 0x08D3 && rune <= 0x08FF) ||
    (rune >= 0xFC5E && rune <= 0xFC63);

/// A TrueType font that does two things the `pdf` package (3.11.3) does not.
///
/// It survives being subset. When two characters of one text share a glyph, the
/// package embeds an unrelated glyph for the second one (and, when that glyph is
/// built from others, its code can then fail to save). It even points an Arabic
/// letter and its standalone form at one glyph itself. So every character is
/// written as the first one seen for its glyph.
///
/// It centres Arabic marks over their letters. The package ignores the font's
/// positioning tables, which would leave each mark at its letter's left edge.
class ReportFont extends pw.TtfFont {
  ReportFont(super.data);

  @override
  PdfFont buildFont(PdfDocument pdfDocument) =>
      _ReportPdfFont(pdfDocument, data);
}

class _ReportPdfFont extends PdfTtfFont {
  _ReportPdfFont(super.pdfDocument, super.bytes);

  /// Glyph index to the character written for it. The space goes first: the
  /// package writes it as an empty glyph only under its own code.
  late final Map<int, int> _written = {?font.charToGlyphIndexMap[0x20]: 0x20};

  /// [text] is in drawing order, each mark just before the letter it sits on.
  @override
  void putText(PdfStream stream, String text) {
    final runes = [
      for (final rune in text.runes)
        if (font.charToGlyphIndexMap[rune] case final glyph?)
          _written.putIfAbsent(glyph, () => rune)
        else
          rune,
    ];
    var start = 0;
    void write(int end) =>
        super.putText(stream, String.fromCharCodes(runes, start, end));

    for (var i = 0; i < runes.length; i++) {
      if (!isArabicMark(runes[i])) continue;
      var letter = i + 1;
      while (letter < runes.length && isArabicMark(runes[letter])) {
        letter++;
      }
      if (letter == runes.length || runes[letter] == 0x20) continue;
      // Inside a PDF `TJ` array a number moves the pen left, in thousandths.
      final shift = ((_middle(runes[letter]) - _middle(runes[i])) * 1000)
          .round();
      write(i);
      stream.putString('${-shift}');
      start = i;
      write(i + 1);
      stream.putString('$shift');
      start = i + 1;
    }
    write(runes.length);
  }

  /// Horizontal middle of a character's outline, from where its drawing starts.
  double _middle(int rune) {
    final box = glyphMetrics(rune);
    return (box.left + box.right) / 2;
  }
}

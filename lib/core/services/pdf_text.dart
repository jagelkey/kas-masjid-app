// Text the `pdf` package cannot lay out on its own.
//
// The package joins Arabic letters only when a whole text is marked
// right-to-left, breaks mixed Arabic/Latin lines at the wrong end, and with
// `fontFallback` draws every fallback letter on its own -- unjoined and in
// reverse. So text containing Arabic is wrapped, reordered and shaped here,
// then handed to the package as finished left-to-right runs.
import 'package:bidi/bidi.dart' as bidi;
import 'package:masjid_app/core/services/pdf_font.dart' show isArabicMark;
import 'package:pdf/widgets.dart' as pw;

/// Invisible characters that only steer how a neighbour is drawn (emoji
/// variation selectors, joiners, skin tones, BOM). No bundled font draws them,
/// so left in the text each one prints as a box.
final _undrawable = RegExp(
  r'[\r\u00AD\u200B\u200D\u2060\uFE00-\uFE0F\uFEFF'
  r'\u{1F3FB}-\u{1F3FF}\u{E0000}-\u{E007F}]',
  unicode: true,
);

/// Direction controls: the reordering needs them, the fonts must not see them.
final _controls = RegExp(
  r'[\u061C\u200C\u200E\u200F\u202A-\u202E\u2066-\u2069]',
);

final _rightToLeft = RegExp(r'[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFC]');
final _letter = RegExp(r'\p{L}', unicode: true);

/// Other ways of saying "new line", which no font draws either.
final _lineBreaks = RegExp(r'[\u000B\u000C\u0085\u2028\u2029]');

/// [text] without the characters that would print as boxes. An emoji built
/// from several code points comes out as its plain parts.
String pdfSafeText(String text) => text
    .replaceAll('\t', ' ')
    .replaceAll(_lineBreaks, '\n')
    .replaceAll(_undrawable, '');

bool _isArabic(int rune) =>
    (rune >= 0x0600 && rune <= 0x06FF) ||
    (rune >= 0x0750 && rune <= 0x077F) ||
    (rune >= 0x08A0 && rune <= 0x08FF) ||
    (rune >= 0xFB50 && rune <= 0xFDFF) ||
    (rune >= 0xFE70 && rune <= 0xFEFC);

/// A shadda and the harakah on it, as the one glyph that stacks them. Drawn as
/// two marks they would print on top of each other.
const _shaddaWith = {
  0x064C: 0xFC5E,
  0x064D: 0xFC5F,
  0x064E: 0xFC60,
  0x064F: 0xFC61,
  0x0650: 0xFC62,
  0x0670: 0xFC63,
};

/// Letters that are one character but really two, such as alef with hamza.
/// The bidi package takes them apart itself and then miscounts, throwing a
/// RangeError. Handed over already apart, it only has to join them again.
const _parts = {
  0x0622: [0x0627, 0x0653],
  0x0623: [0x0627, 0x0654],
  0x0624: [0x0648, 0x0654],
  0x0625: [0x0627, 0x0655],
  0x0626: [0x064A, 0x0654],
  0x06C0: [0x06D5, 0x0654],
  0x06C2: [0x06C1, 0x0654],
  0x06D3: [0x06D2, 0x0654],
};

/// Arabic letters, whose shape depends on their neighbours.
bool _isJoiningLetter(int rune) =>
    (rune >= 0x0621 && rune <= 0x064A) ||
    (rune >= 0x0671 && rune <= 0x0674) ||
    (rune >= 0x0679 && rune <= 0x06D3) ||
    rune == 0x06D5 ||
    (rune >= 0x06FA && rune <= 0x06FC) ||
    (rune >= 0x0750 && rune <= 0x077F) ||
    (rune >= 0x08A0 && rune <= 0x08C9);

/// A character drawn as it is: the fixed shapes pasted text may carry, and the
/// high-hamza letters, which the bidi package would take apart and trip over.
bool _isFixedShape(int rune) =>
    (rune >= 0x0675 && rune <= 0x0678) ||
    (rune >= 0xFB50 && rune <= 0xFDFF) ||
    (rune >= 0xFE70 && rune <= 0xFEFC);

/// A left-to-right letter beyond ASCII, such as é.
bool _isForeignLetter(int rune) {
  if (rune <= 0x7F) return false;
  final char = String.fromCharCode(rune);
  return _letter.hasMatch(char) && !_rightToLeft.hasMatch(char);
}

/// Whether a line reads right-to-left: decided by its first letter.
bool _readsRightToLeft(String line) {
  for (final rune in line.runes) {
    final char = String.fromCharCode(rune);
    if (_letter.hasMatch(char)) return _rightToLeft.hasMatch(char);
  }
  return false;
}

/// The bidi package's reordering. Should it still throw on some text, that text
/// prints unjoined: it never costs the user the whole report.
List<int> _reorder(List<int> units) {
  try {
    return bidi.logicalToVisual(String.fromCharCodes(units));
  } catch (_) {
    return units;
  }
}

/// Alefs never join the letter after them, so a word can be cut behind each.
const _alefs = {0x0622, 0x0623, 0x0625, 0x0627};

/// The joined shapes of a run of Arabic letters, still in reading order. With
/// nothing but letters in it, "visual order" is exactly the reverse.
///
/// The package gets one piece at a time, up to an alef: in "لاا" it would lose
/// the second alef. The spaces after the piece are slack for its counting,
/// which otherwise runs off the end on a word finishing in "لآ".
List<int> _join(List<int> letters) {
  final joined = <int>[];
  var start = 0;
  for (var i = 0; i < letters.length; i++) {
    if (i < letters.length - 1 && !_alefs.contains(letters[i])) continue;
    final visual = _reorder([
      for (final letter in letters.sublist(start, i + 1))
        ..._parts[letter] ?? [letter],
      0x20,
      0x20,
    ]);
    joined.addAll(visual.reversed.where((unit) => unit != 0x20));
    start = i + 1;
  }
  return joined;
}

/// What one character of the text handed to the bidi package stands for.
typedef _Hidden = ({int rune, List<int> marks});

/// One line of logical text in the order its glyphs are drawn from left to
/// right, with Arabic letters in their joined (presentation) forms and each
/// mark just before the letter it sits on, as ReportFont expects.
///
/// The bidi package is only trusted with bare letters. Given harakat it drops
/// some (every fathatan) and throws on others, and it miscounts accented
/// letters; so all of those are hidden from it and put back afterwards.
String pdfVisualOrder(String line, {required bool rightToLeft}) {
  final runes = line.runes.toList();
  final hidden = <_Hidden>[];
  // Each unit is either a character the package may see, or -1 - index into
  // [hidden]. Not ~index: on web that comes out positive.
  final units = <int>[];
  void hide(int rune, [List<int> marks = const []]) {
    units.add(-1 - hidden.length);
    hidden.add((rune: rune, marks: marks));
  }

  var i = 0;
  while (i < runes.length) {
    final rune = runes[i];
    if (_isJoiningLetter(rune)) {
      final letters = <int>[];
      final marks = <List<int>>[];
      while (i < runes.length &&
          (_isJoiningLetter(runes[i]) || isArabicMark(runes[i]))) {
        if (isArabicMark(runes[i])) {
          marks.last.add(runes[i]);
        } else {
          letters.add(runes[i]);
          marks.add([]);
        }
        i++;
      }
      var next = 0;
      for (final form in _join(letters)) {
        // Lam and alef merge into one shape, which takes the marks of both.
        final count = form >= 0xFEF5 && form <= 0xFEFC ? 2 : 1;
        hide(form, [for (final m in marks.skip(next).take(count)) ...m]);
        next += count;
      }
      continue;
    }
    if (rune > 0xFFFF ||
        (rune >= 0x0780 && rune <= 0x07BF) ||
        (rune >= 0xE000 && rune <= 0xF8FF) ||
        _isFixedShape(rune) ||
        isArabicMark(rune) ||
        _isForeignLetter(rune)) {
      hide(rune);
    } else {
      units.add(rune);
    }
    i++;
  }

  // A hidden character shows the package a stand-in of the same direction: a
  // Thaana letter for Arabic (it neither joins nor comes apart), a private-use
  // one for the rest. With only so many of each, the line is reordered once per
  // digit of the largest index; every pass moves every unit the same way.
  const arabic = 0x0780, other = 0xE000, count = 38;
  final passes = [
    for (var scale = 1; scale == 1 || scale < hidden.length; scale *= count)
      _reorder([
        // The leading mark fixes the direction: a wrapped line must keep that
        // of its paragraph, not that of whatever word it happens to start with.
        rightToLeft ? 0x200F : 0x200E,
        for (final unit in units)
          if (unit >= 0)
            unit
          else
            (_isArabic(hidden[-1 - unit].rune) ? arabic : other) +
                (-1 - unit) ~/ scale % count,
      ]),
  ];

  final visual = <int>[];
  for (var at = 0; at < passes.first.length; at++) {
    final unit = passes.first[at];
    final base = unit >= arabic && unit < arabic + count
        ? arabic
        : unit >= other && unit < other + count
        ? other
        : null;
    if (base == null) {
      visual.add(unit);
      continue;
    }
    var index = 0;
    for (final pass in passes.reversed) {
      index = index * count + pass[at] - base;
    }
    final (:rune, :marks) = hidden[index];
    visual
      ..addAll(_stacked(marks))
      ..add(rune);
  }
  return String.fromCharCodes(visual).replaceAll(_controls, '');
}

/// [marks] with a shadda and the harakah next to it made into one.
List<int> _stacked(List<int> marks) {
  final result = <int>[];
  for (final mark in marks) {
    final last = result.isEmpty ? 0 : result.last;
    final both = mark == 0x0651
        ? _shaddaWith[last]
        : last == 0x0651
        ? _shaddaWith[mark]
        : null;
    if (both == null) {
      result.add(mark);
    } else {
      result.last = both;
    }
  }
  return result;
}

/// The fonts a report is drawn with.
class PdfFontSet {
  const PdfFontSet({
    required this.regular,
    required this.bold,
    required this.arabic,
    required this.arabicBold,
    required this.emoji,
  });

  final pw.Font regular;
  final pw.Font bold;
  final pw.Font arabic;
  final pw.Font arabicBold;
  final pw.Font emoji;

  pw.ThemeData get theme => pw.ThemeData.withFont(
    base: regular,
    bold: bold,
    fontFallback: [emoji, arabic],
  );

  /// Any text someone typed. [tableCell] takes the size tables print at.
  pw.Widget text(String value, {pw.TextStyle? style, bool tableCell = false}) {
    final safe = pdfSafeText(value);
    if (!_rightToLeft.hasMatch(safe)) {
      final plain = safe.replaceAll(_controls, '');
      return tableCell && style == null
          ? pw.Builder(
              builder: (context) =>
                  pw.Text(plain, style: pw.Theme.of(context).tableCell),
            )
          : pw.Text(plain, style: style);
    }
    return _ForWidth((context, maxWidth) {
      final theme = pw.Theme.of(context);
      final base = (tableCell ? theme.tableCell : theme.defaultTextStyle).merge(
        style,
      );
      return _RightToLeftText(this, context, base).build(safe, maxWidth);
    });
  }
}

typedef _Builder = pw.Widget Function(pw.Context context, double maxWidth);

/// Builds again on every layout. `pw.LayoutBuilder` keeps what it built first,
/// which in a table is before the column has a width: nothing would wrap.
class _ForWidth extends pw.SingleChildWidget {
  _ForWidth(_Builder builder) : super(child: _Rebuilt(builder));

  @override
  void paint(pw.Context context) {
    super.paint(context);
    paintChild(context);
  }
}

class _Rebuilt extends pw.Widget {
  _Rebuilt(this.builder);

  final _Builder builder;
  pw.Widget? _built;

  @override
  void layout(
    pw.Context context,
    pw.BoxConstraints constraints, {
    bool parentUsesSize = false,
  }) {
    final built = _built = builder(context, constraints.maxWidth);
    built.layout(context, constraints, parentUsesSize: parentUsesSize);
    box = built.box;
  }

  @override
  void paint(pw.Context context) {
    super.paint(context);
    _built!.paint(context);
  }
}

/// Lays out one text containing Arabic.
class _RightToLeftText {
  _RightToLeftText(this.fonts, this.context, this.style);

  final PdfFontSet fonts;
  final pw.Context context;
  final pw.TextStyle style;

  pw.Widget build(String value, double maxWidth) {
    final paragraphs = value.split('\n');
    final lines = <pw.Widget>[
      for (final paragraph in paragraphs)
        for (final line in _wrap(paragraph, maxWidth))
          _draw(
            pdfVisualOrder(line, rightToLeft: _readsRightToLeft(paragraph)),
          ),
    ];
    return pw.Column(
      mainAxisSize: pw.MainAxisSize.min,
      crossAxisAlignment: _readsRightToLeft(paragraphs.first)
          ? pw.CrossAxisAlignment.end
          : pw.CrossAxisAlignment.start,
      children: lines,
    );
  }

  /// Breaks [paragraph] while it is still in logical order, so that the first
  /// words stay on the first line whichever way they are read.
  List<String> _wrap(String paragraph, double maxWidth) {
    final rightToLeft = _readsRightToLeft(paragraph);
    double width(String text) =>
        _width(pdfVisualOrder(text, rightToLeft: rightToLeft));
    final space = _width(' ');

    final lines = <String>[];
    var line = '';
    var used = 0.0;
    for (var word in paragraph.split(' ')) {
      if (word.isEmpty) continue;
      var wordWidth = width(word);
      if (line.isNotEmpty && used + space + wordWidth > maxWidth) {
        lines.add(line);
        line = '';
        used = 0;
      }
      // A word wider than the whole column is cut wherever it stops fitting.
      while (line.isEmpty && wordWidth > maxWidth && word.runes.length > 1) {
        final runes = word.runes.toList();
        var fits = 1;
        while (fits < runes.length - 1 &&
            width(String.fromCharCodes(runes, 0, fits + 1)) <= maxWidth) {
          fits++;
        }
        lines.add(String.fromCharCodes(runes, 0, fits));
        word = String.fromCharCodes(runes, fits);
        wordWidth = width(word);
      }
      used += (line.isEmpty ? 0 : space) + wordWidth;
      line = line.isEmpty ? word : '$line $word';
    }
    lines.add(line);
    return lines;
  }

  pw.Font _fontFor(int rune) {
    final bold = style.fontWeight == pw.FontWeight.bold;
    if (_isArabic(rune)) return bold ? fonts.arabicBold : fonts.arabic;
    final latin = style.font!;
    return latin.getFont(context).isRuneSupported(rune) ? latin : fonts.emoji;
  }

  /// [visual] split where the font has to change.
  List<(String, pw.Font)> _runs(String visual) {
    final runs = <(String, pw.Font)>[];
    for (final rune in visual.runes) {
      final font = _fontFor(rune);
      final char = String.fromCharCode(rune);
      if (runs.isNotEmpty && identical(runs.last.$2, font)) {
        runs.last = (runs.last.$1 + char, font);
      } else {
        runs.add((char, font));
      }
    }
    return runs;
  }

  double _width(String visual) {
    var width = 0.0;
    for (final (text, font) in _runs(visual)) {
      width += font.getFont(context).stringMetrics(text).advanceWidth;
    }
    return width * style.fontSize!;
  }

  pw.Widget _draw(String visual) => pw.RichText(
    softWrap: false,
    textAlign: pw.TextAlign.left,
    textDirection: pw.TextDirection.ltr,
    text: pw.TextSpan(
      style: style,
      children: [
        for (final (text, font) in _runs(visual))
          pw.TextSpan(
            text: text,
            style: style.copyWith(
              font: font,
              fontNormal: font,
              fontBold: font,
              fontItalic: font,
              fontBoldItalic: font,
            ),
          ),
      ],
    ),
  );
}

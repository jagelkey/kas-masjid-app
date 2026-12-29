import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/services/pdf_text.dart';

String _hex(String text) => text.runes
    .map((r) => r.toRadixString(16).padLeft(4, '0').toUpperCase())
    .join(' ');

void main() {
  group('pdfSafeText', () {
    test('keeps curly quotes, dashes and Arabic', () {
      const text = '“Jum’at” – … الحمد';
      expect(pdfSafeText(text), text);
    });

    test('drops the invisible parts of an emoji', () {
      // Heart with its variation selector, thumbs up with a skin tone, and a
      // family joined by zero-width joiners.
      expect(pdfSafeText('❤️👍🏽👨‍👩‍👧'), '❤👍👨👩👧');
    });

    test('turns a tab into a space and drops carriage returns', () {
      expect(pdfSafeText('a\tb\r\nc'), 'a b\nc');
    });
  });

  group('pdfVisualOrder', () {
    test('joins the letters and puts the first one on the right', () {
      // باب: beh initial, alef final, beh isolated -- drawn from the left.
      expect(_hex(pdfVisualOrder('باب', rightToLeft: true)), 'FE8F FE8E FE91');
    });

    test('keeps the reading order of a mixed line', () {
      final visual = pdfVisualOrder('Infaq باب dari 2026', rightToLeft: false);
      expect(visual, startsWith('Infaq '));
      expect(visual, endsWith(' dari 2026'));
    });

    test('lays Arabic words out right to left', () {
      final visual = pdfVisualOrder('باب دار', rightToLeft: true);
      final first = pdfVisualOrder('باب', rightToLeft: true);
      expect(visual, endsWith(first));
    });

    test('does not break an emoji apart inside Arabic text', () {
      expect(pdfVisualOrder('باب 🕌', rightToLeft: true), startsWith('🕌 '));
    });
  });

  group('text the bidi package trips over', () {
    const harakat = [
      '\u064B',
      '\u064C',
      '\u064D',
      '\u064E',
      '\u064F',
      '\u0650',
      '\u0652',
    ];

    test('every letter keeps every harakah', () {
      // Fathatan used to vanish, and hamza letters threw a RangeError.
      for (final letter in ['ب', 'ا', 'آ', 'أ', 'ؤ', 'إ', 'ئ']) {
        final bare = pdfVisualOrder(letter, rightToLeft: true);
        for (final mark in harakat) {
          expect(
            pdfVisualOrder('$letter$mark', rightToLeft: true),
            '$mark$bare',
            reason: _hex('$letter$mark'),
          );
        }
      }
    });

    test('a shadda and its harakah become one stacked mark', () {
      expect(_hex(pdfVisualOrder('بَّ', rightToLeft: true)), 'FC60 FE8F');
    });

    test('lam and alef merge and keep the marks of both', () {
      final visual = pdfVisualOrder('لَاَ', rightToLeft: true);
      expect(_hex(visual), '064E 064E FEFB');
    });

    test('no letter is lost around lam and alef', () {
      // The second alef used to disappear.
      expect(_hex(pdfVisualOrder('لاا', rightToLeft: true)), 'FE8D FEFB');
      // These used to throw at the end of a word.
      for (final (word, joined) in [('لآ', 'FEF5'), ('لأ', 'FEF7')]) {
        expect(_hex(pdfVisualOrder(word, rightToLeft: true)), joined);
      }
    });

    test('marks follow their own letter through a long line', () {
      // More letters than there are stand-ins for them.
      final visual = pdfVisualOrder('${'ب' * 400} دَ', rightToLeft: true);
      expect(visual.runes.take(2).map((r) => r.toRadixString(16)), [
        '64e',
        'fea9',
      ]);
      expect(visual.runes.length, 403);
    });

    test('an accented Latin letter survives next to Arabic', () {
      final visual = pdfVisualOrder('é باب', rightToLeft: false);
      expect(visual, startsWith('é '));
    });
  });
}

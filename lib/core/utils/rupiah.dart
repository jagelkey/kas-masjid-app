import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

final _number = NumberFormat('#,##0.##', 'id');

/// "1.250.000" -- full nominal, never abbreviated ("1,3 jt" hides the digits
/// a treasurer has to check). Decimals only show when they exist.
String formatNumber(num value) => _number.format(value);

/// "Rp 1.250.000", or "-Rp 50.000" for a negative balance.
String formatRupiah(num value) =>
    value < 0 ? '-Rp ${_number.format(-value)}' : 'Rp ${_number.format(value)}';

/// Parses what [RupiahInputFormatter] produces: '.' groups thousands, ','
/// starts the decimals. Null when it is not a number.
double? parseRupiah(String? text) {
  final cleaned = (text ?? '').replaceAll('.', '').replaceAll(',', '.').trim();
  if (cleaned.isEmpty) return null;
  return double.tryParse(cleaned);
}

/// Prefill for an amount field. Keeps up to 2 decimals: amounts pulled from
/// the server are numeric and may have them, and dropping the separator would
/// save the amount back 100x too large.
String rupiahInputText(double amount) => _number.format(amount);

/// Groups thousands while typing. With [allowDecimal], ',' (or a '.' typed as
/// the last character, which is all some numeric keyboards offer) starts at
/// most 2 decimals.
class RupiahInputFormatter extends TextInputFormatter {
  const RupiahInputFormatter({this.allowDecimal = false});

  final bool allowDecimal;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var text = newValue.text;
    if (text.isEmpty) return newValue;
    if (!RegExp(r'^[\d.,]*$').hasMatch(text)) return oldValue;

    var cursor = newValue.selection.isValid
        ? newValue.selection.extentOffset
        : text.length;

    final typedOne = text.length == oldValue.text.length + 1;
    if (allowDecimal &&
        typedOne &&
        cursor > 0 &&
        text[cursor - 1] == '.' &&
        !oldValue.text.contains(',')) {
      text = '${text.substring(0, cursor - 1)},${text.substring(cursor)}';
    }

    // Deleting a separator should delete the digit before it, otherwise
    // backspace appears stuck on the '.'.
    if (text.length == oldValue.text.length - 1 &&
        oldValue.selection.isCollapsed &&
        cursor < oldValue.text.length &&
        oldValue.text[cursor] == '.' &&
        cursor > 0 &&
        oldValue.selection.extentOffset == cursor + 1) {
      text = text.substring(0, cursor - 1) + text.substring(cursor);
      cursor -= 1;
    }

    final comma = text.indexOf(',');
    if (comma >= 0 && !allowDecimal) return oldValue;
    final wholeRaw = comma < 0 ? text : text.substring(0, comma);
    final decimals = comma < 0 ? null : text.substring(comma + 1);
    if (decimals != null &&
        (decimals.length > 2 || decimals.contains(RegExp('[.,]')))) {
      return oldValue;
    }

    var digits = wholeRaw.replaceAll('.', '');
    if (digits.length > 15) return oldValue;
    // Significant characters left of the cursor, to put it back afterwards.
    var significant = text.substring(0, cursor).replaceAll('.', '').length;
    final trimmed = digits.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    significant -= digits.length - trimmed.length;
    digits = trimmed;

    final whole = digits.isEmpty
        ? (decimals == null ? '' : '0')
        : _group(digits);
    if (digits.isEmpty && decimals != null) significant += 1;
    final result = decimals == null ? whole : '$whole,$decimals';

    var offset = 0;
    var seen = 0;
    while (offset < result.length && seen < significant) {
      if (result[offset] != '.') seen++;
      offset++;
    }
    return TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(offset: offset),
    );
  }

  static String _group(String digits) =>
      digits.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => '.');
}

const _satuan = [
  '',
  'satu',
  'dua',
  'tiga',
  'empat',
  'lima',
  'enam',
  'tujuh',
  'delapan',
  'sembilan',
  'sepuluh',
  'sebelas',
];

String _words(int n) {
  if (n < 12) return _satuan[n];
  if (n < 20) return '${_satuan[n - 10]} belas';
  if (n < 100) return _join('${_satuan[n ~/ 10]} puluh', n % 10);
  if (n < 200) return _join('seratus', n - 100);
  if (n < 1000) return _join('${_satuan[n ~/ 100]} ratus', n % 100);
  if (n < 2000) return _join('seribu', n - 1000);
  if (n < 1000000) return _join('${_words(n ~/ 1000)} ribu', n % 1000);
  if (n < 1000000000) {
    return _join('${_words(n ~/ 1000000)} juta', n % 1000000);
  }
  if (n < 1000000000000) {
    return _join('${_words(n ~/ 1000000000)} miliar', n % 1000000000);
  }
  return _join('${_words(n ~/ 1000000000000)} triliun', n % 1000000000000);
}

String _join(String head, int rest) =>
    rest == 0 ? head : '$head ${_words(rest)}';

/// "Tujuh ratus lima puluh ribu rupiah": lets the user catch a missing zero
/// before saving. Null when there is nothing sensible to spell out.
String? terbilang(double? amount) {
  if (amount == null || amount < 1 || amount >= 1e15) return null;
  final whole = amount.floor();
  final sen = ((amount - whole) * 100).round();
  final text = '${_words(whole)} rupiah${sen > 0 ? ' ${_words(sen)} sen' : ''}';
  return text[0].toUpperCase() + text.substring(1);
}

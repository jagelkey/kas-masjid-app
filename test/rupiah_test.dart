import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/audit_log.dart';
import 'package:masjid_app/presentation/pages/audit_log_page.dart';

void main() {
  /// Types [keys] one by one; '<' is backspace.
  String type(String keys, {bool decimal = true, String start = ''}) {
    final formatter = RupiahInputFormatter(allowDecimal: decimal);
    var value = TextEditingValue(
      text: start,
      selection: TextSelection.collapsed(offset: start.length),
    );
    for (final key in keys.split('')) {
      final at = value.selection.extentOffset;
      if (key == '<' && at == 0) continue;
      final next = key == '<'
          ? TextEditingValue(
              text: value.text.replaceRange(at - 1, at, ''),
              selection: TextSelection.collapsed(offset: at - 1),
            )
          : TextEditingValue(
              text: value.text.replaceRange(at, at, key),
              selection: TextSelection.collapsed(offset: at + 1),
            );
      value = formatter.formatEditUpdate(value, next);
    }
    return value.text;
  }

  test('groups thousands while typing', () {
    expect(type('750000'), '750.000');
    expect(type('1250000'), '1.250.000');
    expect(type('007'), '7');
    expect(type('12a3'), '123');
    expect(type('1250000<'), '125.000');
  });

  test('decimals are kept, never read as thousands', () {
    expect(type('1500,5'), '1.500,5');
    expect(type('1500.5'), '1.500,5');
    expect(type('10,255'), '10,25');
    expect(type('10,5', decimal: false), '105');
  });

  test('prefilled amounts survive a round trip', () {
    for (final amount in [1.0, 250000.0, 1500.5, 99999999.99, 1e12]) {
      expect(parseRupiah(rupiahInputText(amount)), amount);
    }
    expect(parseRupiah(''), isNull);
    expect(parseRupiah(null), isNull);
  });

  test('terbilang', () {
    expect(terbilang(750000), 'Tujuh ratus lima puluh ribu rupiah');
    expect(terbilang(1000), 'Seribu rupiah');
    expect(terbilang(1111), 'Seribu seratus sebelas rupiah');
    expect(terbilang(2015000), 'Dua juta lima belas ribu rupiah');
    expect(terbilang(0), isNull);
  });

  test('log entries read as Indonesian sentences', () {
    String text(String? description) => auditText(
      AuditLog(
        userId: 'u',
        action: 'UPDATE',
        description: description,
        createdAt: DateTime(2026),
      ),
    );
    expect(
      text('Updated Transaction: Infak - 50000.0'),
      'Transaksi kas: Infak, Rp 50.000',
    );
    expect(
      text('Pembayaran qurban: 350000.0'),
      'Pembayaran qurban: Rp 350.000',
    );
    expect(text('Hapus paket qurban: Sapi 1/7'), 'Paket qurban: Sapi 1/7');
    expect(text('Activity: Rapat (Rapat)'), 'Kegiatan: Rapat (Rapat)');
    expect(text('Catatan lama'), 'Catatan lama');
    expect(text(null), 'Tanpa rincian');
  });
}

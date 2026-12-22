import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/core/utils/web_image.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';

void main() {
  test('data URL bukti foto web bisa didekode utuh dengan nama tetap', () {
    final bytes = Uint8List.fromList(List.generate(300, (i) => i % 256));
    final url = imageDataUrl(bytes, mimeType: 'image/png');
    expect(url, startsWith('data:image/png;'));
    final a = decodeImageDataUrl(url)!;
    final b = decodeImageDataUrl(url)!;
    expect(a.bytes, bytes);
    expect(a.mimeType, 'image/png');
    expect(a.name, matches(RegExp(r'^proof_\d+\.png$')));
    // Retried uploads must hit the same storage object.
    expect(b.name, a.name);
  });

  test('path non-data tidak didekode', () {
    expect(decodeImageDataUrl('/data/user/0/x/proof.jpg'), isNull);
    expect(decodeImageDataUrl('blob:https://x/123'), isNull);
  });

  test('profil placeholder dikenali, profil asli tidak', () {
    expect(ProfilePlaceholder.profile.isPlaceholder, isTrue);
    expect(
      const MosqueProfile(id: 1, name: 'Nama Masjid').isPlaceholder,
      isFalse,
    );
    expect(const MosqueProfile(name: 'Al Althaf').isPlaceholder, isFalse);
  });
}

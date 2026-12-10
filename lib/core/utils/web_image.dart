import 'dart:typed_data';

/// Images picked on web arrive as `blob:` URLs, which die when the tab is
/// reloaded or closed and cannot be read by the sync service (it used
/// `NetworkAssetBundle`, whose `dart:io` HttpClient throws on web). So on web
/// we keep the image itself as a `data:` URL: it survives reloads in the Drift
/// (IndexedDB) row, displays with `Image.network`, and uploads without any
/// network fetch. The stable file name rides along as a `name` parameter so a
/// retried upload overwrites the same storage object instead of duplicating it.
String imageDataUrl(
  Uint8List bytes, {
  String? mimeType,
  String prefix = 'proof',
}) {
  final mime = (mimeType == null || mimeType.isEmpty) ? 'image/jpeg' : mimeType;
  final ext = mime.contains('png')
      ? 'png'
      : mime.contains('webp')
      ? 'webp'
      : 'jpg';
  final name = '${prefix}_${DateTime.now().microsecondsSinceEpoch}.$ext';
  return UriData.fromBytes(
    bytes,
    mimeType: mime,
    parameters: {'name': name},
  ).toString();
}

/// Bytes and file name of a `data:` URL made by [imageDataUrl].
({Uint8List bytes, String name, String mimeType})? decodeImageDataUrl(
  String url,
) {
  if (!url.startsWith('data:')) return null;
  final data = UriData.parse(url);
  final ext = data.mimeType.contains('png')
      ? 'png'
      : data.mimeType.contains('webp')
      ? 'webp'
      : 'jpg';
  return (
    bytes: data.contentAsBytes(),
    name: data.parameters['name'] ?? 'image_${url.hashCode.abs()}.$ext',
    mimeType: data.mimeType,
  );
}

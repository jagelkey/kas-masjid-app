import 'package:http/http.dart' as http;

/// Sends a read again when the connection drops under it. Phones cut open
/// connections when they switch networks or wake up ("Software caused
/// connection abort"), and the next attempt on a new one usually succeeds.
///
/// Writes are passed through once: the server may have received them.
class RetryReadsClient extends http.BaseClient {
  RetryReadsClient(
    this._inner, {
    this.delays = const [Duration(seconds: 1), Duration(seconds: 3)],
  });

  final http.Client _inner;

  /// One retry after each of these.
  final List<Duration> delays;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request ||
        (request.method != 'GET' && request.method != 'HEAD')) {
      return _inner.send(request);
    }
    for (var attempt = 0; ; attempt++) {
      try {
        // A request can only be sent once, so send a copy.
        final response = await _inner.send(
          http.Request(request.method, request.url)
            ..headers.addAll(request.headers)
            ..followRedirects = request.followRedirects
            ..maxRedirects = request.maxRedirects
            ..persistentConnection = request.persistentConnection,
        );
        // The connection can also drop while the answer is coming in.
        final body = await response.stream.toBytes();
        return http.StreamedResponse(
          http.ByteStream.fromBytes(body),
          response.statusCode,
          contentLength: body.length,
          request: request,
          headers: response.headers,
          isRedirect: response.isRedirect,
          persistentConnection: response.persistentConnection,
          reasonPhrase: response.reasonPhrase,
        );
      } on http.ClientException {
        if (attempt >= delays.length) rethrow;
        await Future<void>.delayed(delays[attempt]);
      }
    }
  }

  @override
  void close() => _inner.close();
}

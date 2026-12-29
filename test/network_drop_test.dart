// A connection the phone drops mid-sync ("Software caused connection abort"):
// reads are sent again, and the user is not shown a raw exception.
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:masjid_app/core/network/retry_reads_client.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';

import 'support/app_harness.dart';

const _abort =
    'Gagal pull users: ClientException: Software caused connection abort, '
    'uri=https://x.supabase.co/rest/v1/profiles?select=%2A';

/// Fails the first [drops] requests, then answers.
(RetryReadsClient, List<String>) _client(int drops) {
  final sent = <String>[];
  final client = RetryReadsClient(
    MockClient((request) async {
      sent.add(request.method);
      if (sent.length <= drops) {
        throw http.ClientException('Software caused connection abort');
      }
      return http.Response('[1]', 200, request: request);
    }),
    delays: const [Duration.zero, Duration.zero],
  );
  return (client, sent);
}

void main() {
  final url = Uri.parse('https://x.test/rest/v1/profiles');

  test('a read is sent again after the connection drops', () async {
    final (client, sent) = _client(2);

    final response = await client.get(url, headers: {'apikey': 'k'});

    expect(response.body, '[1]');
    expect(sent, ['GET', 'GET', 'GET']);
  });

  test('a read gives up after the last retry', () async {
    final (client, sent) = _client(9);

    await expectLater(client.get(url), throwsA(isA<http.ClientException>()));
    expect(sent, hasLength(3));
  });

  test('a write is never sent twice', () async {
    final (client, sent) = _client(1);

    await expectLater(
      client.post(url, body: '{}'),
      throwsA(isA<http.ClientException>()),
    );
    expect(sent, ['POST']);
  });

  test('a dropped connection is reported in plain words', () {
    final result = SyncResult.of([_abort, _abort]);

    expect(result.errors, [SyncResult.connectionLost]);
    expect(result.networkOnly, isTrue);
  });

  test('other errors are kept and come first', () {
    final result = SyncResult.of([_abort, 'Gagal sync transaksi Infaq: x']);

    expect(result.errors, [
      'Gagal sync transaksi Infaq: x',
      SyncResult.connectionLost,
    ]);
    expect(result.networkOnly, isFalse);
  });

  for (final (name, userInitiated, shown) in [
    ('a background sync stays quiet', false, false),
    ('a sync the user asked for says so', true, true),
  ]) {
    testWidgets('after a dropped connection, $name', (tester) async {
      final harness = AppHarness();
      await harness.start();
      whenListen(
        harness.sync,
        Stream.fromIterable([
          SyncState(
            isSuccess: false,
            errorMessages: const [SyncResult.connectionLost],
            networkOnly: true,
            userInitiated: userInitiated,
          ),
        ]),
        initialState: const SyncState(),
      );

      await tester.pumpWidget(harness.app);
      await harness.settle(tester);

      expect(
        find.textContaining('Sinkronisasi gagal: '),
        shown ? findsOneWidget : findsNothing,
      );
      harness.stop();
      await tester.pump(const Duration(seconds: 1));
    });
  }
}

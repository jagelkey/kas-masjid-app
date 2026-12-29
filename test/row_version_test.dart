// The rule that keeps an edit made on an outdated copy from replacing a newer
// one, against a stand-in for one PostgREST row.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:masjid_app/data/datasources/remote/row_version.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _v1 = '2026-12-01T08:00:00.123456+00:00';
const _v2 = '2026-12-02T08:00:00.654321+00:00';

class _Server {
  _Server(this.row);

  Map<String, dynamic>? row;
  final writes = <Uri>[];

  /// Runs right before an update, as another device would.
  void Function()? meanwhile;

  /// Row level security filtering an update: it matches nothing.
  bool refuse = false;

  late final client = SupabaseClient(
    'http://server.test',
    'key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient((request) async {
      var rows = [?row];
      if (request.method == 'PATCH') {
        writes.add(request.url);
        meanwhile?.call();
        final wanted = request.url.queryParameters['updated_at'];
        final matches =
            row != null &&
            !refuse &&
            (wanted == null ||
                DateTime.parse(wanted.substring(3)) ==
                    DateTime.parse(row!['updated_at'] as String));
        if (matches) {
          row = {
            ...row!,
            ...jsonDecode(request.body) as Map<String, dynamic>,
            'updated_at': _v2,
          };
        }
        rows = [if (matches) row!];
      }
      return http.Response(
        jsonEncode(rows),
        200,
        headers: {'content-type': 'application/json'},
        request: request,
      );
    }),
  );
}

Map<String, dynamic> _row({
  num amount = 1000,
  String updatedAt = _v1,
  String createdAt = _v1,
  String? deletedAt,
}) => {
  'id': 'a',
  'amount': amount,
  'category': 'Infaq',
  'transaction_date': '2026-12-01T08:00:00+00:00',
  'proof_url': null,
  'created_at': createdAt,
  'updated_at': updatedAt,
  'deleted_at': deletedAt,
};

Future<Map<String, dynamic>?> _send(
  _Server server, {
  required String? base,
  num amount = 2000,
}) => updateIfUnchanged(server.client, 'transactions', 'a', {
  'amount': amount,
  'category': 'Infaq',
  'transaction_date': '2026-12-01T08:00:00.000Z',
  'proof_url': null,
}, base: base);

void main() {
  test('writes over the version the edit was made on', () async {
    final server = _Server(_row());

    final row = await _send(server, base: _v1);

    expect(row!['amount'], 2000);
    expect(
      server.writes.single.queryParameters['updated_at'],
      'eq.2026-12-01T08:00:00.123456Z',
    );
  });

  test('leaves a row changed elsewhere alone', () async {
    final server = _Server(_row(amount: 3000, updatedAt: _v2));

    await expectLater(
      _send(server, base: _v1),
      throwsA(
        isA<SyncConflictException>().having(
          (e) => '$e',
          'message',
          allOf(
            startsWith(syncConflictPrefix),
            contains('Di server: Infaq · Rp 3.000'),
            contains('Versi Anda: Infaq · Rp 2.000'),
          ),
        ),
      ),
    );
    expect(server.writes, isEmpty);
    expect(server.row!['amount'], 3000);
  });

  test('catches a change that lands just before the write', () async {
    final server = _Server(_row());
    server.meanwhile = () => server.row = _row(amount: 3000, updatedAt: _v2);

    await expectLater(
      _send(server, base: _v1),
      throwsA(isA<SyncConflictException>()),
    );
    expect(server.row!['amount'], 3000);
  });

  test('a refused write is not reported as a conflict', () async {
    final server = _Server(_row())..refuse = true;

    await expectLater(
      _send(server, base: _v1),
      throwsA(isA<PostgrestException>()),
    );
  });

  test('writes nothing when the server already says the same', () async {
    final server = _Server(_row(amount: 2000, updatedAt: _v2));

    final row = await _send(server, base: _v1);

    expect(row!['updated_at'], _v2);
    expect(server.writes, isEmpty);
  });

  test('returns a row deleted elsewhere without touching it', () async {
    final server = _Server(_row(deletedAt: _v2, updatedAt: _v2));

    final row = await _send(server, base: _v1);

    expect(row!['deleted_at'], _v2);
    expect(server.writes, isEmpty);
  });

  test('returns null for a row the server does not have', () async {
    expect(await _send(_Server(null), base: _v1), isNull);
  });

  test('without a version, only a never edited row is written', () async {
    expect((await _send(_Server(_row()), base: null))!['amount'], 2000);
    await expectLater(
      _send(_Server(_row(updatedAt: _v2)), base: null),
      throwsA(isA<SyncConflictException>()),
    );
  });

  test('a version from before the upgrade is compared to the second', () {
    final seconds = DateTime.parse(_v1).millisecondsSinceEpoch ~/ 1000;

    expect(sameVersion('$secondsVersionPrefix$seconds', _v1), isTrue);
    expect(sameVersion('$secondsVersionPrefix$seconds', _v2), isFalse);
    expect(sameVersion('2026-12-01T08:00:00.123456Z', _v1), isTrue);
  });
}

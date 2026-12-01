// In-memory stand-in for the parts of Supabase the app talks to: PostgREST
// (select/filter/order/page, insert, upsert, update), Auth password sign-in,
// Storage uploads and the admin-users Edge Function. Requests go through the
// real supabase client, so URLs, filters and payloads are the production ones.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class FakeSupabase {
  final Map<String, List<Map<String, dynamic>>> tables = {
    for (final name in [
      'profiles',
      'transactions',
      'activities',
      'mosque_profiles',
      'audit_logs',
      'qurban_packages',
      'qurban_participants',
      'qurban_payments',
    ])
      name: <Map<String, dynamic>>[],
  };

  /// Every request as "METHOD /path?query".
  final List<String> requests = [];
  final List<String> uploads = [];

  /// Tables whose writes are refused the way RLS refuses an INSERT.
  final Set<String> insertForbidden = {};

  /// Tables whose UPDATEs silently match nothing, the way RLS refuses them.
  final Set<String> updateForbidden = {};

  /// Simulates a project where the received_at migration isn't applied.
  bool hasReceivedAt = true;

  /// Runs while a write request is "in flight".
  Future<void> Function(String method, String table)? onWrite;

  String signedInUserId = 'user-admin';
  final Map<String, String> passwords = {};
  var _clock = DateTime.utc(2026, 12, 1);
  var _ids = 0;

  String tick() {
    _clock = _clock.add(const Duration(seconds: 1));
    return _clock.toIso8601String().replaceFirst('Z', '+00:00');
  }

  Map<String, dynamic> seed(String table, Map<String, dynamic> row) {
    final stamp = tick();
    final full = <String, dynamic>{
      'id': row['id'] ?? 'srv-${++_ids}',
      'created_at': stamp,
      'updated_at': stamp,
      if (table == 'audit_logs' && hasReceivedAt) 'received_at': stamp,
      if (table != 'profiles' &&
          table != 'audit_logs' &&
          table != 'mosque_profiles')
        'deleted_at': null,
      ...row,
    };
    tables[table]!.add(full);
    return full;
  }

  Map<String, dynamic> addAccount(
    String id,
    String email, {
    String role = 'admin',
    String password = 'secret123',
  }) {
    passwords[email] = password;
    return seed('profiles', {
      'id': id,
      'email': email,
      'username': email.split('@').first,
      'full_name': email.split('@').first,
      'role': role,
    });
  }

  Map<String, dynamic>? find(String table, String id) {
    for (final row in tables[table]!) {
      if (row['id'] == id) return row;
    }
    return null;
  }

  http.Client get httpClient => MockClient(_handle);

  Future<SupabaseClient> signedInClient({String id = 'user-admin'}) async {
    if (find('profiles', id) == null) addAccount(id, '$id@masjid.test');
    final client = SupabaseClient(
      'http://localhost:54321',
      'test-anon-key',
      httpClient: httpClient,
      authOptions: const AuthClientOptions(
        autoRefreshToken: false,
        authFlowType: AuthFlowType.implicit,
      ),
    );
    await client.auth.signInWithPassword(
      email: find('profiles', id)!['email'] as String,
      password: 'secret123',
    );
    return client;
  }

  Map<String, dynamic> _session(Map<String, dynamic> profile) {
    String part(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    final user = {
      'id': profile['id'],
      'email': profile['email'],
      'aud': 'authenticated',
      'created_at': profile['created_at'],
      'app_metadata': <String, dynamic>{},
      'user_metadata': {
        'full_name': profile['full_name'],
        'username': profile['username'],
      },
    };
    return {
      'access_token':
          '${part({'alg': 'HS256'})}.'
          '${part({'sub': profile['id'], 'exp': exp})}.sig',
      'token_type': 'bearer',
      'expires_in': 3600,
      'refresh_token': 'refresh',
      'user': user,
    };
  }

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    requests.add('${request.method} $path?${request.url.query}');

    if (path == '/auth/v1/token') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final email = body['email'] as String?;
      final profile = tables['profiles']!
          .where((p) => p['email'] == email)
          .firstOrNull;
      if (profile == null || passwords[email] != body['password']) {
        return _json(request, {
          'error': 'invalid_grant',
          'error_description': 'Invalid login credentials',
          'msg': 'Invalid login credentials',
        }, 400);
      }
      signedInUserId = profile['id'] as String;
      return _json(request, _session(profile));
    }
    if (path.startsWith('/auth/v1/logout')) return _json(request, {}, 204);
    if (path.startsWith('/storage/v1/object/')) {
      uploads.add(path.substring('/storage/v1/object/'.length));
      return _json(request, {'Key': uploads.last});
    }
    if (path == '/functions/v1/admin-users') return _adminUsers(request);
    if (path.startsWith('/rest/v1/')) {
      return _rest(request, path.substring('/rest/v1/'.length));
    }
    return _json(request, {'message': 'not found'}, 404);
  }

  http.Response _adminUsers(http.Request request) {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final profiles = tables['profiles']!;
    switch (body['action']) {
      case 'create':
        if (profiles.any((p) => p['email'] == body['email'])) {
          return _json(request, {
            'success': false,
            'error':
                'A user with this email address has already been registered',
          }, 500);
        }
        passwords[body['email']] = body['password'];
        final row = seed('profiles', {
          'email': body['email'],
          'username': body['username'],
          'full_name': body['full_name'],
          'role': body['role'],
        });
        return _json(request, {'success': true, 'user_id': row['id']});
      case 'update':
        final row = find('profiles', body['user_id'])!;
        for (final key in ['email', 'username', 'full_name', 'role']) {
          if (body[key] != null) row[key] = body[key];
        }
        if (body['password'] != null) {
          passwords[row['email']] = body['password'];
        }
        row['updated_at'] = tick();
        return _json(request, {
          'success': true,
          'user_id': row['id'],
          'updated_at': row['updated_at'],
        });
      case 'delete':
        profiles.removeWhere((p) => p['id'] == body['user_id']);
        return _json(request, {'success': true});
    }
    return _json(request, {'success': false, 'error': 'Unknown action'}, 400);
  }

  Future<http.Response> _rest(http.Request request, String table) async {
    final rows = tables[table];
    if (rows == null) return _json(request, {'message': 'no table'}, 404);
    final params = request.url.queryParametersAll;
    final wantsObject =
        request.headers['Accept']?.contains('pgrst.object') ?? false;

    // Columns referenced by the query must exist.
    if (table == 'audit_logs' &&
        !hasReceivedAt &&
        request.url.query.contains('received_at')) {
      return _json(request, {
        'code': '42703',
        'message': 'column audit_logs.received_at does not exist',
      }, 400);
    }

    List<Map<String, dynamic>> result;
    switch (request.method) {
      case 'GET':
        result = rows.where((r) => _matches(r, params)).toList();
        final order = params['order']?.expand((o) => o.split(',')).toList();
        if (order != null) {
          result.sort((a, b) {
            for (final clause in order) {
              final parts = clause.split('.');
              var c = _compare(a[parts[0]], b[parts[0]]);
              if (parts.length > 1 && parts[1] == 'desc') c = -c;
              if (c != 0) return c;
            }
            return 0;
          });
        }
        final offset = int.parse(params['offset']?.first ?? '0');
        final limit = int.parse(params['limit']?.first ?? '100000');
        result = result.skip(offset).take(limit).toList();
      case 'POST':
        if (insertForbidden.contains(table)) {
          return _json(request, {
            'code': '42501',
            'message': 'new row violates row-level security policy',
          }, 403);
        }
        await onWrite?.call('POST', table);
        final decoded = jsonDecode(request.body);
        final incoming = (decoded is List ? decoded : [decoded])
            .cast<Map<String, dynamic>>();
        final upsert =
            request.headers['Prefer']?.contains('resolution=') ?? false;
        result = [];
        for (final item in incoming) {
          final existing = item['id'] == null
              ? null
              : find(table, item['id'] as String);
          if (existing == null) {
            result.add(seed(table, item));
          } else if (upsert) {
            existing
              ..addAll(item)
              ..['updated_at'] = tick();
            result.add(existing);
          } else {
            return _json(request, {
              'code': '23505',
              'message': 'duplicate key value violates unique constraint',
            }, 409);
          }
        }
      case 'PATCH':
        if (updateForbidden.contains(table)) {
          result = [];
          break;
        }
        await onWrite?.call('PATCH', table);
        final changes = jsonDecode(request.body) as Map<String, dynamic>;
        result = rows.where((r) => _matches(r, params)).toList();
        for (final row in result) {
          row
            ..addAll(changes)
            ..['updated_at'] = tick();
        }
      default:
        return _json(request, {'message': 'method not allowed'}, 405);
    }

    if (wantsObject) {
      if (result.length != 1) {
        return _json(request, {
          'code': 'PGRST116',
          'message': 'JSON object requested, multiple (or no) rows returned',
          'details': 'Results contain ${result.length} rows',
        }, 406);
      }
      return _json(request, result.single);
    }
    final returnsRows =
        request.method == 'GET' ||
        (request.headers['Prefer']?.contains('return=representation') ?? false);
    return returnsRows
        ? _json(request, result)
        : http.Response('', 201, request: request);
  }

  bool _matches(Map<String, dynamic> row, Map<String, List<String>> params) {
    const reserved = {'select', 'order', 'limit', 'offset', 'on_conflict'};
    for (final entry in params.entries) {
      if (reserved.contains(entry.key) || entry.key == 'columns') continue;
      for (final raw in entry.value) {
        if (entry.key == 'or') {
          final m = RegExp(
            r'^\((\w+)\.gt\."([^"]+)",and\(\1\.eq\."\2",id\.gt\."([^"]+)"\)\)$',
          ).firstMatch(raw);
          if (m == null) throw StateError('Unsupported or filter: $raw');
          final c = _compare(row[m[1]], m[2]);
          if (!(c > 0 || (c == 0 && _compare(row['id'], m[3]) > 0))) {
            return false;
          }
          continue;
        }
        final dot = raw.indexOf('.');
        final op = raw.substring(0, dot);
        final value = raw.substring(dot + 1);
        final actual = row[entry.key];
        final ok = switch (op) {
          'eq' => '$actual' == value,
          'gt' => actual != null && _compare(actual, value) > 0,
          'gte' => actual != null && _compare(actual, value) >= 0,
          'is' => value == 'null' && actual == null,
          'in' =>
            value
                .substring(1, value.length - 1)
                .split(',')
                .map((v) => v.replaceAll('"', ''))
                .contains('$actual'),
          _ => throw StateError('Unsupported operator: $op'),
        };
        if (!ok) return false;
      }
    }
    return true;
  }

  int _compare(Object? a, Object? b) {
    final da = DateTime.tryParse('$a');
    final db = DateTime.tryParse('$b');
    if (da != null && db != null) return da.compareTo(db);
    return '$a'.compareTo('$b');
  }

  http.Response _json(http.Request request, Object body, [int status = 200]) {
    return http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      request: request,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }
}

/// Backs flutter_secure_storage with a map for the duration of a test.
Map<String, String> mockSecureStorage() {
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final store = <String, String>{};
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
        final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
        final key = args['key'] as String?;
        switch (call.method) {
          case 'write':
            store[key!] = args['value'] as String;
          case 'read':
            return store[key];
          case 'delete':
            store.remove(key);
          case 'deleteAll':
            store.clear();
          case 'containsKey':
            return store.containsKey(key);
          case 'readAll':
            return store;
        }
        return null;
      });
  return store;
}

// Keeps an edit made on an outdated copy from replacing a newer one.
//
// Every synced row remembers the server `updated_at` it was last seen at
// (column server_version). An edit is written only if the server row still has
// that version; the `updated_at` filter on the UPDATE makes the check atomic.

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Start of the message stored on a row that was changed elsewhere. Sync
/// Center uses it to offer "which version" instead of a plain retry.
const syncConflictPrefix = 'Konflik: ';

/// Version of a row synced before versions were recorded (local schema v8 and
/// older), known only to the second.
const secondsVersionPrefix = 's:';

/// The server row was changed after the copy this device edited.
class SyncConflictException implements Exception {
  SyncConflictException(this.mine, this.server);

  final Map<String, dynamic> mine;
  final Map<String, dynamic> server;

  @override
  String toString() =>
      '${syncConflictPrefix}data ini sudah diubah di perangkat lain.\n'
      '${serverLine(server)}\n'
      'Versi Anda: ${_describe(mine)}';

  /// The line of the message that says what the server holds.
  static String serverLine(Map<String, dynamic> row) =>
      'Di server: ${_describe(row)}';

  static String _describe(Map<String, dynamic> row) {
    final money = NumberFormat.currency(
      locale: 'id_ID',
      symbol: 'Rp ',
      decimalDigits: 0,
    );
    final parts = <String>[
      for (final key in const ['category', 'title', 'name', 'full_name'])
        if (row[key] != null) '${row[key]}',
      // A user account.
      if ((row['username'] as String?)?.isNotEmpty ?? false)
        '@${row['username']}',
      if (row['role'] != null) 'peran ${row['role']}',
      if (row['email'] != null) '${row['email']}',
      for (final key in const ['amount', 'monthly_amount'])
        if (row[key] is num) money.format(row[key]),
      for (final key in const [
        'description',
        'note',
        'address',
        'phone',
        'pic_name',
      ])
        if ((row[key] as String?)?.isNotEmpty ?? false) '${row[key]}',
      for (final key in const [
        'transaction_date',
        'payment_date',
        'activity_date',
      ])
        if (DateTime.tryParse('${row[key]}') case final date?)
          DateFormat('dd/MM/yyyy').format(date.toLocal()),
    ];
    // One line, whatever the fields hold.
    return parts.join(' · ').replaceAll('\n', ' ');
  }
}

bool sameVersion(String base, String current) {
  final now = DateTime.tryParse(current);
  if (base.startsWith(secondsVersionPrefix)) {
    return now != null &&
        now.millisecondsSinceEpoch ~/ 1000 ==
            int.tryParse(base.substring(secondsVersionPrefix.length));
  }
  if (base == current) return true;
  final then = DateTime.tryParse(base);
  return then != null && now != null && then.isAtSameMomentAs(now);
}

/// Writes [data] over row [remoteId] only if nobody changed it since version
/// [base]. Returns the server row as it now stands (with `deleted_at` set when
/// it was deleted elsewhere), or null when the server has no such row.
///
/// Without a [base] the write is allowed only on a row never edited since it
/// was inserted.
///
/// [alsoMine] are values the caller sends some other way: they are compared and
/// shown in a conflict like [data], but not written here.
Future<Map<String, dynamic>?> updateIfUnchanged(
  SupabaseClient client,
  String table,
  String remoteId,
  Map<String, dynamic> data, {
  required String? base,
  Map<String, dynamic> alsoMine = const {},
}) async {
  Future<Map<String, dynamic>?> read() =>
      client.from(table).select().eq('id', remoteId).maybeSingle();

  var current = await read();
  // Twice: once more when the row changed between the read and the write.
  for (var attempt = 0; attempt < 2; attempt++) {
    if (current == null) return null;
    if (current['deleted_at'] != null) return current;
    // Already says what we want, e.g. a retry whose first answer was lost.
    if (_sameContent(current, {...alsoMine, ...data})) return current;

    final version = current['updated_at'] as String?;
    final unchanged =
        version == null ||
        (base == null
            ? version == current['created_at']
            : sameVersion(base, version));
    if (!unchanged) break;

    var query = client.from(table).update(data).eq('id', remoteId);
    if (version != null) {
      query = query.eq('updated_at', version.replaceFirst('+00:00', 'Z'));
    }
    final rows = await query.select();
    if (rows.isNotEmpty) return rows.first;

    current = await read();
    if (current != null && current['updated_at'] == version) {
      // Nobody changed it, so row level security refused the write.
      throw const PostgrestException(
        message: 'server menolak perubahan (role Anda tidak berhak)',
        code: 'PGRST116',
      );
    }
  }
  throw SyncConflictException({...alsoMine, ...data}, current!);
}

bool _sameContent(Map<String, dynamic> server, Map<String, dynamic> data) =>
    data.entries.every(
      (e) => e.key == 'id' || _sameValue(server[e.key], e.value),
    );

bool _sameValue(Object? server, Object? mine) {
  if (server is List && mine is List) return listEquals(server, mine);
  if (server is String && mine is String && server != mine) {
    final a = DateTime.tryParse(server);
    final b = DateTime.tryParse(mine);
    // The local database keeps dates to the second.
    return a != null &&
        b != null &&
        a.millisecondsSinceEpoch ~/ 1000 == b.millisecondsSinceEpoch ~/ 1000;
  }
  return server == mine;
}

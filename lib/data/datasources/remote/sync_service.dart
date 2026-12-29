import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:injectable/injectable.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/constants/env.dart';
import 'package:masjid_app/core/services/admin_user_service.dart';
import 'package:masjid_app/core/utils/web_image.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/data/datasources/remote/row_version.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart'
    show ProfilePlaceholder;
import 'package:masjid_app/domain/entities/transaction.dart' as domain;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

class SyncResult {
  final bool isSuccess;
  final List<String> errors;

  /// The only thing that went wrong is the connection.
  final bool networkOnly;

  SyncResult({
    required this.isSuccess,
    this.errors = const [],
    this.networkOnly = false,
  });

  factory SyncResult.success() => SyncResult(isSuccess: true);
  factory SyncResult.failure(List<String> errors) =>
      SyncResult(isSuccess: false, errors: errors);

  static const connectionLost =
      'Koneksi internet terputus saat sinkronisasi. Data tetap tersimpan di '
      'HP dan akan dikirim ulang.';

  static final _networkError = RegExp(
    'ClientException|SocketException|TimeoutException|HandshakeException|'
    'AuthRetryableFetchException',
  );

  /// Dropped connections read as one plain sentence, not as exceptions with
  /// server addresses; other errors stay, and come first.
  factory SyncResult.of(List<String> errors) {
    if (errors.isEmpty) return SyncResult.success();
    final others = errors.where((e) => !_networkError.hasMatch(e)).toList();
    if (others.length == errors.length) return SyncResult.failure(errors);
    return SyncResult(
      isSuccess: false,
      errors: [...others, connectionLost],
      networkOnly: others.isEmpty,
    );
  }
}

/// The server refused a write in a way a retry cannot fix (e.g. RLS silently
/// filtered a soft-delete).
class SyncRejectedException implements Exception {
  final String message;
  const SyncRejectedException(this.message);

  @override
  String toString() => message;
}

@lazySingleton
class SyncService {
  final _selfRole = StreamController<String>.broadcast();

  /// The signed-in user's role as the server reported it on each users pull.
  Stream<String> get selfRoleUpdates => _selfRole.stream;

  // --- Audit Logs Sync ---

  Future<List<String>> _pushAuditLogs() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.auditLogs)..where(
              (t) => t.syncStatus.equals(domain.SyncStatus.pendingCreate.index),
            ))
            .get();

    for (final log in pending) {
      try {
        // Generate and persist the remote id BEFORE the insert so a retry after
        // a lost response re-sends the same id (upsert => no duplicate log).
        final remoteId = log.remoteId ?? const Uuid().v4();
        if (log.remoteId == null) {
          await (_db.update(_db.auditLogs)..where((r) => r.id.equals(log.id)))
              .write(AuditLogsCompanion(remoteId: Value(remoteId)));
        }

        final data = {
          'id': remoteId,
          'user_id': log.userId,
          'action': log.action,
          'table_name': log.targetTable,
          'record_id': log.recordId,
          'description': log.description,
          'created_at': _utcIso(log.createdAt),
          // created_by is deliberately NOT sent: the server stamps it from
          // auth.uid() (unforgeable), which is the column auditors can trust.
          // user_id above is only the app's best guess at the actor and can be
          // anything the client wrote locally.
        };

        // Plain insert, no .select() back and no upsert: audit_logs SELECT is
        // restricted to admin/ketua, and Postgres applies SELECT policies to
        // INSERT ... ON CONFLICT (even DO NOTHING), so upsert(ignoreDuplicates)
        // failed RLS (42501) for every other role and left their logs stuck
        // pendingCreate forever. Idempotency comes from the client-supplied id
        // instead: a retry after a lost response hits 23505, meaning the row
        // is already on the server.
        try {
          await _supabase!.from('audit_logs').insert(data);
        } on PostgrestException catch (e) {
          if (e.code != '23505') rethrow;
        }

        await (_db.update(
          _db.auditLogs,
        )..where((r) => r.id.equals(log.id))).write(
          AuditLogsCompanion(syncStatus: Value(domain.SyncStatus.synced)),
        );
      } catch (e) {
        final msg = 'Gagal sync audit log ${log.id}: $e';
        debugPrint(msg);
        errors.add(msg);
      }
    }
    return errors;
  }

  Future<List<String>> _pullAuditLogs() async {
    final errors = <String>[];
    String? newestInsertedAt;
    try {
      // Cursor on the SERVER-stamped inserted_at (migration 20260721), not
      // the client-supplied created_at: a log another device wrote offline
      // long ago and uploaded late has an old created_at and used to land
      // behind the cursor forever. Projects without that migration yet fall
      // back to created_at.
      Future<bool> onRow(Map<String, dynamic> remote) async {
        final inserted = remote['inserted_at']?.toString();
        if (inserted != null) newestInsertedAt = inserted;
        {
          final remoteId = remote['id'] as String;
          final localRows = await (_db.select(
            _db.auditLogs,
          )..where((t) => t.remoteId.equals(remoteId))).get();
          final local = localRows.isEmpty ? null : localRows.first;

          if (local == null) {
            await _db
                .into(_db.auditLogs)
                .insert(
                  AuditLogsCompanion(
                    remoteId: Value(remoteId),
                    userId: Value(remote['user_id'] ?? ''),
                    action: Value(remote['action'] ?? ''),
                    targetTable: Value(remote['table_name']),
                    recordId: Value(remote['record_id']),
                    description: Value(remote['description']),
                    createdAt: Value(DateTime.parse(remote['created_at'])),
                    syncStatus: Value(domain.SyncStatus.synced),
                  ),
                );
          }
        }
        return true;
      }

      try {
        await _pullPages('audit_logs', onRow, cursorColumn: 'inserted_at');
      } on PostgrestException catch (e) {
        if (e.code != '42703') rethrow; // undefined column: old schema
        _pullCursors = {
          ..._pullCursors,
          'audit_logs': await _maxSyncedTimestamp(
            _db.auditLogs,
            _db.auditLogs.createdAt,
            _db.auditLogs.syncStatus,
          ),
        };
        await _pullPages('audit_logs', onRow, cursorColumn: 'created_at');
      }
    } catch (e) {
      final msg = 'Gagal pull audit logs: $e';
      debugPrint(msg);
      errors.add(msg);
    } finally {
      // Persist progress even after a partial pull: rows arrive in cursor
      // order, so everything up to newestInsertedAt is stored locally.
      final newest = newestInsertedAt;
      if (newest != null) await _saveAuditCursor(newest);
    }
    return errors;
  }

  String get _auditCursorKey => 'sync_cursor.audit_logs.${Env.supabaseUrl}';

  /// The audit-log cursor lives outside Drift because it is a SERVER
  /// timestamp (inserted_at) that no local column stores.
  Future<DateTime?> _loadAuditCursor() async {
    try {
      // A wiped/fresh local log table must re-pull everything regardless of
      // what an earlier install remembered.
      final anySynced =
          await (_db.select(_db.auditLogs)
                ..where(
                  (t) => t.syncStatus.equals(domain.SyncStatus.synced.index),
                )
                ..limit(1))
              .getSingleOrNull();
      if (anySynced == null) return null;
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_auditCursorKey);
      if (saved != null) return DateTime.tryParse(saved);
    } catch (e) {
      debugPrint('Audit cursor unavailable: $e');
    }
    // First run on this version: fall back to the (client) created_at max.
    // Older server rows all share inserted_at = migration time, so this
    // re-downloads them once (deduped by id) and recovers any missed logs.
    return _maxSyncedTimestamp(
      _db.auditLogs,
      _db.auditLogs.createdAt,
      _db.auditLogs.syncStatus,
    );
  }

  Future<void> _saveAuditCursor(String insertedAt) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_auditCursorKey, insertedAt);
    } catch (e) {
      debugPrint('Could not save audit cursor: $e');
    }
  }

  final AppDatabase _db;
  late final SupabaseClient? _supabase;
  late final AdminUserService _adminUserService;
  StreamSubscription? _connectivitySubscription;
  StreamSubscription? _authSubscription;
  StreamSubscription<int>? _pendingSubscription;
  Timer? _autoSyncTimer;

  /// A sync was asked for (or new local edits appeared) while one was
  /// running: run once more when it ends instead of dropping the request.
  bool _resyncRequested = false;
  int _lastPendingCount = 0;

  /// Waits before trying again after the connection dropped; after the last
  /// one it is left to the next edit, reconnect or app resume.
  static const _networkRetryDelays = [
    Duration(seconds: 15),
    Duration(minutes: 1),
    Duration(minutes: 5),
  ];
  int _networkRetries = 0;

  /// Delay between a local write and the automatic push, so a burst of edits
  /// (a form save writes the row + its audit log) goes up in one sync.
  @visibleForTesting
  static Duration autoSyncDebounce = const Duration(seconds: 3);

  bool _isSyncing = false;
  final StreamController<bool> _isSyncingController =
      StreamController<bool>.broadcast();
  Stream<bool> get isSyncing => _isSyncingController.stream;

  final StreamController<SyncResult> _syncResultController =
      StreamController<SyncResult>.broadcast();
  Stream<SyncResult> get onSyncResult => _syncResultController.stream;

  SyncService(this._db) {
    try {
      _supabase = Supabase.instance.client;
      _adminUserService = AdminUserService(_supabase);

      // Only listen to connectivity if Supabase is initialized
      if (_supabase != null) {
        _initConnectivityListener();
        // Sync right after a login too. Previously sync only ran when the
        // (app-lifetime) SyncCubit was created or connectivity changed, so a
        // user who logged in after someone else logged out in the same app
        // session saw no data until they pressed sync by hand.
        _authSubscription = _supabase.auth.onAuthStateChange.listen((data) {
          if (data.event == AuthChangeEvent.signedIn) {
            syncData();
          }
        });
        _initAutoSync();
      }
    } catch (_) {
      _supabase = null;
      _adminUserService = const AdminUserService(null);
    }
  }

  void _initConnectivityListener() {
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      List<ConnectivityResult> results,
    ) {
      if (results.contains(ConnectivityResult.mobile) ||
          results.contains(ConnectivityResult.wifi)) {
        debugPrint('Connectivity restored. Triggering sync...');
        syncData();
      } else if (results.contains(ConnectivityResult.none)) {
        _isSyncingController.add(false); // Stop showing sync if offline
      }
    });
  }

  /// Push local edits shortly after they are saved. Previously a transaction
  /// recorded while online stayed on this phone until the app restarted,
  /// connectivity changed or someone tapped "sync": other devices never saw
  /// it, and a lost phone lost it.
  ///
  /// Triggers only when the number of pending rows GROWS. Sync's own writes
  /// (pulls insert synced rows, pushes mark rows synced) never grow it, so
  /// this cannot loop.
  void _initAutoSync() {
    _pendingSubscription = watchPendingCount().listen((count) {
      final grew = count > _lastPendingCount;
      _lastPendingCount = count;
      if (!grew) return;
      if (_isSyncing) {
        _resyncRequested = true;
      } else {
        _scheduleAutoSync();
      }
    }, onError: (Object e) => debugPrint('Pending-count watch failed: $e'));
  }

  void _scheduleAutoSync([Duration? delay]) {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer(delay ?? autoSyncDebounce, () async {
      _autoSyncTimer = null;
      // Offline: the connectivity listener syncs once the network is back.
      // Trying now would only raise a "Sinkronisasi gagal" toast per edit.
      try {
        final net = await Connectivity().checkConnectivity();
        if (net.every((r) => r == ConnectivityResult.none)) return;
      } catch (_) {}
      syncData();
    });
  }

  /// Rows waiting to be pushed (excluding ones the server permanently
  /// rejected at their current revision), across every synced table.
  Stream<int> watchPendingCount() {
    final synced = domain.SyncStatus.synced.index;
    String tracked(String table) =>
        '(SELECT COUNT(*) FROM $table WHERE sync_status <> $synced '
        'AND $_notRejectedSql)';
    String plain(String table) =>
        '(SELECT COUNT(*) FROM $table WHERE sync_status <> $synced)';
    final sql =
        'SELECT ${[tracked('transactions'), tracked('qurban_packages'), tracked('qurban_participants'), tracked('qurban_payments'), tracked('activities'), tracked('mosque_profiles'), tracked('users'), plain('audit_logs')].join(' + ')} AS c';
    return _db
        .customSelect(
          sql,
          readsFrom: {
            _db.transactions,
            _db.qurbanPackages,
            _db.qurbanParticipants,
            _db.qurbanPayments,
            _db.activities,
            _db.mosqueProfiles,
            _db.users,
            _db.auditLogs,
          },
        )
        .watchSingle()
        .map((row) => row.read<int>('c'))
        .distinct();
  }

  void dispose() {
    _pendingSubscription?.cancel();
    _autoSyncTimer?.cancel();
    _connectivitySubscription?.cancel();
    _authSubscription?.cancel();
    _isSyncingController.close();
    _syncResultController.close();
  }

  // Soft-delete payload. We UPDATE deleted_at instead of hard-DELETEing so the
  // removal reaches other devices on their next pull -- a hard DELETE was
  // invisible to pulls (they only insert/update), leaving already-synced
  // devices holding the row forever with permanently wrong balances/totals.
  // handle_updated_at() bumps updated_at on this UPDATE, so the pull cursor
  // observes the tombstone.
  Map<String, dynamic> _deletedAtPayload() => {
    'deleted_at': DateTime.now().toUtc().toIso8601String(),
  };

  // --- Pull cursors -----------------------------------------------------------
  //
  // Each pull fetches only rows changed since the newest row this device has
  // already synced. Two bugs used to make that cursor skip remote changes
  // forever:
  //  1. Drift hands DateTimes back in LOCAL time, and toIso8601String() on a
  //     local DateTime has no offset, so PostgREST read "10:30" (WIB) as
  //     10:30Z -- 7-9 hours in the future. Everything other devices changed
  //     in that window was never pulled.
  //  2. Pushes run before pulls and stamp pushed rows with the server's
  //     updated_at, so the cursor jumped past remote rows this device had not
  //     downloaded yet.
  // Fix: snapshot every cursor BEFORE any push, send it as UTC, overlap a
  // little (server updated_at is the transaction START time, so a row can
  // commit slightly "in the past"), and page with an (updated_at, id) keyset
  // so rows sharing one timestamp are never dropped at a page boundary. All
  // merges below are idempotent, so the overlap only costs a re-download.
  static const _pullOverlap = Duration(minutes: 2);
  static const _pullPageSize = 500;
  Map<String, DateTime?> _pullCursors = const {};

  Future<DateTime?> _maxSyncedTimestamp(
    TableInfo table,
    GeneratedColumn<DateTime> column,
    GeneratedColumn<int> syncStatus,
  ) async {
    final row =
        await (_db.selectOnly(table)
              ..addColumns([column.max()])
              ..where(syncStatus.equals(domain.SyncStatus.synced.index)))
            .getSingleOrNull();
    return row?.read(column.max());
  }

  Future<Map<String, DateTime?>> _snapshotPullCursors() async => {
    'transactions': await _maxSyncedTimestamp(
      _db.transactions,
      _db.transactions.updatedAt,
      _db.transactions.syncStatus,
    ),
    'qurban_packages': await _maxSyncedTimestamp(
      _db.qurbanPackages,
      _db.qurbanPackages.updatedAt,
      _db.qurbanPackages.syncStatus,
    ),
    'qurban_participants': await _maxSyncedTimestamp(
      _db.qurbanParticipants,
      _db.qurbanParticipants.updatedAt,
      _db.qurbanParticipants.syncStatus,
    ),
    'qurban_payments': await _maxSyncedTimestamp(
      _db.qurbanPayments,
      _db.qurbanPayments.updatedAt,
      _db.qurbanPayments.syncStatus,
    ),
    'activities': await _maxSyncedTimestamp(
      _db.activities,
      _db.activities.updatedAt,
      _db.activities.syncStatus,
    ),
    'audit_logs': await _loadAuditCursor(),
  };

  /// UTC ISO-8601 with a `Z` suffix -- never a bare local time, and never a
  /// `+00:00` offset whose `+` could be mangled in a query string.
  static String _utcIso(DateTime value) => value.toUtc().toIso8601String();

  /// Set while settling a conflict: the pull merges this row and nothing else.
  Map<String, dynamic>? _onlyRow;

  /// Streams every remote row of [table] changed since this sync's cursor, in
  /// (cursorColumn, id) order. [onRow] returns false to stop early without
  /// error (rows after it are left for the next sync).
  Future<void> _pullPages(
    String table,
    Future<bool> Function(Map<String, dynamic> row) onRow, {
    String cursorColumn = 'updated_at',
  }) async {
    final only = _onlyRow;
    if (only != null) {
      await onRow(only);
      return;
    }
    final since = _pullCursors[table];
    String? lastTs;
    String? lastId;
    while (true) {
      var query = _supabase!.from(table).select();
      if (lastTs != null) {
        query = query.or(
          '$cursorColumn.gt."$lastTs",'
          'and($cursorColumn.eq."$lastTs",id.gt."$lastId")',
        );
      } else if (since != null) {
        query = query.gte(cursorColumn, _utcIso(since.subtract(_pullOverlap)));
      }
      final page = await query
          .order(cursorColumn, ascending: true)
          .order('id', ascending: true)
          .limit(_pullPageSize);
      for (final row in page) {
        if (!await onRow(row)) return;
      }
      if (page.length < _pullPageSize) return;
      lastTs = _utcIso(DateTime.parse(page.last[cursorColumn] as String));
      lastId = page.last['id'].toString();
    }
  }

  // --- Push bookkeeping (schema v8: local_revision / sync_error) -------------

  /// Rows the server permanently rejected at their current revision are not
  /// retried until they change again (see [SyncTracking]).
  static const _notRejectedSql =
      '(sync_error IS NULL OR sync_error_revision IS NOT local_revision)';

  Expression<bool> _notRejected() =>
      const CustomExpression<bool>(_notRejectedSql);

  /// Errors that will fail identically on every retry: permission (RLS),
  /// constraint/data violations, ".single()" matching no row, and our own
  /// verified-delete refusal. Network/timeouts and "dependency not synced
  /// yet" are NOT permanent.
  bool _isPermanentRejection(Object e) {
    if (e is SyncRejectedException || e is SyncConflictException) return true;
    if (e is PostgrestException) {
      final code = e.code ?? '';
      // 42501 without a live session is the anon role after a logout or a
      // revoked refresh mid-sync -- not a verdict on the row itself.
      if (code == '42501') return _supabase?.auth.currentSession != null;
      // 23503 = parent row not on the server (yet): retry once it syncs.
      if (code == '23503') return false;
      return code == 'PGRST116' ||
          code.startsWith('23') ||
          code.startsWith('22');
    }
    return false;
  }

  /// Records a permanent rejection on the row (at the revision that was
  /// pushed) so it stops failing every sync and shows up in Sync Center.
  Future<void> _recordRejection(
    TableInfo table,
    int localId,
    int revision,
    Object error,
  ) async {
    final message = error is PostgrestException
        ? '${error.message}${error.code == null ? '' : ' (${error.code})'}'
        : error.toString().replaceFirst('Exception: ', '');
    await _db.customUpdate(
      'UPDATE ${table.actualTableName} '
      'SET sync_error = ?, sync_error_revision = ? WHERE id = ?',
      variables: [
        Variable.withString(message),
        Variable.withInt(revision),
        Variable.withInt(localId),
      ],
      updates: {table},
    );
  }

  /// Handles a push failure: permanent rejections are recorded on the row,
  /// everything else is reported for retry. Returns the message to surface.
  Future<String> _pushFailed(
    TableInfo table,
    int localId,
    int revision,
    String label,
    Object error,
  ) async {
    if (_isPermanentRejection(error)) {
      await _recordRejection(table, localId, revision, error);
      return '$label ditolak server (lihat Sync Center): $error';
    }
    return '$label: $error';
  }

  /// Marks a pushed row synced -- but only if it was not edited while the
  /// upload was in flight. Otherwise the row stays pending (a pendingCreate
  /// becomes pendingUpdate, since the server now has it) so the newer edit is
  /// pushed next time instead of being silently dropped. Returns true when
  /// the row was marked synced.
  Future<bool> _commitPush(
    TableInfo table, {
    required int localId,
    required int revision,
    required Future<void> Function() markSynced,
    String? remoteId,
    String? serverVersion,
  }) {
    final name = table.actualTableName;
    return _db.transaction(() async {
      final row = await _db
          .customSelect(
            'SELECT local_revision FROM $name WHERE id = ?',
            variables: [Variable.withInt(localId)],
            readsFrom: {table},
          )
          .getSingleOrNull();
      if (row == null) return false; // deleted locally meanwhile
      // Also when the row was edited meanwhile: the next push builds on what
      // was just written, and must not mistake it for someone else's change.
      await _db.customUpdate(
        'UPDATE $name SET server_version = COALESCE(?, server_version) '
        'WHERE id = ?',
        variables: [Variable<String>(serverVersion), Variable.withInt(localId)],
        updates: {table},
      );
      if (row.read<int>('local_revision') == revision) {
        await markSynced();
        await _db.customUpdate(
          'UPDATE $name SET sync_error = NULL, sync_error_revision = NULL '
          'WHERE id = ?',
          variables: [Variable.withInt(localId)],
          updates: {table},
        );
        return true;
      }
      await _db.customUpdate(
        'UPDATE $name SET '
        'sync_status = CASE WHEN sync_status = ? THEN ? ELSE sync_status END, '
        'remote_id = COALESCE(remote_id, ?), '
        'sync_error = NULL, sync_error_revision = NULL '
        'WHERE id = ?',
        variables: [
          Variable.withInt(domain.SyncStatus.pendingCreate.index),
          Variable.withInt(domain.SyncStatus.pendingUpdate.index),
          Variable<String>(remoteId),
          Variable.withInt(localId),
        ],
        updates: {table},
      );
      return false;
    });
  }

  /// Soft-deletes one row on the server and reports whether it actually
  /// matched. RLS silently filters rows the caller may not modify, so a bare
  /// update().eq() "succeeds" with 0 rows -- and the caller used to delete
  /// the local row anyway, leaving it live on the server and every other
  /// device forever.
  Future<void> _softDeleteRemote(String table, String remoteId) async {
    final rows = await _supabase!
        .from(table)
        .update(_deletedAtPayload())
        .eq('id', remoteId)
        .select('id');
    if (rows.isEmpty) {
      // 0 rows can also mean the row never reached the server (remoteId is
      // assigned before the first push attempt). Nothing to delete then.
      final existing = await _supabase
          .from(table)
          .select('id')
          .eq('id', remoteId)
          .maybeSingle();
      if (existing == null) return;
      throw SyncRejectedException(
        'server menolak penghapusan (data tidak ditemukan atau role Anda '
        'tidak berhak menghapusnya)',
      );
    }
  }

  Future<SyncResult> syncData() async {
    if (_isSyncing) {
      // A login/reconnect/edit during a running sync: run again afterwards
      // so its changes are not left waiting for the next manual sync.
      _resyncRequested = true;
      return SyncResult.failure(['Sync already in progress']);
    }
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;

    // Check if Supabase is initialized properly
    if (!Env.hasValidConfig) {
      return SyncResult.failure(['Sync disabled (Supabase not configured)']);
    }

    try {
      if (_supabase == null || _supabase.auth.currentSession == null) {
        return SyncResult.failure([
          'Not authenticated for sync (Offline Mode)',
        ]);
      }
    } catch (_) {
      // Supabase probably not initialized
      return SyncResult.failure(['Sync disabled (Offline Mode)']);
    }

    // Set _isSyncing INSIDE the try block so pre-check exceptions above
    // don't leave the flag stuck as true (which would deadlock all future syncs).
    _isSyncing = true;
    _isSyncingController.add(true);
    final allErrors = <String>[];

    try {
      // Must run before ANY push -- see "Pull cursors" above.
      _pullCursors = await _snapshotPullCursors();

      // Core Data
      try {
        allErrors.addAll(await _pushTransactions());
        allErrors.addAll(await _pullTransactions());
        allErrors.addAll(await _pushQurbanPackages());
        allErrors.addAll(await _pullQurbanPackages());
        allErrors.addAll(await _pushQurbanParticipants());
        allErrors.addAll(await _pullQurbanParticipants());
        allErrors.addAll(await _pushQurbanPayments());
        allErrors.addAll(await _pullQurbanPayments());
        allErrors.addAll(await _pushActivities());
        allErrors.addAll(await _pullActivities());
        allErrors.addAll(await _pushMosqueProfile());
        allErrors.addAll(await _pullMosqueProfile());
      } catch (e) {
        allErrors.add('Sync System Error (Core): $e');
      }

      // Users Sync (Push & Pull)
      try {
        allErrors.addAll(await _pushUsers());
        allErrors.addAll(await _pullUsers());
      } catch (e) {
        allErrors.add('Sync System Error (Users): $e');
      }

      // Audit Logs
      try {
        allErrors.addAll(await _pushAuditLogs());
        allErrors.addAll(await _pullAuditLogs());
      } catch (e) {
        allErrors.add('Sync System Error (AuditLogs): $e');
      }
    } catch (e) {
      allErrors.add('Critical Sync Error: $e');
    } finally {
      _isSyncing = false;
      _isSyncingController.add(false);
    }

    final result = SyncResult.of(allErrors);
    final dropped = result.errors.contains(SyncResult.connectionLost);
    if (!dropped) _networkRetries = 0;
    if (dropped && _networkRetries < _networkRetryDelays.length) {
      _resyncRequested = false;
      _scheduleAutoSync(_networkRetryDelays[_networkRetries++]);
    } else if (_resyncRequested) {
      _resyncRequested = false;
      _scheduleAutoSync();
    }

    _syncResultController.add(result);
    return result;
  }

  // --- Transactions Sync ---

  /// An edit of a row the server should already have. Throws
  /// [SyncConflictException] when it was changed there since [base].
  Future<Map<String, dynamic>> _update(
    String table,
    String remoteId,
    Map<String, dynamic> data, {
    required String? base,
  }) async {
    final row = await updateIfUnchanged(
      _supabase!,
      table,
      remoteId,
      data,
      base: base,
    );
    if (row == null) {
      throw const SyncRejectedException(
        'server menolak perubahan (data tidak ditemukan atau role Anda tidak '
        'berhak mengubahnya)',
      );
    }
    return row;
  }

  /// Like [_update], inserting the row if the server does not have it.
  Future<Map<String, dynamic>> _updateOrCreate(
    String table,
    Map<String, dynamic> data, {
    required String? base,
  }) async =>
      await updateIfUnchanged(
        _supabase!,
        table,
        data['id'] as String,
        data,
        base: base,
      ) ??
      await _supabase.from(table).upsert(data).select().single();

  /// Inserts rows whose id the server does not have yet, leaving the others
  /// untouched, and returns the inserted ones by id.
  Future<Map<String, Map<String, dynamic>>> _insertMissing(
    String table,
    List<Map<String, dynamic>> data,
  ) async {
    final rows = await _supabase!
        .from(table)
        .upsert(data, ignoreDuplicates: true)
        .select();
    return {for (final row in rows) row['id'] as String: row};
  }

  /// Sends a row this device created. The server already having it means an
  /// earlier attempt got through but its answer was lost: a plain upsert
  /// would then undo whatever others changed since.
  /// [base] is only set once the user chose to send their version over a
  /// conflicting one.
  Future<Map<String, dynamic>> _createOrUpdate(
    String table,
    Map<String, dynamic> data, {
    required String? base,
  }) async {
    final inserted = await _insertMissing(table, [data]);
    return inserted[data['id']] ??
        await _updateOrCreate(table, data, base: base);
  }

  // --- Conflicts --------------------------------------------------------------

  /// Settles a row held back because it was changed on another device:
  /// [keepMine] sends this device's version over it, otherwise this device
  /// takes the server's. A qurban payment and its cash entry go together.
  Future<void> resolveConflict(
    String table,
    int localId, {
    required bool keepMine,
  }) async {
    if (_supabase?.auth.currentSession == null) {
      throw const SyncRejectedException('Masuk dan hubungkan internet dulu.');
    }
    if (_isSyncing) {
      throw const SyncRejectedException('Tunggu sinkronisasi selesai dulu.');
    }
    _isSyncing = true;
    _isSyncingController.add(true);
    try {
      final rows = [(table, localId)];
      if (table == 'qurban_payments') {
        final payment = await (_db.select(
          _db.qurbanPayments,
        )..where((t) => t.id.equals(localId))).getSingleOrNull();
        if (payment?.transactionId != null) {
          rows.add(('transactions', payment!.transactionId!));
        }
      } else if (table == 'transactions') {
        final payments = await (_db.select(
          _db.qurbanPayments,
        )..where((t) => t.transactionId.equals(localId))).get();
        rows.addAll(payments.map((p) => ('qurban_payments', p.id)));
      }
      for (final (name, id) in rows) {
        await _resolveRow(name, id, keepMine: keepMine);
      }
    } finally {
      _isSyncing = false;
      _isSyncingController.add(false);
    }
  }

  Future<void> _resolveRow(
    String table,
    int localId, {
    required bool keepMine,
  }) async {
    final info = _db.allTables.firstWhere((t) => t.actualTableName == table);
    final local = await _db
        .customSelect(
          'SELECT remote_id, sync_error FROM $table WHERE id = ?',
          variables: [Variable.withInt(localId)],
        )
        .getSingleOrNull();
    final error = local?.read<String?>('sync_error');
    final remoteId = local?.read<String?>('remote_id');
    if (remoteId == null || !(error?.startsWith(syncConflictPrefix) ?? false)) {
      return;
    }

    final server = await _supabase!
        // Accounts are the one table named differently on the server.
        .from(table == 'users' ? 'profiles' : table)
        .select()
        .eq('id', remoteId)
        .maybeSingle();
    if (server == null || server['deleted_at'] != null) {
      // Deleted elsewhere in the meantime: the delete wins.
      if (table == 'users') {
        final user = await (_db.select(
          _db.users,
        )..where((t) => t.id.equals(localId))).getSingle();
        await _dropUser(user);
        return;
      }
      await _db.customUpdate(
        'DELETE FROM $table WHERE id = ?',
        variables: [Variable.withInt(localId)],
        updates: {info},
      );
      return;
    }

    if (keepMine) {
      // Only over what the user was shown.
      final lines = error!.split('\n');
      final now = SyncConflictException.serverLine(server);
      if (lines.length > 1 && lines[1] != now) {
        lines[1] = now;
        await _db.customUpdate(
          'UPDATE $table SET sync_error = ? WHERE id = ?',
          variables: [
            Variable.withString(lines.join('\n')),
            Variable.withInt(localId),
          ],
          updates: {info},
        );
        throw const SyncRejectedException(
          'Data di server berubah lagi. Periksa isinya, lalu pilih kembali.',
        );
      }
      // Build on what the server has now; a yet newer change conflicts again.
      await _db.customUpdate(
        'UPDATE $table SET server_version = ?, sync_error = NULL, '
        'sync_error_revision = NULL WHERE id = ?',
        variables: [
          Variable<String>(server['updated_at'] as String?),
          Variable.withInt(localId),
        ],
        updates: {info},
      );
      return;
    }

    // Drop the local edit and merge the server row like a pull does, which
    // overwrites a synced row that has no timestamp. All or nothing.
    final proofs = table == 'transactions' ? "proof_paths = '[]', " : '';
    await _db.transaction(() async {
      await _db.customUpdate(
        'UPDATE $table SET $proofs sync_status = ?, updated_at = NULL, '
        'server_version = NULL, sync_error = NULL, sync_error_revision = NULL '
        'WHERE id = ?',
        variables: [
          Variable.withInt(domain.SyncStatus.synced.index),
          Variable.withInt(localId),
        ],
        updates: {info},
      );
      _onlyRow = server;
      try {
        final errors = await switch (table) {
          'transactions' => _pullTransactions(),
          'qurban_packages' => _pullQurbanPackages(),
          'qurban_participants' => _pullQurbanParticipants(),
          'qurban_payments' => _pullQurbanPayments(),
          'activities' => _pullActivities(),
          'users' => _mergeProfile(server).then((_) => <String>[]),
          _ => _pullMosqueProfile(),
        };
        if (errors.isNotEmpty) throw SyncRejectedException(errors.join('\n'));
      } finally {
        _onlyRow = null;
      }
    });
  }

  Future<List<String>> _pushTransactions() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.transactions)..where(
              (t) =>
                  t.syncStatus.isNotValue(domain.SyncStatus.synced.index) &
                  _notRejected(),
            ))
            .get();

    for (final t in pending) {
      try {
        if (t.syncStatus == domain.SyncStatus.pendingCreate) {
          List<String> uploadedUrls = [];
          bool hasUploadError = false;

          // Upload all local images
          for (final path in t.proofPaths) {
            try {
              final url = await _uploadFile(path, 'proofs');
              if (url != null) {
                uploadedUrls.add(url);
              } else {
                // _uploadFile returns null (no exception) when the local
                // proof file is missing. Treat this the same as a thrown
                // error so the transaction stays pending and keeps this
                // path queued for retry, instead of silently being marked
                // "synced" with the proof quietly dropped.
                debugPrint(
                  'Warning: Skipping upload for $path (Returned null)',
                );
                hasUploadError = true;
              }
            } on _LostWebImage {
              debugPrint('Dropping dead web blob proof: $path');
            } catch (e) {
              debugPrint('Error uploading proof $path: $e');
              hasUploadError = true;
              // If it's a network error, we might want to stop to retry later.
              // But if the file is missing/inaccessible, we should continue.
              // For now, we'll mark that an error happened but let the loop continue.
            }
          }

          // If there was a network-like error during upload, we might want to skip this transaction
          // for now to retry later properly with all images.
          // But if we want the data to at least reflect on server, we proceed.

          final mergedUrls = {...t.proofUrls, ...uploadedUrls}.toList();

          // Safety: generate remoteId if for some reason it's null (migration case)
          final syncRemoteId = t.remoteId ?? const Uuid().v4();
          if (t.remoteId == null) {
            await (_db.update(_db.transactions)
                  ..where((r) => r.id.equals(t.id)))
                .write(TransactionsCompanion(remoteId: Value(syncRemoteId)));
          }

          final data = {
            'id': syncRemoteId, // Use client-generated UUID for idempotency
            'type': t.type == domain.TransactionType.income
                ? 'income'
                : 'expense',
            'amount': t.amount,
            'category': t.category,
            'description': t.description,
            'transaction_date': _utcIso(t.date),
            'proof_url': mergedUrls.isEmpty ? null : mergedUrls,
            'source': t.source,
            'source_ref': t.sourceRef,
          };

          // upsert(), not insert(): the row's UUID is generated and persisted
          // locally BEFORE this call, so if the server commits but the response
          // is lost (mobile network drop, app killed), the row stays
          // pendingCreate with a remoteId the server already knows. A plain
          // insert() would then fail forever with 23505 duplicate key on every
          // subsequent sync, leaving a transaction that exists on the server
          // but is permanently stuck "unsynced" on the device. Re-upserting the
          // same id with the same values is a no-op, which is what idempotency
          // means here.
          final response = await _createOrUpdate(
            'transactions',
            data,
            base: t.serverVersion,
          );
          if (response['deleted_at'] != null) {
            await (_db.delete(
              _db.transactions,
            )..where((r) => r.id.equals(t.id))).go();
            continue;
          }

          await _commitPush(
            _db.transactions,
            localId: t.id,
            revision: t.localRevision,
            remoteId: syncRemoteId,
            serverVersion: response['updated_at'] as String?,
            markSynced: () =>
                (_db.update(
                  _db.transactions,
                )..where((r) => r.id.equals(t.id))).write(
                  TransactionsCompanion(
                    remoteId: Value(response['id']),
                    syncStatus: Value(
                      hasUploadError
                          ? domain.SyncStatus.pendingUpdate
                          : domain.SyncStatus.synced,
                    ),
                    proofUrls: Value(mergedUrls),
                    proofPaths: Value(
                      hasUploadError
                          ? t.proofPaths
                                .where(
                                  (p) => !uploadedUrls.any(
                                    (u) => u.contains(p.split('/').last),
                                  ),
                                )
                                .toList()
                          : [],
                    ),
                    updatedAt: Value(
                      DateTime.tryParse(response['updated_at'] ?? ''),
                    ),
                  ),
                ),
          );
        } else if (t.syncStatus == domain.SyncStatus.pendingUpdate &&
            t.remoteId != null) {
          final uploadedUrls = <String>[];
          bool hasUploadError = false;

          for (final path in t.proofPaths) {
            try {
              final url = await _uploadFile(path, 'proofs');
              if (url != null) {
                uploadedUrls.add(url);
              } else {
                debugPrint(
                  'Warning: Skipping upload (update) for $path (Returned null)',
                );
                hasUploadError = true;
              }
            } on _LostWebImage {
              debugPrint('Dropping dead web blob proof: $path');
            } catch (e) {
              debugPrint('Error uploading (update) proof $path: $e');
              hasUploadError = true;
            }
          }

          final mergedUrls = {...t.proofUrls, ...uploadedUrls}.toList();
          final response = await _update('transactions', t.remoteId!, {
            'type': t.type == domain.TransactionType.income
                ? 'income'
                : 'expense',
            'amount': t.amount,
            'category': t.category,
            'description': t.description,
            'transaction_date': _utcIso(t.date),
            'proof_url': mergedUrls.isEmpty ? null : mergedUrls,
            'source': t.source,
            'source_ref': t.sourceRef,
          }, base: t.serverVersion);

          // Another device deleted this row while we held an offline edit:
          // the delete wins everywhere, so drop our copy too instead of
          // keeping a transaction (and balance) no other device has.
          if (response['deleted_at'] != null) {
            await (_db.delete(
              _db.transactions,
            )..where((r) => r.id.equals(t.id))).go();
            continue;
          }

          await _commitPush(
            _db.transactions,
            localId: t.id,
            revision: t.localRevision,
            serverVersion: response['updated_at'] as String?,
            markSynced: () =>
                (_db.update(
                  _db.transactions,
                )..where((r) => r.id.equals(t.id))).write(
                  TransactionsCompanion(
                    syncStatus: Value(
                      hasUploadError
                          ? domain.SyncStatus.pendingUpdate
                          : domain.SyncStatus.synced,
                    ),
                    proofUrls: Value(mergedUrls),
                    proofPaths: Value(
                      hasUploadError
                          ? t.proofPaths
                                .where(
                                  (p) => !uploadedUrls.any(
                                    (u) => u.contains(p.split('/').last),
                                  ),
                                )
                                .toList()
                          : [],
                    ),
                    updatedAt: Value(
                      DateTime.tryParse(response['updated_at'] ?? ''),
                    ),
                  ),
                ),
          );
        } else if (t.syncStatus == domain.SyncStatus.pendingDelete) {
          if (t.remoteId != null) {
            // Has remote record: soft-delete on server so other devices see the tombstone.
            await _softDeleteRemote('transactions', t.remoteId!);
          }
          // Whether remote exists or not, remove the local row.
          // A pendingDelete with no remoteId was created and deleted offline —
          // there's nothing to sync, just clean up locally.
          await (_db.delete(
            _db.transactions,
          )..where((r) => r.id.equals(t.id))).go();
        }
      } catch (e) {
        final msg = await _pushFailed(
          _db.transactions,
          t.id,
          t.localRevision,
          'Gagal sync transaksi ${t.category}',
          e,
        );
        debugPrint(msg);
        errors.add(msg);
      }
    }
    return errors;
  }

  Future<List<String>> _pullTransactions() async {
    final errors = <String>[];
    try {
      await _pullPages('transactions', (remote) async {
        {
          final remoteId = remote['id'] as String;
          final localRows = await (_db.select(
            _db.transactions,
          )..where((t) => t.remoteId.equals(remoteId))).get();
          final local = localRows.isEmpty ? null : localRows.first;

          // Tombstone: soft-deleted on another device. Mirror the delete
          // locally (only when we hold no unsynced local edit of our own)
          // instead of re-inserting/updating it below.
          if (remote['deleted_at'] != null) {
            if (local != null && local.syncStatus == domain.SyncStatus.synced) {
              await (_db.delete(
                _db.transactions,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }
          final remoteUpdatedAt = DateTime.tryParse(
            remote['updated_at']?.toString() ?? '',
          );

          // Parse proof_url from remote. It could be a string (legacy) or a list (new).
          List<String> remoteProofUrls = [];
          final rawProof = remote['proof_url'];
          if (rawProof is List) {
            remoteProofUrls = rawProof.map((e) => e.toString()).toList();
          } else if (rawProof is String) {
            if (rawProof.startsWith('[')) {
              try {
                final decoded = jsonDecode(rawProof);
                if (decoded is List) {
                  remoteProofUrls = decoded.map((e) => e.toString()).toList();
                }
              } catch (_) {
                remoteProofUrls = [];
              }
            } else {
              remoteProofUrls = [rawProof];
            }
          }

          if (local == null) {
            await _db
                .into(_db.transactions)
                .insert(
                  TransactionsCompanion(
                    remoteId: Value(remoteId),
                    type: Value(
                      remote['type'] == 'income'
                          ? domain.TransactionType.income
                          : domain.TransactionType.expense,
                    ),
                    amount: Value((remote['amount'] as num).toDouble()),
                    category: Value(remote['category']),
                    description: Value(remote['description']),
                    date: Value(DateTime.parse(remote['transaction_date'])),
                    proofUrls: Value(remoteProofUrls),
                    source: Value(
                      remote['source']?.toString() ??
                          domain.TransactionSource.manual,
                    ),
                    sourceRef: Value(remote['source_ref']?.toString()),
                    syncStatus: Value(domain.SyncStatus.synced),
                    updatedAt: Value(remoteUpdatedAt),
                    serverVersion: Value(remote['updated_at']?.toString()),
                  ),
                );
          } else if (local.syncStatus == domain.SyncStatus.synced) {
            if (remoteUpdatedAt != null &&
                (local.updatedAt == null ||
                    remoteUpdatedAt.isAfter(local.updatedAt!))) {
              await (_db.update(
                _db.transactions,
              )..where((r) => r.id.equals(local.id))).write(
                TransactionsCompanion(
                  type: Value(
                    remote['type'] == 'income'
                        ? domain.TransactionType.income
                        : domain.TransactionType.expense,
                  ),
                  amount: Value((remote['amount'] as num).toDouble()),
                  category: Value(remote['category']),
                  description: Value(remote['description']),
                  date: Value(DateTime.parse(remote['transaction_date'])),
                  proofUrls: Value(remoteProofUrls),
                  source: Value(
                    remote['source']?.toString() ??
                        domain.TransactionSource.manual,
                  ),
                  sourceRef: Value(remote['source_ref']?.toString()),
                  updatedAt: Value(remoteUpdatedAt),
                  serverVersion: Value(remote['updated_at']?.toString()),
                ),
              );
            }
          }
        }
        return true;
      });
    } catch (e) {
      final msg = 'Gagal pull transaksi: $e';
      debugPrint(msg);
      errors.add(msg);
    }
    return errors;
  }

  // --- Qurban Sync ---

  Future<List<String>> _pushQurbanPackages() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.qurbanPackages)..where(
              (t) =>
                  t.syncStatus.isNotValue(domain.SyncStatus.synced.index) &
                  _notRejected(),
            ))
            .get();

    for (final package in pending) {
      try {
        if (package.syncStatus == domain.SyncStatus.pendingDelete) {
          if (package.remoteId != null) {
            await _softDeleteRemote('qurban_packages', package.remoteId!);
          }
          await (_db.delete(
            _db.qurbanPackages,
          )..where((r) => r.id.equals(package.id))).go();
          continue;
        }

        final remoteId = package.remoteId ?? const Uuid().v4();
        if (package.remoteId == null) {
          await (_db.update(_db.qurbanPackages)
                ..where((r) => r.id.equals(package.id)))
              .write(QurbanPackagesCompanion(remoteId: Value(remoteId)));
        }

        final data = {
          'id': remoteId,
          'name': package.name,
          'monthly_amount': package.monthlyAmount,
          'is_active': package.isActive,
        };

        if (package.syncStatus == domain.SyncStatus.pendingUpdate) {
          final response = await _update(
            'qurban_packages',
            remoteId,
            data,
            base: package.serverVersion,
          );

          if (response['deleted_at'] != null) {
            await (_db.delete(
              _db.qurbanPackages,
            )..where((r) => r.id.equals(package.id))).go();
            continue;
          }

          await _commitPush(
            _db.qurbanPackages,
            localId: package.id,
            revision: package.localRevision,
            serverVersion: response['updated_at'] as String?,
            markSynced: () =>
                (_db.update(
                  _db.qurbanPackages,
                )..where((r) => r.id.equals(package.id))).write(
                  QurbanPackagesCompanion(
                    remoteId: Value(response['id']),
                    syncStatus: Value(domain.SyncStatus.synced),
                    updatedAt: Value(
                      DateTime.tryParse(response['updated_at'] ?? ''),
                    ),
                  ),
                ),
          );
          continue;
        }

        // pendingCreate. ignoreDuplicates matters because the two default
        // packages are seeded locally with FIXED remote ids on every fresh
        // install. A plain upsert would make each new device overwrite the
        // server's copy of those rows back to the hardcoded defaults, silently
        // reverting any name/amount the admin had already changed and synced
        // from another device. Insert-if-absent is the only safe semantic for a
        // row this device merely assumed into existence rather than authored.
        List<Map<String, dynamic>> rows;
        try {
          rows = await _supabase!
              .from('qurban_packages')
              .upsert(data, ignoreDuplicates: true)
              .select();
        } on PostgrestException catch (e) {
          // Every fresh install seeds the default packages as pendingCreate.
          // Viewer/sekretaris devices may not write qurban_packages, so this
          // insert failed RLS on every sync forever ("Sinkronisasi gagal")
          // and the seeds never became pull-able.
          if (e.code != '42501') rethrow;
          final onServer = await _supabase!
              .from('qurban_packages')
              .select('id')
              .eq('id', remoteId)
              .maybeSingle();
          // Not on the server yet: leave it queued quietly for a device
          // that may write it (an admin's), without failing this sync.
          if (onServer == null) continue;
          // On the server: it owns the row. Mark synced with no timestamp
          // so the pull right after this takes the server's values.
          rows = const [];
        }

        // Empty rows => the server already had this id and kept its own values.
        // Leave updatedAt null so the _pullQurbanPackages pass that runs
        // immediately after this one treats the server row as newer and pulls
        // the real values down over the local placeholder.
        final inserted = rows.isEmpty ? null : rows.first;

        await _commitPush(
          _db.qurbanPackages,
          localId: package.id,
          revision: package.localRevision,
          remoteId: remoteId,
          serverVersion: inserted?['updated_at'] as String?,
          markSynced: () =>
              (_db.update(
                _db.qurbanPackages,
              )..where((r) => r.id.equals(package.id))).write(
                QurbanPackagesCompanion(
                  remoteId: Value(inserted?['id'] as String? ?? remoteId),
                  syncStatus: Value(domain.SyncStatus.synced),
                  updatedAt: Value(
                    DateTime.tryParse(
                      inserted?['updated_at']?.toString() ?? '',
                    ),
                  ),
                ),
              ),
        );
      } catch (e) {
        final msg = await _pushFailed(
          _db.qurbanPackages,
          package.id,
          package.localRevision,
          'Gagal sync paket qurban ${package.name}',
          e,
        );
        debugPrint(msg);
        errors.add(msg);
      }
    }
    return errors;
  }

  Future<List<String>> _pullQurbanPackages() async {
    final errors = <String>[];
    try {
      await _pullPages('qurban_packages', (remote) async {
        {
          final remoteId = remote['id'] as String;
          final localRows = await (_db.select(
            _db.qurbanPackages,
          )..where((t) => t.remoteId.equals(remoteId))).get();
          final local = localRows.isEmpty ? null : localRows.first;

          // Tombstone: soft-deleted on another device. Mirror the delete
          // locally (only when we hold no unsynced local edit of our own)
          // instead of re-inserting/updating it below.
          if (remote['deleted_at'] != null) {
            if (local != null && local.syncStatus == domain.SyncStatus.synced) {
              await (_db.delete(
                _db.qurbanPackages,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }
          final remoteUpdatedAt = DateTime.tryParse(
            remote['updated_at']?.toString() ?? '',
          );

          if (local == null) {
            await _db
                .into(_db.qurbanPackages)
                .insert(
                  QurbanPackagesCompanion.insert(
                    remoteId: Value(remoteId),
                    name: remote['name'] ?? '',
                    monthlyAmount: (remote['monthly_amount'] as num).toDouble(),
                    isActive: Value(remote['is_active'] ?? true),
                    syncStatus: const Value(domain.SyncStatus.synced),
                    updatedAt: Value(remoteUpdatedAt),
                    serverVersion: Value(remote['updated_at']?.toString()),
                  ),
                );
          } else if (local.syncStatus == domain.SyncStatus.synced) {
            if (remoteUpdatedAt != null &&
                (local.updatedAt == null ||
                    remoteUpdatedAt.isAfter(local.updatedAt!))) {
              await (_db.update(
                _db.qurbanPackages,
              )..where((r) => r.id.equals(local.id))).write(
                QurbanPackagesCompanion(
                  name: Value(remote['name'] ?? ''),
                  monthlyAmount: Value(
                    (remote['monthly_amount'] as num).toDouble(),
                  ),
                  isActive: Value(remote['is_active'] ?? true),
                  updatedAt: Value(remoteUpdatedAt),
                  serverVersion: Value(remote['updated_at']?.toString()),
                ),
              );
            }
          }
        }
        return true;
      });
    } catch (e) {
      final msg = 'Gagal pull paket qurban: $e';
      debugPrint(msg);
      errors.add(msg);
    }
    return errors;
  }

  Future<List<String>> _pushQurbanParticipants() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.qurbanParticipants)..where(
              (t) =>
                  t.syncStatus.isNotValue(domain.SyncStatus.synced.index) &
                  _notRejected(),
            ))
            .get();

    const chunkSize = 50;

    // Deletes stay one row at a time (not batched): each one needs its own
    // server-side "does this participant have payments now?" re-check
    // before the irreversible delete (see H4 in the audit) -- batching
    // that safety check is significantly more complex and this path is
    // rarely high-volume enough to need it.
    for (final participant in pending) {
      if (participant.syncStatus != domain.SyncStatus.pendingDelete) continue;
      try {
        if (participant.remoteId != null) {
          // Re-check for payments on the SERVER (not just this device's
          // local mirror) right before the irreversible delete: another
          // device may have already synced payments for this participant
          // that this device hasn't pulled yet. ON DELETE CASCADE would
          // silently destroy those payments -- and orphan their linked
          // income transactions -- if we only trusted the local check
          // made when the delete was first requested.
          //
          // Only LIVE payments count (soft-deleted ones used to block the
          // delete forever), and payments this device has itself queued for
          // deletion don't count either: participants are pushed before
          // payments, so those tombstones haven't reached the server yet.
          final remotePayments = await _supabase!
              .from('qurban_payments')
              .select('id')
              .eq('participant_id', participant.remoteId!)
              .isFilter('deleted_at', null);
          final queuedPaymentDeletes =
              (await (_db.select(_db.qurbanPayments)..where(
                        (t) =>
                            t.participantId.equals(participant.id) &
                            t.syncStatus.equals(
                              domain.SyncStatus.pendingDelete.index,
                            ) &
                            t.remoteId.isNotNull(),
                      ))
                      .get())
                  .map((p) => p.remoteId!)
                  .toSet();
          final blockingPayments = remotePayments.where(
            (row) => !queuedPaymentDeletes.contains(row['id'] as String),
          );
          if (blockingPayments.isNotEmpty) {
            // Reject the delete and restore the participant instead of
            // leaving it stuck in pendingDelete limbo forever.
            await (_db.update(
              _db.qurbanParticipants,
            )..where((r) => r.id.equals(participant.id))).write(
              const QurbanParticipantsCompanion(
                syncStatus: Value(domain.SyncStatus.synced),
              ),
            );
            errors.add(
              'Peserta ${participant.name} tidak jadi dihapus: sudah ada '
              'pembayaran tersinkron dari perangkat lain. Tarik data '
              'terbaru lalu coba lagi.',
            );
            continue;
          }
          await _softDeleteRemote('qurban_participants', participant.remoteId!);
        }
        await (_db.delete(
          _db.qurbanParticipants,
        )..where((r) => r.id.equals(participant.id))).go();
      } catch (e) {
        final msg = await _pushFailed(
          _db.qurbanParticipants,
          participant.id,
          participant.localRevision,
          'Gagal hapus peserta qurban ${participant.name}',
          e,
        );
        debugPrint(msg);
        errors.add(msg);
      }
    }

    // Creates/updates: batched via chunked upsert (remoteId is the
    // conflict key), with a per-chunk fallback to row-by-row processing so
    // one bad row can't sink an otherwise-good chunk.
    final effectiveRemoteId = <int, String>{};
    final toUpsert = <QurbanParticipantEntity>[];
    for (final participant in pending) {
      if (participant.syncStatus == domain.SyncStatus.pendingDelete) continue;
      var remoteId = participant.remoteId;
      if (remoteId == null) {
        remoteId = const Uuid().v4();
        await (_db.update(_db.qurbanParticipants)
              ..where((r) => r.id.equals(participant.id)))
            .write(QurbanParticipantsCompanion(remoteId: Value(remoteId)));
      }
      effectiveRemoteId[participant.id] = remoteId;
      toUpsert.add(participant);
    }

    Map<String, dynamic> toPayload(QurbanParticipantEntity p) => {
      'id': effectiveRemoteId[p.id],
      'name': p.name,
      'phone': p.phone,
      'address': p.address,
      'notes': p.notes,
      'start_month': _utcIso(p.startMonth),
      'monthly_amount': p.monthlyAmount,
      'total_months': p.totalMonths,
    };

    Future<void> commit(
      QurbanParticipantEntity p,
      Map<String, dynamic> row,
    ) async {
      if (row['deleted_at'] != null) {
        final unsentPayments =
            await (_db.select(_db.qurbanPayments)..where(
                  (t) =>
                      t.participantId.equals(p.id) &
                      t.syncStatus.isIn([
                        domain.SyncStatus.pendingCreate.index,
                        domain.SyncStatus.pendingUpdate.index,
                      ]),
                ))
                .get();
        if (unsentPayments.isEmpty) {
          // The delete wins, as for every other row.
          await (_db.delete(
            _db.qurbanParticipants,
          )..where((r) => r.id.equals(p.id))).go();
          return;
        }
        // Money received for this participant wins over the delete: restore
        // it, and send this device's edit on the next sync.
        final restored = await _supabase!
            .from('qurban_participants')
            .update({'deleted_at': null})
            .eq('id', effectiveRemoteId[p.id]!)
            .select()
            .single();
        await (_db.update(
          _db.qurbanParticipants,
        )..where((r) => r.id.equals(p.id))).write(
          QurbanParticipantsCompanion(
            serverVersion: Value(restored['updated_at'] as String?),
          ),
        );
        errors.add(
          'Peserta ${p.name} dipulihkan: dihapus di perangkat lain, tetapi '
          'perangkat ini punya pembayaran yang belum tersinkron untuknya.',
        );
        return;
      }
      await _commitPush(
        _db.qurbanParticipants,
        localId: p.id,
        revision: p.localRevision,
        remoteId: effectiveRemoteId[p.id],
        serverVersion: row['updated_at'] as String?,
        markSynced: () =>
            (_db.update(
              _db.qurbanParticipants,
            )..where((r) => r.id.equals(p.id))).write(
              QurbanParticipantsCompanion(
                syncStatus: Value(domain.SyncStatus.synced),
                updatedAt: Value(
                  DateTime.tryParse(row['updated_at']?.toString() ?? ''),
                ),
              ),
            ),
      );
    }

    Future<void> pushOne(QurbanParticipantEntity p) async {
      try {
        final payload = toPayload(p);
        final row = p.syncStatus == domain.SyncStatus.pendingCreate
            ? await _createOrUpdate(
                'qurban_participants',
                payload,
                base: p.serverVersion,
              )
            : await _updateOrCreate(
                'qurban_participants',
                payload,
                base: p.serverVersion,
              );
        await commit(p, row);
      } catch (e) {
        final msg = await _pushFailed(
          _db.qurbanParticipants,
          p.id,
          p.localRevision,
          'Gagal sync peserta qurban ${p.name}',
          e,
        );
        debugPrint(msg);
        errors.add(msg);
      }
    }

    // New rows go in batches; edits one by one, each checked against the
    // version it was made on.
    final creates = toUpsert
        .where((p) => p.syncStatus == domain.SyncStatus.pendingCreate)
        .toList();
    for (var i = 0; i < creates.length; i += chunkSize) {
      final chunk = creates.skip(i).take(chunkSize).toList();
      var inserted = <String, Map<String, dynamic>>{};
      try {
        inserted = await _insertMissing(
          'qurban_participants',
          chunk.map(toPayload).toList(),
        );
      } catch (e) {
        debugPrint('Batch insert failed, sending one by one: $e');
      }
      for (final p in chunk) {
        final row = inserted[effectiveRemoteId[p.id]];
        row == null ? await pushOne(p) : await commit(p, row);
      }
    }
    for (final p in toUpsert) {
      if (p.syncStatus != domain.SyncStatus.pendingCreate) await pushOne(p);
    }

    return errors;
  }

  Future<List<String>> _pullQurbanParticipants() async {
    final errors = <String>[];
    try {
      await _pullPages('qurban_participants', (remote) async {
        {
          final remoteId = remote['id'] as String;
          final localRows = await (_db.select(
            _db.qurbanParticipants,
          )..where((t) => t.remoteId.equals(remoteId))).get();
          final local = localRows.isEmpty ? null : localRows.first;

          // Tombstone: soft-deleted on another device. Mirror the delete
          // locally (only when we hold no unsynced local edit of our own)
          // instead of re-inserting/updating it below.
          if (remote['deleted_at'] != null) {
            if (local != null && local.syncStatus == domain.SyncStatus.synced) {
              // Money this device received offline for this participant has
              // not been pushed yet. Deleting the participant here would
              // strand those payments (their push needs the participant)
              // while their income transactions already reached the server.
              // Restore the participant instead -- the money wins.
              final unsyncedPayments =
                  await (_db.select(_db.qurbanPayments)..where(
                        (t) =>
                            t.participantId.equals(local.id) &
                            t.syncStatus.isIn([
                              domain.SyncStatus.pendingCreate.index,
                              domain.SyncStatus.pendingUpdate.index,
                            ]),
                      ))
                      .get();
              if (unsyncedPayments.isNotEmpty) {
                await _supabase!
                    .from('qurban_participants')
                    .update({'deleted_at': null})
                    .eq('id', remoteId);
                errors.add(
                  'Peserta ${local.name} dipulihkan: dihapus di perangkat '
                  'lain, tetapi perangkat ini punya pembayaran yang belum '
                  'tersinkron untuknya.',
                );
                return true;
              }
              await (_db.delete(
                _db.qurbanParticipants,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }
          final remoteUpdatedAt = DateTime.tryParse(
            remote['updated_at']?.toString() ?? '',
          );

          if (local == null) {
            await _db
                .into(_db.qurbanParticipants)
                .insert(
                  QurbanParticipantsCompanion.insert(
                    remoteId: Value(remoteId),
                    name: remote['name'] ?? '',
                    phone: Value(remote['phone']),
                    address: Value(remote['address']),
                    notes: Value(remote['notes']),
                    startMonth: DateTime.parse(remote['start_month']),
                    monthlyAmount: (remote['monthly_amount'] as num).toDouble(),
                    totalMonths: Value(remote['total_months'] ?? 10),
                    syncStatus: const Value(domain.SyncStatus.synced),
                    updatedAt: Value(remoteUpdatedAt),
                    serverVersion: Value(remote['updated_at']?.toString()),
                  ),
                );
          } else if (local.syncStatus == domain.SyncStatus.synced) {
            if (remoteUpdatedAt != null &&
                (local.updatedAt == null ||
                    remoteUpdatedAt.isAfter(local.updatedAt!))) {
              await (_db.update(
                _db.qurbanParticipants,
              )..where((r) => r.id.equals(local.id))).write(
                QurbanParticipantsCompanion(
                  name: Value(remote['name'] ?? ''),
                  phone: Value(remote['phone']),
                  address: Value(remote['address']),
                  notes: Value(remote['notes']),
                  startMonth: Value(DateTime.parse(remote['start_month'])),
                  monthlyAmount: Value(
                    (remote['monthly_amount'] as num).toDouble(),
                  ),
                  totalMonths: Value(remote['total_months'] ?? 10),
                  updatedAt: Value(remoteUpdatedAt),
                  serverVersion: Value(remote['updated_at']?.toString()),
                ),
              );
            }
          }
        }
        return true;
      });
    } catch (e) {
      final msg = 'Gagal pull peserta qurban: $e';
      debugPrint(msg);
      errors.add(msg);
    }
    return errors;
  }

  Future<List<String>> _pushQurbanPayments() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.qurbanPayments)..where(
              (t) =>
                  t.syncStatus.isNotValue(domain.SyncStatus.synced.index) &
                  _notRejected(),
            ))
            .get();

    for (final payment in pending) {
      try {
        if (payment.syncStatus == domain.SyncStatus.pendingDelete) {
          if (payment.remoteId != null) {
            await _softDeleteRemote('qurban_payments', payment.remoteId!);
          }
          await (_db.delete(
            _db.qurbanPayments,
          )..where((r) => r.id.equals(payment.id))).go();
          continue;
        }

        final participant = await (_db.select(
          _db.qurbanParticipants,
        )..where((t) => t.id.equals(payment.participantId))).getSingleOrNull();
        // remoteId is assigned at creation, so it says nothing about whether
        // the parent row reached the server: pendingCreate does.
        if (participant?.remoteId == null ||
            participant!.syncStatus == domain.SyncStatus.pendingCreate) {
          throw Exception(
            'Peserta "${participant?.name ?? 'ID ${payment.participantId}'}" '
            'belum tersinkron. Tunggu sync selesai atau hubungkan ke internet.',
          );
        }

        TransactionEntity? transaction;
        if (payment.transactionId != null) {
          transaction =
              await (_db.select(_db.transactions)
                    ..where((t) => t.id.equals(payment.transactionId!)))
                  .getSingleOrNull();
        }
        if (transaction?.remoteId == null ||
            transaction!.syncStatus == domain.SyncStatus.pendingCreate) {
          throw Exception(
            'Transaksi kas qurban untuk pembayaran ini belum tersinkron. '
            'Tunggu sync transaksi selesai.',
          );
        }

        final remoteId = payment.remoteId ?? const Uuid().v4();
        if (payment.remoteId == null) {
          await (_db.update(_db.qurbanPayments)
                ..where((r) => r.id.equals(payment.id)))
              .write(QurbanPaymentsCompanion(remoteId: Value(remoteId)));
        }

        final data = {
          'id': remoteId,
          'participant_id': participant.remoteId,
          'transaction_id': transaction.remoteId,
          'amount': payment.amount,
          'payment_date': _utcIso(payment.paymentDate),
          'note': payment.note,
        };

        final response = payment.syncStatus == domain.SyncStatus.pendingUpdate
            ? await _update(
                'qurban_payments',
                remoteId,
                data,
                base: payment.serverVersion,
              )
            : await _createOrUpdate(
                'qurban_payments',
                data,
                base: payment.serverVersion,
              );

        if (response['deleted_at'] != null) {
          // Deleted on another device while we held an offline edit: the
          // delete wins (its cash transaction is tombstoned the same way).
          await (_db.delete(
            _db.qurbanPayments,
          )..where((r) => r.id.equals(payment.id))).go();
          continue;
        }

        await _commitPush(
          _db.qurbanPayments,
          localId: payment.id,
          revision: payment.localRevision,
          remoteId: remoteId,
          serverVersion: response['updated_at'] as String?,
          markSynced: () =>
              (_db.update(
                _db.qurbanPayments,
              )..where((r) => r.id.equals(payment.id))).write(
                QurbanPaymentsCompanion(
                  remoteId: Value(response['id']),
                  syncStatus: Value(domain.SyncStatus.synced),
                  updatedAt: Value(
                    DateTime.tryParse(response['updated_at'] ?? ''),
                  ),
                ),
              ),
        );
      } catch (e) {
        final msg = await _pushFailed(
          _db.qurbanPayments,
          payment.id,
          payment.localRevision,
          'Gagal sync pembayaran qurban ${payment.id}',
          e,
        );
        debugPrint(msg);
        errors.add(msg);
      }
    }
    return errors;
  }

  Future<List<String>> _pullQurbanPayments() async {
    final errors = <String>[];
    try {
      await _pullPages('qurban_payments', (remote) async {
        {
          final remoteId = remote['id'] as String;

          // Tombstone: soft-deleted on another device. Mirror the delete
          // locally (only when we hold no unsynced local edit) before the
          // participant/transaction resolution below.
          if (remote['deleted_at'] != null) {
            final deletedRows = await (_db.select(
              _db.qurbanPayments,
            )..where((t) => t.remoteId.equals(remoteId))).get();
            final deletedLocal = deletedRows.isEmpty ? null : deletedRows.first;
            if (deletedLocal != null &&
                deletedLocal.syncStatus == domain.SyncStatus.synced) {
              await (_db.delete(
                _db.qurbanPayments,
              )..where((r) => r.id.equals(deletedLocal.id))).go();
            }
            return true;
          }

          final participantRemoteId = remote['participant_id']?.toString();
          if (participantRemoteId == null) return true;

          final participantRows = await (_db.select(
            _db.qurbanParticipants,
          )..where((t) => t.remoteId.equals(participantRemoteId))).get();
          if (participantRows.isEmpty) {
            // A payment whose participant is gone on the server too can
            // never be stored; skip it so it can't block the pull forever.
            final liveParticipant = await _supabase!
                .from('qurban_participants')
                .select('id')
                .eq('id', participantRemoteId)
                .isFilter('deleted_at', null)
                .maybeSingle();
            if (liveParticipant == null) return true;
            // Participant not here yet (e.g. its pull failed mid-sync).
            // Stop instead of skipping: rows are applied in cursor order, so
            // nothing past this point is stored and the next sync resumes
            // here rather than losing this payment forever.
            errors.add(
              'Sebagian pembayaran qurban ditunda: data peserta belum '
              'lengkap, akan dilanjutkan pada sync berikutnya.',
            );
            return false;
          }
          final participant = participantRows.first;

          final transactionRemoteId = remote['transaction_id']?.toString();
          int? localTransactionId;
          if (transactionRemoteId != null) {
            final transactionRows = await (_db.select(
              _db.transactions,
            )..where((t) => t.remoteId.equals(transactionRemoteId))).get();
            if (transactionRows.isNotEmpty) {
              localTransactionId = transactionRows.first.id;
            }
          }

          final localRows = await (_db.select(
            _db.qurbanPayments,
          )..where((t) => t.remoteId.equals(remoteId))).get();
          final local = localRows.isEmpty ? null : localRows.first;
          final remoteUpdatedAt = DateTime.tryParse(
            remote['updated_at']?.toString() ?? '',
          );

          // Repair a link an earlier sync couldn't resolve (the payment was
          // pulled while its cash transaction hadn't landed locally yet). The
          // merge below only runs when the remote row is *newer*, so without
          // this the payment would keep transactionId = null forever -- and a
          // null link makes updatePayment() mint a duplicate income row.
          if (local != null &&
              local.transactionId == null &&
              localTransactionId != null) {
            await (_db.update(
              _db.qurbanPayments,
            )..where((r) => r.id.equals(local.id))).write(
              QurbanPaymentsCompanion(transactionId: Value(localTransactionId)),
            );
          }

          if (local == null) {
            await _db
                .into(_db.qurbanPayments)
                .insert(
                  QurbanPaymentsCompanion.insert(
                    remoteId: Value(remoteId),
                    participantId: participant.id,
                    transactionId: Value(localTransactionId),
                    amount: (remote['amount'] as num).toDouble(),
                    paymentDate: DateTime.parse(remote['payment_date']),
                    note: Value(remote['note']),
                    syncStatus: const Value(domain.SyncStatus.synced),
                    updatedAt: Value(remoteUpdatedAt),
                    serverVersion: Value(remote['updated_at']?.toString()),
                  ),
                );
          } else if (local.syncStatus == domain.SyncStatus.synced) {
            if (remoteUpdatedAt != null &&
                (local.updatedAt == null ||
                    remoteUpdatedAt.isAfter(local.updatedAt!))) {
              await (_db.update(
                _db.qurbanPayments,
              )..where((r) => r.id.equals(local.id))).write(
                QurbanPaymentsCompanion(
                  participantId: Value(participant.id),
                  // Value.absent(), not Value(null): if the linked transaction
                  // simply isn't on this device yet, keep whatever link we
                  // already have instead of wiping a good one.
                  transactionId: localTransactionId != null
                      ? Value(localTransactionId)
                      : const Value.absent(),
                  amount: Value((remote['amount'] as num).toDouble()),
                  paymentDate: Value(DateTime.parse(remote['payment_date'])),
                  note: Value(remote['note']),
                  updatedAt: Value(remoteUpdatedAt),
                  serverVersion: Value(remote['updated_at']?.toString()),
                ),
              );
            }
          }
        }
        return true;
      });
    } catch (e) {
      final msg = 'Gagal pull pembayaran qurban: $e';
      debugPrint(msg);
      errors.add(msg);
    }
    return errors;
  }

  // --- Activities Sync ---
  Future<List<String>> _pushActivities() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.activities)..where(
              (t) =>
                  t.syncStatus.isNotValue(domain.SyncStatus.synced.index) &
                  _notRejected(),
            ))
            .get();

    const chunkSize = 50;

    Map<String, dynamic> toPayload(ActivityEntity a) => {
      'id': a.remoteId,
      'title': a.title,
      'description': a.description,
      'type': a.type,
      'activity_date': _utcIso(a.date),
      'pic_name': a.picName,
    };

    Future<void> commit(ActivityEntity a, Map<String, dynamic> row) async {
      if (row['deleted_at'] != null) {
        await (_db.delete(
          _db.activities,
        )..where((r) => r.id.equals(a.id))).go();
        return;
      }
      await _commitPush(
        _db.activities,
        localId: a.id,
        revision: a.localRevision,
        remoteId: a.remoteId,
        serverVersion: row['updated_at'] as String?,
        markSynced: () =>
            (_db.update(_db.activities)..where((r) => r.id.equals(a.id))).write(
              ActivitiesCompanion(
                syncStatus: Value(domain.SyncStatus.synced),
                updatedAt: Value(
                  DateTime.tryParse(row['updated_at']?.toString() ?? ''),
                ),
              ),
            ),
      );
    }

    Future<void> pushOne(ActivityEntity a) async {
      try {
        final payload = toPayload(a);
        final row = a.syncStatus == domain.SyncStatus.pendingCreate
            ? await _createOrUpdate(
                'activities',
                payload,
                base: a.serverVersion,
              )
            : await _updateOrCreate(
                'activities',
                payload,
                base: a.serverVersion,
              );
        await commit(a, row);
      } catch (e) {
        final msg = await _pushFailed(
          _db.activities,
          a.id,
          a.localRevision,
          'Gagal sync kegiatan ${a.title}',
          e,
        );
        debugPrint(msg);
        errors.add(msg);
      }
    }

    final toUpsert = <ActivityEntity>[];
    for (final a in pending) {
      if (a.syncStatus == domain.SyncStatus.pendingCreate ||
          (a.syncStatus == domain.SyncStatus.pendingUpdate &&
              a.remoteId != null)) {
        if (a.remoteId == null) {
          final newRemoteId = const Uuid().v4();
          await (_db.update(_db.activities)..where((r) => r.id.equals(a.id)))
              .write(ActivitiesCompanion(remoteId: Value(newRemoteId)));
          toUpsert.add(a.copyWith(remoteId: Value(newRemoteId)));
        } else {
          toUpsert.add(a);
        }
      }
    }

    // New rows go in batches; edits one by one, each checked against the
    // version it was made on. One bad row can't sink the others.
    final creates = toUpsert
        .where((a) => a.syncStatus == domain.SyncStatus.pendingCreate)
        .toList();
    for (var i = 0; i < creates.length; i += chunkSize) {
      final chunk = creates.skip(i).take(chunkSize).toList();
      var inserted = <String, Map<String, dynamic>>{};
      try {
        inserted = await _insertMissing(
          'activities',
          chunk.map(toPayload).toList(),
        );
      } catch (e) {
        debugPrint('Batch insert failed, sending one by one: $e');
      }
      for (final a in chunk) {
        final row = inserted[a.remoteId];
        row == null ? await pushOne(a) : await commit(a, row);
      }
    }
    for (final a in toUpsert) {
      if (a.syncStatus != domain.SyncStatus.pendingCreate) await pushOne(a);
    }

    // Deletes, batched the same way.
    final toDelete = pending
        .where((a) => a.syncStatus == domain.SyncStatus.pendingDelete)
        .toList();

    // Separate into items that need server soft-delete (have remoteId)
    // and items that only need local cleanup (no remoteId).
    final toDeleteRemote = toDelete.where((a) => a.remoteId != null).toList();
    final toDeleteLocalOnly = toDelete
        .where((a) => a.remoteId == null)
        .toList();

    // Clean up local-only records immediately (nothing to sync).
    for (final a in toDeleteLocalOnly) {
      await (_db.delete(_db.activities)..where((r) => r.id.equals(a.id))).go();
    }

    for (var i = 0; i < toDeleteRemote.length; i += chunkSize) {
      final end = (i + chunkSize < toDeleteRemote.length)
          ? i + chunkSize
          : toDeleteRemote.length;
      final chunk = toDeleteRemote.sublist(i, end);
      final ids = chunk.map((a) => a.remoteId!).toList();

      try {
        final deleted = await _supabase!
            .from('activities')
            .update(_deletedAtPayload())
            .inFilter('id', ids)
            .select('id');
        // RLS filters rows silently; fall back to row-by-row (which tells
        // "never reached the server" apart from "not allowed") unless every
        // row was actually tombstoned.
        if (deleted.length != ids.length) {
          throw Exception('partial soft-delete');
        }
        for (final a in chunk) {
          await (_db.delete(
            _db.activities,
          )..where((r) => r.id.equals(a.id))).go();
        }
      } catch (e) {
        for (final a in chunk) {
          try {
            await _softDeleteRemote('activities', a.remoteId!);
            await (_db.delete(
              _db.activities,
            )..where((r) => r.id.equals(a.id))).go();
          } catch (e2) {
            final msg = await _pushFailed(
              _db.activities,
              a.id,
              a.localRevision,
              'Gagal hapus kegiatan ${a.title}',
              e2,
            );
            debugPrint(msg);
            errors.add(msg);
          }
        }
      }
    }

    return errors;
  }

  Future<List<String>> _pullActivities() async {
    final errors = <String>[];
    try {
      await _pullPages('activities', (remote) async {
        {
          final remoteId = remote['id'] as String;
          final localRows = await (_db.select(
            _db.activities,
          )..where((t) => t.remoteId.equals(remoteId))).get();
          final local = localRows.isEmpty ? null : localRows.first;

          // Tombstone: soft-deleted on another device. Mirror the delete
          // locally (only when we hold no unsynced local edit of our own)
          // instead of re-inserting/updating it below.
          if (remote['deleted_at'] != null) {
            if (local != null && local.syncStatus == domain.SyncStatus.synced) {
              await (_db.delete(
                _db.activities,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }
          final remoteUpdatedAt = DateTime.tryParse(
            remote['updated_at']?.toString() ?? '',
          );

          if (local == null) {
            await _db
                .into(_db.activities)
                .insert(
                  ActivitiesCompanion(
                    remoteId: Value(remoteId),
                    title: Value(remote['title']),
                    description: Value(remote['description']),
                    type: Value(remote['type']),
                    date: Value(DateTime.parse(remote['activity_date'])),
                    picName: Value(remote['pic_name']),
                    syncStatus: Value(domain.SyncStatus.synced),
                    updatedAt: Value(remoteUpdatedAt),
                    serverVersion: Value(remote['updated_at']?.toString()),
                  ),
                );
          } else if (local.syncStatus == domain.SyncStatus.synced) {
            if (remoteUpdatedAt != null &&
                (local.updatedAt == null ||
                    remoteUpdatedAt.isAfter(local.updatedAt!))) {
              await (_db.update(
                _db.activities,
              )..where((r) => r.id.equals(local.id))).write(
                ActivitiesCompanion(
                  title: Value(remote['title']),
                  description: Value(remote['description']),
                  type: Value(remote['type']),
                  date: Value(DateTime.parse(remote['activity_date'])),
                  picName: Value(remote['pic_name']),
                  updatedAt: Value(remoteUpdatedAt),
                  serverVersion: Value(remote['updated_at']?.toString()),
                ),
              );
            }
          }
        }
        return true;
      });
    } catch (e) {
      final msg = 'Gagal pull kegiatan: $e';
      debugPrint(msg);
      errors.add(msg);
    }
    return errors;
  }

  // --- Mosque Profile Sync ---
  Future<List<String>> _pushMosqueProfile() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.mosqueProfiles)..where(
              (t) =>
                  t.syncStatus.isNotValue(domain.SyncStatus.synced.index) &
                  _notRejected(),
            ))
            .get();

    for (final p in pending) {
      try {
        String? logoUrl;
        // Tracks a logo-specific failure so it never blocks unrelated
        // name/address edits from syncing (previously a missing/failed
        // logo upload threw before the update/insert call ran at all,
        // freezing the whole profile row -- including fields that have
        // nothing to do with the logo -- until the logo problem resolved).
        var logoUploadFailed = false;
        if (p.logoPath != null) {
          if (p.logoPath!.startsWith('http')) {
            // Already a remote URL
            logoUrl = p.logoPath;
          } else {
            // Local file, try to upload
            try {
              logoUrl = await _uploadFile(p.logoPath!, 'logos');
              if (logoUrl == null) logoUploadFailed = true;
            } catch (e) {
              debugPrint('Gagal upload logo masjid: $e');
              logoUploadFailed = true;
            }
          }
        }

        final data = {
          'name': p.name,
          'address': p.address,
          // Omit the key entirely on failure (rather than sending null) so
          // PostgREST leaves the remote logo_url untouched instead of
          // wiping it out.
          // Never send null either: a device whose screen still showed the
          // pre-sync placeholder (no logo) used to wipe the mosque's logo for
          // every device just by saving a name change.
          if (!logoUploadFailed && logoUrl != null) 'logo_url': logoUrl,
        };

        // Nothing in the schema limits mosque_profiles to one row. A device
        // whose local profile has no remoteId yet -- fresh install that edited
        // the profile before its first pull, a reset local DB, a re-register --
        // used to INSERT a second mosque, and from then on different devices
        // would show different names/logos depending on which row their pull
        // happened to land on. Adopt the existing remote row instead; only
        // insert when the mosque genuinely has no profile on the server yet.
        var remoteId = p.remoteId;
        if (remoteId == null) {
          final existing = await _supabase!
              .from('mosque_profiles')
              .select('id')
              .order('created_at', ascending: true)
              .limit(1)
              .maybeSingle();
          remoteId = existing?['id'] as String?;
          // Adopting the server's profile from a device that only ever saw
          // the pre-sync placeholder ("Nama Masjid"/"Alamat Masjid", e.g. it
          // changed just the logo): don't overwrite the real name/address of
          // every device with the placeholder text.
          if (remoteId != null &&
              p.name == ProfilePlaceholder.name &&
              (p.address == null || p.address == ProfilePlaceholder.address)) {
            data.remove('name');
            data.remove('address');
          }
        }

        Map<String, dynamic> response;
        if (p.remoteId != null) {
          response = await _update(
            'mosque_profiles',
            p.remoteId!,
            data,
            base: p.serverVersion,
          );
        } else if (remoteId != null) {
          // First contact with the server's profile: there is no version yet.
          response = await _supabase!
              .from('mosque_profiles')
              .update(data)
              .eq('id', remoteId)
              .select()
              .single();
        } else {
          response = await _supabase!
              .from('mosque_profiles')
              .insert(data)
              .select()
              .single();
        }

        await _commitPush(
          _db.mosqueProfiles,
          localId: p.id,
          revision: p.localRevision,
          remoteId: response['id'] as String?,
          serverVersion: response['updated_at'] as String?,
          markSynced: () =>
              (_db.update(
                _db.mosqueProfiles,
              )..where((r) => r.id.equals(p.id))).write(
                MosqueProfilesCompanion(
                  remoteId: Value(response['id']),
                  syncStatus: Value(
                    logoUploadFailed
                        ? domain.SyncStatus.pendingUpdate
                        : domain.SyncStatus.synced,
                  ),
                  // Adopt the durable remote URL locally after a successful upload so
                  // this device stops depending on the local file (which may later be
                  // cleared). _pullMosqueProfile won't repair it -- the remote row
                  // isn't "newer" -- so it has to happen here.
                  logoPath: (!logoUploadFailed && logoUrl != null)
                      ? Value(logoUrl)
                      : const Value.absent(),
                  updatedAt: Value(
                    DateTime.tryParse(response['updated_at'] ?? ''),
                  ),
                ),
              ),
        );

        if (logoUploadFailed) {
          errors.add(
            'Gagal upload logo masjid (nama/alamat tetap tersinkron, logo akan dicoba lagi)',
          );
        }
      } catch (e) {
        final msg = await _pushFailed(
          _db.mosqueProfiles,
          p.id,
          p.localRevision,
          'Gagal sync profil',
          e,
        );
        debugPrint(msg);
        errors.add(msg);
      }
    }
    return errors;
  }

  Future<List<String>> _pullMosqueProfile() async {
    final errors = <String>[];
    try {
      // order(): nothing constrains mosque_profiles to a single row, and a bare
      // limit(1) lets PostgREST return whichever row it happens to reach first.
      // If duplicates ever exist, two devices would otherwise settle on
      // different profiles and the mosque name/logo would appear to change by
      // itself after a sync. Oldest row wins, consistently, everywhere.
      final response =
          _onlyRow ??
          await _supabase!
              .from('mosque_profiles')
              .select()
              .order('created_at', ascending: true)
              .limit(1)
              .maybeSingle();
      if (response != null) {
        final remoteId = response['id'] as String;
        // order + limit(1) instead of a throwing getSingleOrNull(), in case
        // a pre-fix duplicate row still exists locally on this device.
        final local =
            await (_db.select(_db.mosqueProfiles)
                  ..orderBy([(t) => OrderingTerm.asc(t.id)])
                  ..limit(1))
                .getSingleOrNull();
        final remoteUpdatedAt = DateTime.tryParse(
          response['updated_at']?.toString() ?? '',
        );

        if (local == null) {
          await _db
              .into(_db.mosqueProfiles)
              .insert(
                MosqueProfilesCompanion(
                  remoteId: Value(remoteId),
                  name: Value(response['name']),
                  address: Value(response['address']),
                  logoPath: Value(response['logo_url']),
                  syncStatus: Value(domain.SyncStatus.synced),
                  updatedAt: Value(remoteUpdatedAt),
                  serverVersion: Value(response['updated_at']?.toString()),
                ),
              );
        } else if (local.syncStatus == domain.SyncStatus.synced) {
          if (remoteUpdatedAt != null &&
              (local.updatedAt == null ||
                  remoteUpdatedAt.isAfter(local.updatedAt!))) {
            await (_db.update(
              _db.mosqueProfiles,
            )..where((r) => r.id.equals(local.id))).write(
              MosqueProfilesCompanion(
                name: Value(response['name']),
                address: Value(response['address']),
                logoPath: Value(response['logo_url']),
                updatedAt: Value(remoteUpdatedAt),
                serverVersion: Value(response['updated_at']?.toString()),
              ),
            );
          }
        }
      }
    } catch (e) {
      final msg = 'Gagal pull profil: $e';
      debugPrint(msg);
      errors.add(msg);
    }
    return errors;
  }

  Future<List<String>> _pushUsers() async {
    final errors = <String>[];
    try {
      final client = _supabase;
      if (client == null) {
        errors.add('Supabase client not initialized for user sync');
        return errors;
      }

      // Handle Pending Create
      final pendingCreate =
          await (_db.select(_db.users)..where(
                (t) =>
                    t.syncStatus.equals(domain.SyncStatus.pendingCreate.index),
              ))
              .get();

      final authLocalDatasource = GetIt.I.isRegistered<AuthLocalDatasource>()
          ? GetIt.I<AuthLocalDatasource>()
          : null;

      for (final user in pendingCreate) {
        try {
          final tempUserId = user.remoteId;
          if (authLocalDatasource == null || tempUserId == null) {
            throw Exception('Pending user credential store is unavailable');
          }

          final password = await authLocalDatasource.getPendingUserPassword(
            tempUserId,
          );

          if (password == null) {
            throw Exception('Password not found for pending user');
          }

          final result = await _adminUserService.createUser(
            email: user.email,
            password: password,
            fullName: user.fullName ?? '',
            username: user.username,
            role: user.role,
          );

          if (result.isBackendUnavailable) {
            debugPrint(_adminUserDeferredMessage('create', user.fullName));
            continue;
          }

          if (!result.isSuccess || result.userId == null) {
            throw Exception(result.message ?? 'Admin user create failed');
          }

          await _updateUserSynced(user.id, result.userId!, result.updatedAt);
          await authLocalDatasource.deletePendingUserPassword(tempUserId);
        } catch (e) {
          final msg = 'Gagal create user ${user.fullName}: $e';
          debugPrint(msg);
          errors.add(msg);
        }
      }

      // Handle Pending Update
      final pendingUpdate =
          await (_db.select(_db.users)..where(
                (t) =>
                    t.syncStatus.equals(domain.SyncStatus.pendingUpdate.index) &
                    _notRejected(),
              ))
              .get();

      for (final user in pendingUpdate) {
        if (user.remoteId == null) continue;
        try {
          await _pushUserEdit(user);
        } catch (e) {
          final msg = await _pushFailed(
            _db.users,
            user.id,
            user.localRevision,
            'Gagal update user ${user.fullName}',
            e,
          );
          debugPrint(msg);
          errors.add(msg);
        }
      }

      // Handle Pending Delete
      final pendingDelete =
          await (_db.select(_db.users)..where(
                (t) =>
                    t.syncStatus.equals(domain.SyncStatus.pendingDelete.index),
              ))
              .get();

      for (final user in pendingDelete) {
        if (user.remoteId == null) {
          // Local only, just delete
          await (_db.delete(
            _db.users,
          )..where((r) => r.id.equals(user.id))).go();
          continue;
        }

        try {
          final result = await _adminUserService.deleteUser(user.remoteId!);
          if (result.isBackendUnavailable) {
            debugPrint(_adminUserDeferredMessage('delete', user.fullName));
            continue;
          }

          if (!result.isSuccess) {
            throw Exception(result.message ?? 'Admin user delete failed');
          }

          // Delete from local DB - only reaches here if no exception or 404
          await (_db.delete(
            _db.users,
          )..where((r) => r.id.equals(user.id))).go();
        } catch (e) {
          final msg = 'Gagal delete user ${user.fullName}: $e';
          debugPrint(msg);
          errors.add(msg);
        }
      }
    } catch (e) {
      errors.add('Error preparing user sync: $e');
    }
    return errors;
  }

  /// Writes a user edit only over the profile it was made on, so it never
  /// replaces a newer name or role. That write goes straight to the table (row
  /// level security allows exactly what admin-users does); the function is only
  /// needed for the login address, which lives in Supabase Auth.
  Future<void> _pushUserEdit(UserEntity user) async {
    final remoteId = user.remoteId!;
    // Own row: row level security pins the role, so it is never part of it.
    final self = remoteId == _supabase!.auth.currentUser?.id;
    final row = await updateIfUnchanged(
      _supabase,
      'profiles',
      remoteId,
      {
        'full_name': user.fullName,
        'username': user.username,
        if (self) 'email': user.email else 'role': user.role,
      },
      base: user.serverVersion,
      alsoMine: {if (!self) 'email': user.email},
    );
    if (row == null) {
      throw const SyncRejectedException(
        'server menolak perubahan (pengguna tidak ditemukan)',
      );
    }

    var version = row['updated_at'] as String?;
    if (!self && user.email.toLowerCase() != '${row['email']}'.toLowerCase()) {
      // Keep the new version even if the address fails, or the retry would
      // take this device's own write for someone else's.
      await _setUserVersion(user.id, version);
      // Name and role are what the server has now: an admin-users deployed
      // before 10 Dec 2026 turns a missing role into "viewer".
      final result = await _adminUserService.updateUser(
        userId: remoteId,
        email: user.email,
        fullName: (row['full_name'] as String?) ?? '',
        username: row['username'] as String?,
        role: (row['role'] as String?) ?? 'viewer',
      );
      if (result.isBackendUnavailable) {
        debugPrint(_adminUserDeferredMessage('update', user.fullName));
        return;
      }
      if (!result.isSuccess) {
        throw Exception(result.message ?? 'Admin user update failed');
      }
      version = result.updatedAt ?? version;
    }

    await _commitPush(
      _db.users,
      localId: user.id,
      revision: user.localRevision,
      serverVersion: version,
      markSynced: () =>
          (_db.update(_db.users)..where((r) => r.id.equals(user.id))).write(
            UsersCompanion(
              syncStatus: Value(domain.SyncStatus.synced),
              updatedAt: Value(DateTime.tryParse(version ?? '')),
            ),
          ),
    );
  }

  Future<void> _setUserVersion(int localId, String? version) =>
      _db.customUpdate(
        'UPDATE users SET server_version = ? WHERE id = ?',
        variables: [Variable<String>(version), Variable.withInt(localId)],
        updates: {_db.users},
      );

  /// Changes what an account signs in with. admin-users also rewrites the
  /// profile (with what it holds now), which bumps its version: the returned one is what
  /// an edit made at [base] builds on, so that does not read as someone else's
  /// change. A profile already changed by someone else keeps [base].
  Future<({AdminUserResult result, String? base})> setUserLogin(
    String remoteId, {
    String? email,
    String? password,
    required String? base,
  }) async {
    try {
      final row = await _supabase!
          .from('profiles')
          .select()
          .eq('id', remoteId)
          .single();
      final result = await _adminUserService.updateUser(
        userId: remoteId,
        password: password,
        email: email ?? (row['email'] as String?) ?? '',
        fullName: (row['full_name'] as String?) ?? '',
        username: row['username'] as String?,
        role: (row['role'] as String?) ?? 'viewer',
      );
      final version = row['updated_at'] as String;
      final untouched = base == null
          ? version == row['created_at']
          : sameVersion(base, version);
      if (!result.isSuccess || !untouched) return (result: result, base: base);
      // The local copy too, or its next edit would look outdated.
      await _db.customUpdate(
        'UPDATE users SET server_version = ? WHERE remote_id = ? '
        'AND server_version IS ?',
        variables: [
          Variable<String>(result.updatedAt),
          Variable.withString(remoteId),
          Variable<String>(base),
        ],
        updates: {_db.users},
      );
      return (result: result, base: result.updatedAt);
    } catch (e) {
      return (result: AdminUserResult.failure('$e'), base: base);
    }
  }

  String _adminUserDeferredMessage(String action, String? name) {
    final userName = (name == null || name.trim().isEmpty)
        ? 'pengguna'
        : name.trim();
    return 'Sync user $action untuk $userName ditunda: Edge Function admin-users belum tersedia';
  }

  Future<List<String>> _pullUsers() async {
    final errors = <String>[];
    try {
      // Users deleted by an admin are HARD-deleted server-side (profiles has
      // no tombstone), so a cursor pull can never see them go. Reconcile
      // against the full id list (profiles are few) and drop synced local
      // copies that no longer exist; unsynced local rows are left alone.
      final remoteRows = await _supabase!.from('profiles').select();
      final remoteIds = remoteRows.map((row) => row['id'] as String).toSet();
      // Safety: our own profile must be visible, otherwise the list is not
      // trustworthy (RLS change, partial response) -- skip reconciliation.
      final selfId = _supabase.auth.currentUser?.id;
      // Our own role as the server has it now. A role changed by an admin on
      // another device used to reach only the local users table: this session
      // kept acting (and offline login kept restoring) the old role until a
      // restart, so a demoted user's new writes were all rejected by RLS.
      for (final row in remoteRows) {
        if (row['id'] != selfId || row['role'] == null) continue;
        final role = row['role'] as String;
        final email =
            (row['email'] as String?) ?? _supabase.auth.currentUser?.email;
        if (email != null && GetIt.I.isRegistered<AuthLocalDatasource>()) {
          try {
            await GetIt.I<AuthLocalDatasource>().saveStoredRole(email, role);
          } catch (e) {
            debugPrint('Gagal menyimpan role terbaru: $e');
          }
        }
        _selfRole.add(role);
      }
      final canReconcile = selfId != null && remoteIds.contains(selfId);
      final localSynced = !canReconcile
          ? const <UserEntity>[]
          : await (_db.select(_db.users)..where(
                  (t) =>
                      t.syncStatus.equals(domain.SyncStatus.synced.index) &
                      t.remoteId.isNotNull(),
                ))
                .get();
      for (final u in localSynced) {
        if (!remoteIds.contains(u.remoteId)) await _dropUser(u);
      }

      // All of them, not only those past a cursor: a local copy refreshed by
      // other means (login, own profile page) must still get its version.
      for (final row in remoteRows) {
        await _mergeProfile(row);
        if (row['id'] == selfId) await _refreshOwnMetadata(row);
      }
    } catch (e) {
      final msg = 'Gagal pull users: $e';
      debugPrint(msg);
      errors.add(msg);
    }
    return errors;
  }

  Future<void> _dropUser(UserEntity user) async {
    await (_db.delete(_db.users)..where((r) => r.id.equals(user.id))).go();
    // Offline login only checks the cached hash, so a user removed by an admin
    // could keep opening the app offline on this device.
    try {
      if (GetIt.I.isRegistered<AuthLocalDatasource>()) {
        await GetIt.I<AuthLocalDatasource>().removeCachedPassword(user.email);
      }
    } catch (e) {
      debugPrint('Could not revoke offline login for ${user.email}: $e');
    }
  }

  /// Stores a server profile, leaving a row with an unsent edit alone.
  Future<void> _mergeProfile(Map<String, dynamic> remote) async {
    final remoteId = remote['id'] as String;
    final local = (await (_db.select(
      _db.users,
    )..where((t) => t.remoteId.equals(remoteId))).get()).firstOrNull;
    final email = (remote['email'] as String?) ?? '';
    final username = remote['username'] as String?;
    final fullName = remote['full_name'] as String?;
    final role = (remote['role'] as String?) ?? 'viewer';
    final version = remote['updated_at'] as String?;
    final values = UsersCompanion(
      email: Value(email),
      username: Value(username),
      fullName: Value(fullName),
      role: Value(role),
      syncStatus: Value(domain.SyncStatus.synced),
      updatedAt: Value(DateTime.tryParse(version ?? '')),
      serverVersion: Value(version),
    );

    if (local == null) {
      await _db
          .into(_db.users)
          .insert(
            values.copyWith(
              remoteId: Value(remoteId),
              createdAt: Value(
                DateTime.tryParse('${remote['created_at']}') ?? DateTime.now(),
              ),
            ),
          );
    } else if (local.syncStatus == domain.SyncStatus.synced &&
        (local.serverVersion != version ||
            local.email != email ||
            local.username != username ||
            local.fullName != fullName ||
            local.role != role)) {
      await (_db.update(
        _db.users,
      )..where((t) => t.id.equals(local.id))).write(values);
    }
  }

  /// The name on screen comes from the session's own metadata. An admin's
  /// rename only changes the profile, so this account copies it over itself.
  Future<void> _refreshOwnMetadata(Map<String, dynamic> profile) async {
    final metadata = _supabase!.auth.currentUser?.userMetadata ?? {};
    final changed = {
      for (final key in const ['full_name', 'username'])
        if (((profile[key] as String?)?.isNotEmpty ?? false) &&
            profile[key] != metadata[key])
          key: profile[key],
    };
    if (changed.isEmpty) return;
    try {
      await _supabase.auth.updateUser(UserAttributes(data: changed));
    } catch (e) {
      debugPrint('Could not refresh own profile name: $e');
    }
  }

  Future<String?> _uploadFile(String path, String bucket) async {
    final supabase = _supabase;
    if (supabase == null) return null;

    // Use local filename which already contains timestamp from TransactionFormPage
    // format: proof_{timestamp}_{basename}
    // This ensures consistency and avoids duplicates on retry (with upsert)
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) {
      debugPrint('Error: Cannot upload file without authenticated user');
      return null;
    }

    final rawFileName = p.basename(path);
    // Sanitize filename: replace spaces and non-ascii with underscores
    final sanitizedFileName = rawFileName.replaceAll(
      RegExp(r'[^a-zA-Z0-9._-]'),
      '_',
    );
    final fileName = '$userId/$sanitizedFileName';

    try {
      if (kIsWeb) {
        // On web, images are kept as data: URLs (see core/utils/web_image.dart)
        // and uploaded straight from their bytes: no fetch, no dart:io.
        final img = decodeImageDataUrl(path);
        if (img != null) {
          final webName = '$userId/${img.name}';
          await supabase.storage
              .from(bucket)
              .uploadBinary(
                webName,
                img.bytes,
                fileOptions: FileOptions(
                  upsert: true,
                  contentType: img.mimeType,
                ),
              );
          return supabase.storage.from(bucket).getPublicUrl(webName);
        }
        if (path.startsWith('blob:')) {
          // Written by an older web build: the blob died with that tab and
          // can never be read again. Throwing an unrecoverable marker lets the
          // caller drop it instead of retrying the row forever.
          throw const _LostWebImage();
        }
        // Local filesystem paths are not accessible from web context.
        debugPrint('Warning: Cannot upload local file from web context: $path');
        return null;
      } else {
        final file = File(path);
        if (!await file.exists()) {
          debugPrint('File not found for upload: $path');
          return null;
        }

        await supabase.storage
            .from(bucket)
            .upload(
              fileName,
              file,
              fileOptions: const FileOptions(upsert: true),
            );
        final publicUrl = supabase.storage.from(bucket).getPublicUrl(fileName);
        return publicUrl;
      }
    } catch (e) {
      debugPrint('Error uploading file ($path) to bucket ($bucket): $e');
      rethrow;
    }
  }

  Future<void> _updateUserSynced(
    int localId,
    String remoteId,
    String? updatedAt,
  ) async {
    await (_db.update(_db.users)..where((r) => r.id.equals(localId))).write(
      UsersCompanion(
        remoteId: Value(remoteId),
        syncStatus: Value(domain.SyncStatus.synced),
        updatedAt: Value(DateTime.tryParse(updatedAt ?? '')),
      ),
    );
  }
}

/// A `blob:` image path from an older web build whose tab is gone: unreadable
/// forever, so it is dropped rather than retried.
class _LostWebImage implements Exception {
  const _LostWebImage();
}

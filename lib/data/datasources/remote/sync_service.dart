import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:injectable/injectable.dart';
import 'package:get_it/get_it.dart';
import 'package:masjid_app/core/constants/env.dart';
import 'package:masjid_app/core/services/admin_user_service.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:uuid/uuid.dart';

class SyncResult {
  final bool isSuccess;
  final List<String> errors;

  SyncResult({required this.isSuccess, this.errors = const []});

  factory SyncResult.success() => SyncResult(isSuccess: true);
  factory SyncResult.failure(List<String> errors) =>
      SyncResult(isSuccess: false, errors: errors);
}

/// What happened to a local row while its push request was in flight.
enum _Settle { unchanged, changed, gone }

@lazySingleton
class SyncService {
  static const alreadyRunningMessage = 'Sync already in progress';

  static const _pageSize = 500;
  static const _chunkSize = 50;

  /// Each incremental pull re-reads this much history before its watermark.
  /// `updated_at` is stamped when a server transaction STARTS, so a slow write
  /// can commit after a faster, later-stamped one has already been pulled.
  /// Merging is idempotent, so re-reading a few rows is free insurance.
  static const _cursorOverlap = Duration(minutes: 5);

  /// Default packages seeded on every install with fixed server ids.
  static const _seededPackageIds = {
    '00000000-0000-4000-8000-000000250000',
    '00000000-0000-4000-8000-000000275000',
  };

  final AppDatabase _db;
  late final SupabaseClient? _supabase;
  late final AdminUserService _adminUserService;
  final bool _requireEnvConfig;
  final AuthLocalDatasource? _injectedAuthLocalDatasource;
  StreamSubscription? _connectivitySubscription;
  StreamSubscription? _authSubscription;

  bool _isSyncing = false;
  final StreamController<bool> _isSyncingController =
      StreamController<bool>.broadcast();
  Stream<bool> get isSyncing => _isSyncingController.stream;

  final StreamController<SyncResult> _syncResultController =
      StreamController<SyncResult>.broadcast();
  Stream<SyncResult> get onSyncResult => _syncResultController.stream;

  SyncService(this._db)
    : _requireEnvConfig = true,
      _injectedAuthLocalDatasource = null {
    try {
      final client = Supabase.instance.client;
      _supabase = client;
      _adminUserService = AdminUserService(client);
      _initConnectivityListener();
      _initAuthListener(client);
    } catch (_) {
      _supabase = null;
      _adminUserService = const AdminUserService(null);
    }
  }

  /// Runs the sync engine against an explicit client, without platform
  /// listeners or the compile-time configuration gate.
  @visibleForTesting
  SyncService.withClient(
    this._db,
    SupabaseClient client, {
    AuthLocalDatasource? authLocalDatasource,
  }) : _requireEnvConfig = false,
       _injectedAuthLocalDatasource = authLocalDatasource {
    _supabase = client;
    _adminUserService = AdminUserService(client);
  }

  AuthLocalDatasource? get _authLocalDatasource =>
      _injectedAuthLocalDatasource ??
      (GetIt.I.isRegistered<AuthLocalDatasource>()
          ? GetIt.I<AuthLocalDatasource>()
          : null);

  void _initConnectivityListener() {
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      List<ConnectivityResult> results,
    ) {
      if (results.contains(ConnectivityResult.mobile) ||
          results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet)) {
        debugPrint('Connectivity restored. Triggering sync...');
        syncData();
      } else if (results.contains(ConnectivityResult.none)) {
        _isSyncingController.add(false); // Stop showing sync if offline
      }
    });
  }

  // Without this, a fresh login showed an empty app until the user found the
  // sync button: the startup sync had already run (and failed) while signed out.
  void _initAuthListener(SupabaseClient client) {
    _authSubscription = client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.signedIn) syncData();
    }, onError: (Object e) => debugPrint('Auth stream error: $e'));
  }

  void dispose() {
    _connectivitySubscription?.cancel();
    _authSubscription?.cancel();
    _isSyncingController.close();
    _syncResultController.close();
  }

  Future<SyncResult> syncData() async {
    if (_isSyncing) {
      return SyncResult.failure([alreadyRunningMessage]);
    }

    // Check if Supabase is initialized properly
    if (_requireEnvConfig && !Env.hasValidConfig) {
      return SyncResult.failure([
        'Sinkronisasi nonaktif: server belum dikonfigurasi',
      ]);
    }

    try {
      if (_supabase == null || _supabase.auth.currentSession == null) {
        return SyncResult.failure([
          'Belum login online, data masih tersimpan di perangkat (mode offline)',
        ]);
      }
    } catch (_) {
      // Supabase probably not initialized
      return SyncResult.failure(['Sinkronisasi nonaktif (mode offline)']);
    }

    // Set _isSyncing INSIDE the try block so pre-check exceptions above
    // don't leave the flag stuck as true (which would deadlock all future syncs).
    _isSyncing = true;
    _isSyncingController.add(true);
    final allErrors = <String>[];

    Future<void> run(
      String section,
      List<Future<List<String>> Function()> steps,
    ) async {
      for (final step in steps) {
        try {
          allErrors.addAll(await step());
        } catch (e) {
          allErrors.add('Sync System Error ($section): $e');
        }
      }
    }

    try {
      await run('Transactions', [_pushTransactions, _pullTransactions]);
      // Participant DELETES go after the payment push: a participant is only
      // deletable once the server has also seen their payments being removed.
      await run('Qurban', [
        _pushQurbanPackages,
        _pullQurbanPackages,
        _pushQurbanParticipants,
        _pullQurbanParticipants,
        _pushQurbanPayments,
        _pullQurbanPayments,
        _pushQurbanParticipantDeletes,
      ]);
      await run('Activities', [_pushActivities, _pullActivities]);
      await run('Profile', [_pushMosqueProfile, _pullMosqueProfile]);
      await run('Users', [_pushUsers, _pullUsers]);
      await run('AuditLogs', [_pushAuditLogs, _pullAuditLogs]);
    } finally {
      _isSyncing = false;
      _isSyncingController.add(false);
    }

    final result = allErrors.isEmpty
        ? SyncResult.success()
        : SyncResult.failure(allErrors);
    _syncResultController.add(result);
    return result;
  }

  // --- Shared helpers ---

  // Drift hands back LOCAL DateTimes, and a local toIso8601String() carries no
  // offset -- Postgres then reads it as UTC, shifting every date by the
  // device's UTC offset. Everything sent to the server must go through this.
  String _iso(DateTime value) => value.toUtc().toIso8601String();

  DateTime? _parseDate(Object? value) =>
      DateTime.tryParse(value?.toString() ?? '');

  bool _isNewer(DateTime? local, DateTime? remote) =>
      remote != null && (local == null || remote.isAfter(local));

  void _report(List<String> errors, String message) {
    debugPrint(message);
    errors.add(message);
  }

  // Soft-delete payload. We UPDATE deleted_at instead of hard-DELETEing so the
  // removal reaches other devices on their next pull -- a hard DELETE was
  // invisible to pulls (they only insert/update), leaving already-synced
  // devices holding the row forever with permanently wrong balances/totals.
  // handle_updated_at() bumps updated_at on this UPDATE, so the pull cursor
  // observes the tombstone.
  Map<String, dynamic> _deletedAtPayload() => {
    'deleted_at': _iso(DateTime.now()),
  };

  Future<void> _softDelete(String table, String remoteId) async {
    final updated = await _supabase!
        .from(table)
        .update(_deletedAtPayload())
        .eq('id', remoteId)
        .select('id');
    if (updated.isNotEmpty) return;
    // RLS refuses an UPDATE by silently matching zero rows. Dropping the local
    // copy then would leave the row alive on every other device.
    final stillThere = await _supabase
        .from(table)
        .select('id')
        .eq('id', remoteId)
        .isFilter('deleted_at', null)
        .limit(1);
    if (stillThere.isNotEmpty) {
      throw Exception(
        'Server menolak penghapusan. Periksa hak akses (role) akun ini.',
      );
    }
  }

  /// Applies the result of a push only if nobody edited the row while the
  /// request was in flight. Blindly writing `synced` here used to discard such
  /// an edit: it was never pushed, and the next pull overwrote it.
  Future<_Settle> _settle<D extends DataClass>(
    Selectable<D> row,
    D snapshot, {
    required Future<void> Function() onUnchanged,
    required Future<void> Function(D current) onChanged,
  }) {
    return _db.transaction(() async {
      final current = await row.getSingleOrNull();
      if (current == null) return _Settle.gone;
      if (current.toJsonString() == snapshot.toJsonString()) {
        await onUnchanged();
        return _Settle.unchanged;
      }
      await onChanged(current);
      return _Settle.changed;
    });
  }

  // The row now exists on the server, so a still-"pendingCreate" local edit is
  // really an update from here on.
  domain.SyncStatus _stillPending(domain.SyncStatus status) =>
      status == domain.SyncStatus.pendingCreate
      ? domain.SyncStatus.pendingUpdate
      : status;

  Future<DateTime?> _readCursor(String name) async {
    final row = await (_db.select(
      _db.syncCursors,
    )..where((t) => t.name.equals(name))).getSingleOrNull();
    return _parseDate(row?.value);
  }

  Future<void> _writeCursor(String name, DateTime value) {
    return _db
        .into(_db.syncCursors)
        .insertOnConflictUpdate(
          SyncCursorsCompanion.insert(name: name, value: _iso(value)),
        );
  }

  /// Fetches every row of [table] changed since the last successful pull.
  ///
  /// The watermark is stored separately from the data and advances ONLY from
  /// rows read off the server. Deriving it from local rows let a row this
  /// device had just pushed (stamped "now") jump the watermark past changes
  /// other devices had made earlier, which were then never downloaded.
  ///
  /// [apply] returns false when a row can't be merged yet (e.g. its parent
  /// hasn't arrived); the watermark is then held back so it is retried.
  Future<void> _pullChanges(
    String table, {
    String cursorColumn = 'updated_at',
    required Future<bool> Function(Map<String, dynamic> row) apply,
  }) async {
    final since = await _readCursor(table);
    DateTime? newest;
    DateTime? oldestSkipped;
    String? lastStamp;
    String? lastId;

    while (true) {
      var query = _supabase!.from(table).select();
      if (since != null) {
        query = query.gte(cursorColumn, _iso(since.subtract(_cursorOverlap)));
      }
      if (lastStamp != null) {
        // Keyset pagination on (stamp, id): a bulk write gives many rows the
        // same timestamp, and "stamp > last" would skip the rest of that group.
        query = query.or(
          '$cursorColumn.gt."$lastStamp",'
          'and($cursorColumn.eq."$lastStamp",id.gt."$lastId")',
        );
      }
      final rows = await query
          .order(cursorColumn, ascending: true)
          .order('id', ascending: true)
          .limit(_pageSize);

      for (final row in rows) {
        final stamp = _parseDate(row[cursorColumn]);
        final applied = await apply(row);
        if (stamp == null) continue;
        if (!applied) oldestSkipped ??= stamp;
        if (newest == null || stamp.isAfter(newest)) newest = stamp;
      }

      if (rows.length < _pageSize) break;
      lastStamp = rows.last[cursorColumn]?.toString();
      lastId = rows.last['id']?.toString();
      if (lastStamp == null) break;
    }

    final watermark = oldestSkipped ?? newest;
    if (watermark != null) await _writeCursor(table, watermark);
  }

  // --- Transactions Sync ---

  Future<List<String>> _pushTransactions() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.transactions)..where(
              (t) => t.syncStatus.isNotValue(domain.SyncStatus.synced.index),
            ))
            .get();

    for (final t in pending) {
      try {
        if (t.syncStatus == domain.SyncStatus.pendingDelete) {
          // A pendingDelete with no remoteId was created and deleted offline --
          // there's nothing to sync, just clean up locally.
          if (t.remoteId != null) {
            await _softDelete('transactions', t.remoteId!);
          }
          await (_db.delete(
            _db.transactions,
          )..where((r) => r.id.equals(t.id))).go();
          continue;
        }

        final uploadedUrls = <String>[];
        final failedPaths = <String>[];
        for (final path in t.proofPaths) {
          try {
            final url = await _uploadFile(path, 'proofs');
            if (url != null) {
              uploadedUrls.add(url);
            } else {
              // _uploadFile returns null (no exception) when the local proof
              // file is missing. Keep it queued instead of silently marking
              // the transaction synced with the proof dropped.
              failedPaths.add(path);
            }
          } catch (e) {
            debugPrint('Error uploading proof $path: $e');
            failedPaths.add(path);
          }
        }
        final mergedUrls = {...t.proofUrls, ...uploadedUrls}.toList();

        // The id is generated and persisted BEFORE the request, so a retry
        // after a lost response upserts the same row instead of duplicating it.
        final remoteId = t.remoteId ?? const Uuid().v4();
        if (t.remoteId == null) {
          await (_db.update(_db.transactions)..where((r) => r.id.equals(t.id)))
              .write(TransactionsCompanion(remoteId: Value(remoteId)));
        }
        final snapshot = t.copyWith(remoteId: Value(remoteId));

        final response = await _supabase!
            .from('transactions')
            .upsert({
              'id': remoteId,
              'type': t.type == domain.TransactionType.income
                  ? 'income'
                  : 'expense',
              'amount': t.amount,
              'category': t.category,
              'description': t.description,
              'transaction_date': _iso(t.date),
              'proof_url': mergedUrls.isEmpty ? null : mergedUrls,
              'source': t.source,
              'source_ref': t.sourceRef,
            })
            .select()
            .single();

        final byId = _db.select(_db.transactions)
          ..where((r) => r.id.equals(t.id));
        Future<void> write(TransactionsCompanion companion) => (_db.update(
          _db.transactions,
        )..where((r) => r.id.equals(t.id))).write(companion);

        final outcome = await _settle(
          byId,
          snapshot,
          onUnchanged: () => write(
            TransactionsCompanion(
              syncStatus: Value(
                failedPaths.isEmpty
                    ? domain.SyncStatus.synced
                    : domain.SyncStatus.pendingUpdate,
              ),
              proofUrls: Value(mergedUrls),
              proofPaths: Value(failedPaths),
              updatedAt: Value(_parseDate(response['updated_at'])),
            ),
          ),
          onChanged: (current) => write(
            TransactionsCompanion(
              syncStatus: Value(_stillPending(current.syncStatus)),
            ),
          ),
        );
        if (outcome == _Settle.gone) {
          await _softDelete('transactions', remoteId);
        } else if (failedPaths.isNotEmpty) {
          _report(
            errors,
            'Transaksi ${t.category} tersinkron, tetapi ${failedPaths.length} '
            'foto bukti gagal diunggah dan akan dicoba lagi',
          );
        }
      } catch (e) {
        _report(errors, 'Gagal sync transaksi ${t.category}: $e');
      }
    }
    return errors;
  }

  List<String> _parseProofUrls(Object? raw) {
    if (raw is List) return raw.map((e) => e.toString()).toList();
    if (raw is! String || raw.isEmpty) return [];
    if (!raw.startsWith('[')) return [raw];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.map((e) => e.toString()).toList();
    } catch (_) {}
    return [];
  }

  Future<List<String>> _pullTransactions() async {
    final errors = <String>[];
    try {
      await _pullChanges(
        'transactions',
        apply: (remote) => _db.transaction(() async {
          final remoteId = remote['id'] as String;
          final local =
              await (_db.select(_db.transactions)
                    ..where((t) => t.remoteId.equals(remoteId))
                    ..limit(1))
                  .getSingleOrNull();
          // A local row with unsynced edits always wins until it is pushed.
          if (local != null && local.syncStatus != domain.SyncStatus.synced) {
            return true;
          }

          // Tombstone: soft-deleted on another device.
          if (remote['deleted_at'] != null) {
            if (local != null) {
              await (_db.delete(
                _db.transactions,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }

          final updatedAt = _parseDate(remote['updated_at']);
          if (local != null && !_isNewer(local.updatedAt, updatedAt)) {
            return true;
          }
          final companion = TransactionsCompanion(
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
            proofUrls: Value(_parseProofUrls(remote['proof_url'])),
            source: Value(
              remote['source']?.toString() ?? domain.TransactionSource.manual,
            ),
            sourceRef: Value(remote['source_ref']?.toString()),
            syncStatus: const Value(domain.SyncStatus.synced),
            updatedAt: Value(updatedAt),
          );
          if (local == null) {
            await _db.into(_db.transactions).insert(companion);
          } else {
            await (_db.update(
              _db.transactions,
            )..where((r) => r.id.equals(local.id))).write(companion);
          }
          return true;
        }),
      );
    } catch (e) {
      _report(errors, 'Gagal pull transaksi: $e');
    }
    return errors;
  }

  // --- Qurban Sync ---

  Future<List<String>> _pushQurbanPackages() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.qurbanPackages)..where(
              (t) => t.syncStatus.isNotValue(domain.SyncStatus.synced.index),
            ))
            .get();

    for (final package in pending) {
      try {
        Future<void> write(QurbanPackagesCompanion companion) => (_db.update(
          _db.qurbanPackages,
        )..where((r) => r.id.equals(package.id))).write(companion);

        if (package.syncStatus == domain.SyncStatus.pendingDelete) {
          if (package.remoteId != null) {
            await _softDelete('qurban_packages', package.remoteId!);
          }
          await (_db.delete(
            _db.qurbanPackages,
          )..where((r) => r.id.equals(package.id))).go();
          continue;
        }

        // An untouched seeded default was assumed into existence, not authored:
        // the server owns it. Pushing it would revert another device's edits,
        // and fails outright for roles that may not write packages.
        if (package.syncStatus == domain.SyncStatus.pendingCreate &&
            _seededPackageIds.contains(package.remoteId)) {
          await write(
            const QurbanPackagesCompanion(
              syncStatus: Value(domain.SyncStatus.synced),
              updatedAt: Value(null),
            ),
          );
          continue;
        }

        final remoteId = package.remoteId ?? const Uuid().v4();
        if (package.remoteId == null) {
          await write(QurbanPackagesCompanion(remoteId: Value(remoteId)));
        }
        final snapshot = package.copyWith(remoteId: Value(remoteId));

        final response = await _supabase!
            .from('qurban_packages')
            .upsert({
              'id': remoteId,
              'name': package.name,
              'monthly_amount': package.monthlyAmount,
              'is_active': package.isActive,
            })
            .select()
            .single();

        final outcome = await _settle(
          _db.select(_db.qurbanPackages)..where((r) => r.id.equals(package.id)),
          snapshot,
          onUnchanged: () => write(
            QurbanPackagesCompanion(
              syncStatus: const Value(domain.SyncStatus.synced),
              updatedAt: Value(_parseDate(response['updated_at'])),
            ),
          ),
          onChanged: (current) => write(
            QurbanPackagesCompanion(
              syncStatus: Value(_stillPending(current.syncStatus)),
            ),
          ),
        );
        if (outcome == _Settle.gone) {
          await _softDelete('qurban_packages', remoteId);
        }
      } catch (e) {
        _report(errors, 'Gagal sync paket qurban ${package.name}: $e');
      }
    }
    return errors;
  }

  Future<List<String>> _pullQurbanPackages() async {
    final errors = <String>[];
    try {
      await _pullChanges(
        'qurban_packages',
        apply: (remote) => _db.transaction(() async {
          final remoteId = remote['id'] as String;
          final local =
              await (_db.select(_db.qurbanPackages)
                    ..where((t) => t.remoteId.equals(remoteId))
                    ..limit(1))
                  .getSingleOrNull();
          if (local != null && local.syncStatus != domain.SyncStatus.synced) {
            return true;
          }
          if (remote['deleted_at'] != null) {
            if (local != null) {
              await (_db.delete(
                _db.qurbanPackages,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }
          final updatedAt = _parseDate(remote['updated_at']);
          if (local != null && !_isNewer(local.updatedAt, updatedAt)) {
            return true;
          }
          final companion = QurbanPackagesCompanion(
            remoteId: Value(remoteId),
            name: Value(remote['name'] ?? ''),
            monthlyAmount: Value((remote['monthly_amount'] as num).toDouble()),
            isActive: Value(remote['is_active'] ?? true),
            syncStatus: const Value(domain.SyncStatus.synced),
            updatedAt: Value(updatedAt),
          );
          if (local == null) {
            await _db.into(_db.qurbanPackages).insert(companion);
          } else {
            await (_db.update(
              _db.qurbanPackages,
            )..where((r) => r.id.equals(local.id))).write(companion);
          }
          return true;
        }),
      );
    } catch (e) {
      _report(errors, 'Gagal pull paket qurban: $e');
    }
    return errors;
  }

  Future<List<String>> _pushQurbanParticipants() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.qurbanParticipants)..where(
              (t) => t.syncStatus.isIn([
                domain.SyncStatus.pendingCreate.index,
                domain.SyncStatus.pendingUpdate.index,
              ]),
            ))
            .get();

    final toUpsert = <QurbanParticipantEntity>[];
    for (final participant in pending) {
      var snapshot = participant;
      if (participant.remoteId == null) {
        final remoteId = const Uuid().v4();
        await (_db.update(_db.qurbanParticipants)
              ..where((r) => r.id.equals(participant.id)))
            .write(QurbanParticipantsCompanion(remoteId: Value(remoteId)));
        snapshot = participant.copyWith(remoteId: Value(remoteId));
      }
      toUpsert.add(snapshot);
    }

    Map<String, dynamic> toPayload(QurbanParticipantEntity p) => {
      'id': p.remoteId,
      'name': p.name,
      'phone': p.phone,
      'address': p.address,
      'notes': p.notes,
      'start_month': _iso(p.startMonth),
      'monthly_amount': p.monthlyAmount,
      'total_months': p.totalMonths,
    };

    // Chunked upsert, with a row-by-row fallback so one bad row can't sink an
    // otherwise-good chunk.
    Future<void> push(List<QurbanParticipantEntity> chunk) async {
      final response = await _supabase!
          .from('qurban_participants')
          .upsert(chunk.map(toPayload).toList())
          .select();
      final updatedAtById = {
        for (final row in response) row['id'] as String: row['updated_at'],
      };
      for (final snapshot in chunk) {
        Future<void> write(QurbanParticipantsCompanion companion) =>
            (_db.update(
              _db.qurbanParticipants,
            )..where((r) => r.id.equals(snapshot.id))).write(companion);
        final outcome = await _settle(
          _db.select(_db.qurbanParticipants)
            ..where((r) => r.id.equals(snapshot.id)),
          snapshot,
          onUnchanged: () => write(
            QurbanParticipantsCompanion(
              syncStatus: const Value(domain.SyncStatus.synced),
              updatedAt: Value(_parseDate(updatedAtById[snapshot.remoteId])),
            ),
          ),
          onChanged: (current) => write(
            QurbanParticipantsCompanion(
              syncStatus: Value(_stillPending(current.syncStatus)),
            ),
          ),
        );
        if (outcome == _Settle.gone) {
          await _softDelete('qurban_participants', snapshot.remoteId!);
        }
      }
    }

    await _inChunks(
      toUpsert,
      push,
      (p, e) => _report(errors, 'Gagal sync peserta qurban ${p.name}: $e'),
    );
    return errors;
  }

  Future<void> _inChunks<T>(
    List<T> items,
    Future<void> Function(List<T> chunk) push,
    void Function(T item, Object error) onError,
  ) async {
    for (var i = 0; i < items.length; i += _chunkSize) {
      final end = (i + _chunkSize < items.length)
          ? i + _chunkSize
          : items.length;
      final chunk = items.sublist(i, end);
      try {
        await push(chunk);
      } catch (_) {
        for (final item in chunk) {
          try {
            await push([item]);
          } catch (e) {
            onError(item, e);
          }
        }
      }
    }
  }

  Future<List<String>> _pushQurbanParticipantDeletes() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.qurbanParticipants)..where(
              (t) => t.syncStatus.equals(domain.SyncStatus.pendingDelete.index),
            ))
            .get();

    for (final participant in pending) {
      try {
        if (participant.remoteId != null) {
          // Re-check for live payments on the SERVER right before deleting:
          // another device may have synced payments this one hasn't pulled.
          final remotePayments = await _supabase!
              .from('qurban_payments')
              .select('id')
              .eq('participant_id', participant.remoteId!)
              .isFilter('deleted_at', null)
              .limit(1);
          if (remotePayments.isNotEmpty) {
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
              'Peserta ${participant.name} tidak jadi dihapus: masih ada '
              'pembayaran di server.',
            );
            continue;
          }
          await _softDelete('qurban_participants', participant.remoteId!);
        }
        await (_db.delete(
          _db.qurbanParticipants,
        )..where((r) => r.id.equals(participant.id))).go();
      } catch (e) {
        _report(errors, 'Gagal hapus peserta qurban ${participant.name}: $e');
      }
    }
    return errors;
  }

  Future<List<String>> _pullQurbanParticipants() async {
    final errors = <String>[];
    try {
      await _pullChanges(
        'qurban_participants',
        apply: (remote) async {
          final remoteId = remote['id'] as String;
          final local =
              await (_db.select(_db.qurbanParticipants)
                    ..where((t) => t.remoteId.equals(remoteId))
                    ..limit(1))
                  .getSingleOrNull();
          if (local != null && local.syncStatus != domain.SyncStatus.synced) {
            return true;
          }
          if (remote['deleted_at'] != null) {
            if (local == null) return true;
            // Only payments the server doesn't know about yet count. Synced
            // ones get their own tombstones in the payment pull that follows.
            final unsentPayments =
                await (_db.select(_db.qurbanPayments)
                      ..where((t) => t.participantId.equals(local.id))
                      ..where(
                        (t) => t.syncStatus.isIn([
                          domain.SyncStatus.pendingCreate.index,
                          domain.SyncStatus.pendingUpdate.index,
                        ]),
                      )
                      ..limit(1))
                    .get();
            if (unsentPayments.isEmpty) {
              await (_db.delete(
                _db.qurbanParticipants,
              )..where((r) => r.id.equals(local.id))).go();
            } else {
              // Deleted elsewhere while this device recorded money for them.
              // Payments must keep their owner, so revive the participant.
              await _supabase!
                  .from('qurban_participants')
                  .update({'deleted_at': null})
                  .eq('id', remoteId);
            }
            return true;
          }
          final updatedAt = _parseDate(remote['updated_at']);
          if (local != null && !_isNewer(local.updatedAt, updatedAt)) {
            return true;
          }
          final companion = QurbanParticipantsCompanion(
            remoteId: Value(remoteId),
            name: Value(remote['name'] ?? ''),
            phone: Value(remote['phone']),
            address: Value(remote['address']),
            notes: Value(remote['notes']),
            startMonth: Value(DateTime.parse(remote['start_month'])),
            monthlyAmount: Value((remote['monthly_amount'] as num).toDouble()),
            totalMonths: Value(remote['total_months'] ?? 10),
            syncStatus: const Value(domain.SyncStatus.synced),
            updatedAt: Value(updatedAt),
          );
          if (local == null) {
            await _db.into(_db.qurbanParticipants).insert(companion);
          } else {
            await (_db.update(
              _db.qurbanParticipants,
            )..where((r) => r.id.equals(local.id))).write(companion);
          }
          return true;
        },
      );
    } catch (e) {
      _report(errors, 'Gagal pull peserta qurban: $e');
    }
    return errors;
  }

  Future<List<String>> _pushQurbanPayments() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.qurbanPayments)..where(
              (t) => t.syncStatus.isNotValue(domain.SyncStatus.synced.index),
            ))
            .get();

    for (final payment in pending) {
      try {
        Future<void> write(QurbanPaymentsCompanion companion) => (_db.update(
          _db.qurbanPayments,
        )..where((r) => r.id.equals(payment.id))).write(companion);

        if (payment.syncStatus == domain.SyncStatus.pendingDelete) {
          if (payment.remoteId != null) {
            await _softDelete('qurban_payments', payment.remoteId!);
          }
          await (_db.delete(
            _db.qurbanPayments,
          )..where((r) => r.id.equals(payment.id))).go();
          continue;
        }

        final participant = await (_db.select(
          _db.qurbanParticipants,
        )..where((t) => t.id.equals(payment.participantId))).getSingleOrNull();
        if (participant?.remoteId == null) {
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
        if (transaction?.remoteId == null) {
          throw Exception(
            'Transaksi kas qurban untuk pembayaran ini belum tersinkron. '
            'Tunggu sync transaksi selesai.',
          );
        }

        final remoteId = payment.remoteId ?? const Uuid().v4();
        if (payment.remoteId == null) {
          await write(QurbanPaymentsCompanion(remoteId: Value(remoteId)));
        }
        final snapshot = payment.copyWith(remoteId: Value(remoteId));

        final response = await _supabase!
            .from('qurban_payments')
            .upsert({
              'id': remoteId,
              'participant_id': participant!.remoteId,
              'transaction_id': transaction!.remoteId,
              'amount': payment.amount,
              'payment_date': _iso(payment.paymentDate),
              'note': payment.note,
            })
            .select()
            .single();

        final outcome = await _settle(
          _db.select(_db.qurbanPayments)..where((r) => r.id.equals(payment.id)),
          snapshot,
          onUnchanged: () => write(
            QurbanPaymentsCompanion(
              syncStatus: const Value(domain.SyncStatus.synced),
              updatedAt: Value(_parseDate(response['updated_at'])),
            ),
          ),
          onChanged: (current) => write(
            QurbanPaymentsCompanion(
              syncStatus: Value(_stillPending(current.syncStatus)),
            ),
          ),
        );
        if (outcome == _Settle.gone) {
          await _softDelete('qurban_payments', remoteId);
        }
      } catch (e) {
        _report(errors, 'Gagal sync pembayaran qurban ${payment.id}: $e');
      }
    }
    return errors;
  }

  Future<List<String>> _pullQurbanPayments() async {
    final errors = <String>[];
    try {
      await _pullChanges(
        'qurban_payments',
        apply: (remote) => _db.transaction(() async {
          final remoteId = remote['id'] as String;
          final local =
              await (_db.select(_db.qurbanPayments)
                    ..where((t) => t.remoteId.equals(remoteId))
                    ..limit(1))
                  .getSingleOrNull();

          final transactionRemoteId = remote['transaction_id']?.toString();
          int? localTransactionId;
          if (transactionRemoteId != null) {
            final row =
                await (_db.select(_db.transactions)
                      ..where((t) => t.remoteId.equals(transactionRemoteId))
                      ..limit(1))
                    .getSingleOrNull();
            localTransactionId = row?.id;
          }

          // Repair a link an earlier sync couldn't resolve (the payment was
          // pulled while its cash transaction hadn't landed locally yet). A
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

          if (local != null && local.syncStatus != domain.SyncStatus.synced) {
            return true;
          }
          if (remote['deleted_at'] != null) {
            if (local != null) {
              await (_db.delete(
                _db.qurbanPayments,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }

          final participantRemoteId = remote['participant_id']?.toString();
          if (participantRemoteId == null) return true;
          final participant =
              await (_db.select(_db.qurbanParticipants)
                    ..where((t) => t.remoteId.equals(participantRemoteId))
                    ..limit(1))
                  .getSingleOrNull();
          if (participant == null) return false;

          final updatedAt = _parseDate(remote['updated_at']);
          if (local != null && !_isNewer(local.updatedAt, updatedAt)) {
            return true;
          }
          final companion = QurbanPaymentsCompanion(
            remoteId: Value(remoteId),
            participantId: Value(participant.id),
            // Value.absent(), not Value(null): if the linked transaction simply
            // isn't on this device yet, keep whatever link we already have.
            transactionId: localTransactionId != null
                ? Value(localTransactionId)
                : const Value.absent(),
            amount: Value((remote['amount'] as num).toDouble()),
            paymentDate: Value(DateTime.parse(remote['payment_date'])),
            note: Value(remote['note']),
            syncStatus: const Value(domain.SyncStatus.synced),
            updatedAt: Value(updatedAt),
          );
          if (local == null) {
            await _db.into(_db.qurbanPayments).insert(companion);
          } else {
            await (_db.update(
              _db.qurbanPayments,
            )..where((r) => r.id.equals(local.id))).write(companion);
          }
          return true;
        }),
      );
    } catch (e) {
      _report(errors, 'Gagal pull pembayaran qurban: $e');
    }
    return errors;
  }

  // --- Activities Sync ---

  Future<List<String>> _pushActivities() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.activities)..where(
              (t) => t.syncStatus.isNotValue(domain.SyncStatus.synced.index),
            ))
            .get();

    final toUpsert = <ActivityEntity>[];
    for (final a in pending) {
      if (a.syncStatus == domain.SyncStatus.pendingDelete) continue;
      var snapshot = a;
      if (a.remoteId == null) {
        final remoteId = const Uuid().v4();
        await (_db.update(_db.activities)..where((r) => r.id.equals(a.id)))
            .write(ActivitiesCompanion(remoteId: Value(remoteId)));
        snapshot = a.copyWith(remoteId: Value(remoteId));
      }
      toUpsert.add(snapshot);
    }

    Future<void> push(List<ActivityEntity> chunk) async {
      final response = await _supabase!
          .from('activities')
          .upsert(
            chunk
                .map(
                  (a) => {
                    'id': a.remoteId,
                    'title': a.title,
                    'description': a.description,
                    'type': a.type,
                    'activity_date': _iso(a.date),
                    'pic_name': a.picName,
                  },
                )
                .toList(),
          )
          .select();
      final updatedAtById = {
        for (final row in response) row['id'] as String: row['updated_at'],
      };
      for (final snapshot in chunk) {
        Future<void> write(ActivitiesCompanion companion) => (_db.update(
          _db.activities,
        )..where((r) => r.id.equals(snapshot.id))).write(companion);
        final outcome = await _settle(
          _db.select(_db.activities)..where((r) => r.id.equals(snapshot.id)),
          snapshot,
          onUnchanged: () => write(
            ActivitiesCompanion(
              syncStatus: const Value(domain.SyncStatus.synced),
              updatedAt: Value(_parseDate(updatedAtById[snapshot.remoteId])),
            ),
          ),
          onChanged: (current) => write(
            ActivitiesCompanion(
              syncStatus: Value(_stillPending(current.syncStatus)),
            ),
          ),
        );
        if (outcome == _Settle.gone) {
          await _softDelete('activities', snapshot.remoteId!);
        }
      }
    }

    await _inChunks(
      toUpsert,
      push,
      (a, e) => _report(errors, 'Gagal sync kegiatan ${a.title}: $e'),
    );

    for (final a in pending) {
      if (a.syncStatus != domain.SyncStatus.pendingDelete) continue;
      try {
        if (a.remoteId != null) await _softDelete('activities', a.remoteId!);
        await (_db.delete(
          _db.activities,
        )..where((r) => r.id.equals(a.id))).go();
      } catch (e) {
        _report(errors, 'Gagal hapus kegiatan ${a.title}: $e');
      }
    }

    return errors;
  }

  Future<List<String>> _pullActivities() async {
    final errors = <String>[];
    try {
      await _pullChanges(
        'activities',
        apply: (remote) => _db.transaction(() async {
          final remoteId = remote['id'] as String;
          final local =
              await (_db.select(_db.activities)
                    ..where((t) => t.remoteId.equals(remoteId))
                    ..limit(1))
                  .getSingleOrNull();
          if (local != null && local.syncStatus != domain.SyncStatus.synced) {
            return true;
          }
          if (remote['deleted_at'] != null) {
            if (local != null) {
              await (_db.delete(
                _db.activities,
              )..where((r) => r.id.equals(local.id))).go();
            }
            return true;
          }
          final updatedAt = _parseDate(remote['updated_at']);
          if (local != null && !_isNewer(local.updatedAt, updatedAt)) {
            return true;
          }
          final companion = ActivitiesCompanion(
            remoteId: Value(remoteId),
            title: Value(remote['title']),
            description: Value(remote['description']),
            type: Value(remote['type']),
            date: Value(DateTime.parse(remote['activity_date'])),
            picName: Value(remote['pic_name']),
            syncStatus: const Value(domain.SyncStatus.synced),
            updatedAt: Value(updatedAt),
          );
          if (local == null) {
            await _db.into(_db.activities).insert(companion);
          } else {
            await (_db.update(
              _db.activities,
            )..where((r) => r.id.equals(local.id))).write(companion);
          }
          return true;
        }),
      );
    } catch (e) {
      _report(errors, 'Gagal pull kegiatan: $e');
    }
    return errors;
  }

  // --- Mosque Profile Sync ---

  Future<List<String>> _pushMosqueProfile() async {
    final errors = <String>[];
    final pending =
        await (_db.select(_db.mosqueProfiles)..where(
              (t) => t.syncStatus.isNotValue(domain.SyncStatus.synced.index),
            ))
            .get();

    for (final profile in pending) {
      try {
        String? logoUrl;
        // A logo failure must never block unrelated name/address edits.
        var logoUploadFailed = false;
        final logoPath = profile.logoPath;
        if (logoPath != null) {
          if (logoPath.startsWith('http')) {
            logoUrl = logoPath;
          } else {
            try {
              logoUrl = await _uploadFile(logoPath, 'logos');
              if (logoUrl == null) logoUploadFailed = true;
            } catch (e) {
              debugPrint('Gagal upload logo masjid: $e');
              logoUploadFailed = true;
            }
          }
        }

        final data = {
          'name': profile.name,
          'address': profile.address,
          // Omitted (not null) when we have nothing to say about the logo, so
          // a device without a local logo can't wipe the server's one.
          'logo_url': ?logoUrl,
        };

        // Nothing in the schema limits mosque_profiles to one row, so adopt the
        // existing remote row instead of inserting a second mosque.
        var remoteId = profile.remoteId;
        if (remoteId == null) {
          final existing = await _supabase!
              .from('mosque_profiles')
              .select('id')
              .order('created_at', ascending: true)
              .limit(1)
              .maybeSingle();
          remoteId = existing?['id'] as String?;
        }

        final Map<String, dynamic> response = remoteId != null
            ? await _supabase!
                  .from('mosque_profiles')
                  .update(data)
                  .eq('id', remoteId)
                  .select()
                  .single()
            : await _supabase!
                  .from('mosque_profiles')
                  .insert(data)
                  .select()
                  .single();

        Future<void> write(MosqueProfilesCompanion companion) => (_db.update(
          _db.mosqueProfiles,
        )..where((r) => r.id.equals(profile.id))).write(companion);

        await _settle(
          _db.select(_db.mosqueProfiles)..where((r) => r.id.equals(profile.id)),
          profile,
          // logoPath intentionally keeps the local file when there is one: it
          // still renders offline, and a pull replaces it with the URL.
          onUnchanged: () => write(
            MosqueProfilesCompanion(
              remoteId: Value(response['id']),
              syncStatus: Value(
                logoUploadFailed
                    ? domain.SyncStatus.pendingUpdate
                    : domain.SyncStatus.synced,
              ),
              logoPath: (!logoUploadFailed && logoUrl != null)
                  ? Value(logoUrl)
                  : const Value.absent(),
              updatedAt: Value(_parseDate(response['updated_at'])),
            ),
          ),
          onChanged: (current) => write(
            MosqueProfilesCompanion(
              remoteId: Value(response['id']),
              syncStatus: Value(_stillPending(current.syncStatus)),
            ),
          ),
        );

        if (logoUploadFailed) {
          errors.add(
            'Gagal upload logo masjid (nama/alamat tetap tersinkron, logo akan dicoba lagi)',
          );
        }
      } catch (e) {
        _report(errors, 'Gagal sync profil: $e');
      }
    }
    return errors;
  }

  Future<List<String>> _pullMosqueProfile() async {
    final errors = <String>[];
    try {
      // Oldest row wins, consistently, on every device.
      final response = await _supabase!
          .from('mosque_profiles')
          .select()
          .order('created_at', ascending: true)
          .limit(1)
          .maybeSingle();
      if (response == null) return errors;

      await _db.transaction(() async {
        final local =
            await (_db.select(_db.mosqueProfiles)
                  ..orderBy([(t) => OrderingTerm.asc(t.id)])
                  ..limit(1))
                .getSingleOrNull();
        if (local != null && local.syncStatus != domain.SyncStatus.synced) {
          return;
        }
        final updatedAt = _parseDate(response['updated_at']);
        if (local != null && !_isNewer(local.updatedAt, updatedAt)) return;
        final companion = MosqueProfilesCompanion(
          remoteId: Value(response['id'] as String),
          name: Value(response['name']),
          address: Value(response['address']),
          logoPath: Value(response['logo_url']),
          syncStatus: const Value(domain.SyncStatus.synced),
          updatedAt: Value(updatedAt),
        );
        if (local == null) {
          await _db.into(_db.mosqueProfiles).insert(companion);
        } else {
          await (_db.update(
            _db.mosqueProfiles,
          )..where((r) => r.id.equals(local.id))).write(companion);
        }
      });
    } catch (e) {
      _report(errors, 'Gagal pull profil: $e');
    }
    return errors;
  }

  // --- Users Sync ---

  Future<List<UserEntity>> _usersWithStatus(domain.SyncStatus status) =>
      (_db.select(
        _db.users,
      )..where((t) => t.syncStatus.equals(status.index))).get();

  Future<void> _writeUser(int id, UsersCompanion companion) =>
      (_db.update(_db.users)..where((r) => r.id.equals(id))).write(companion);

  /// Links a "pending create" row to an account that already exists on the
  /// server (an earlier create whose response was lost, or a row an older build
  /// wrongly queued at login). Returns false if there is no such account.
  Future<bool> _adoptServerUser(UserEntity user) async {
    Map<String, dynamic>? match;
    final remoteId = user.remoteId;
    if (remoteId != null) {
      match = await _supabase!
          .from('profiles')
          .select('id')
          .eq('id', remoteId)
          .maybeSingle();
    }
    match ??= await _supabase!
        .from('profiles')
        .select('id')
        .eq('email', user.email.toLowerCase())
        .limit(1)
        .maybeSingle();
    if (match == null) return false;

    final adoptedId = match['id'] as String;
    await _writeUser(
      user.id,
      UsersCompanion(
        remoteId: Value(adoptedId),
        syncStatus: const Value(domain.SyncStatus.synced),
        updatedAt: const Value(null),
      ),
    );
    await _authLocalDatasource?.updateUserId(user.email, adoptedId);
    if (remoteId != null) {
      await _authLocalDatasource?.deletePendingUserPassword(remoteId);
    }
    return true;
  }

  Future<List<String>> _pushUsers() async {
    final errors = <String>[];
    final client = _supabase!;
    final credentials = _authLocalDatasource;

    for (final user in await _usersWithStatus(
      domain.SyncStatus.pendingCreate,
    )) {
      try {
        final tempUserId = user.remoteId;
        final password = tempUserId == null
            ? null
            : await credentials?.getPendingUserPassword(tempUserId);

        if (password == null) {
          if (await _adoptServerUser(user)) continue;
          throw Exception(
            'Password awal tidak tersimpan di perangkat ini. Hapus lalu buat '
            'ulang pengguna tersebut.',
          );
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
          final message = result.message ?? 'Admin user create failed';
          if (message.toLowerCase().contains('already') &&
              await _adoptServerUser(user)) {
            continue;
          }
          throw Exception(message);
        }

        await _writeUser(
          user.id,
          UsersCompanion(
            remoteId: Value(result.userId),
            syncStatus: const Value(domain.SyncStatus.synced),
            updatedAt: Value(_parseDate(result.updatedAt)),
          ),
        );
        await credentials?.updateUserId(user.email, result.userId!);
        await credentials?.deletePendingUserPassword(tempUserId!);
      } catch (e) {
        _report(errors, 'Gagal create user ${user.fullName}: $e');
      }
    }

    for (final user in await _usersWithStatus(
      domain.SyncStatus.pendingUpdate,
    )) {
      final remoteId = user.remoteId;
      if (remoteId == null) continue;
      try {
        final pendingPassword = await credentials?.getPendingUserPassword(
          remoteId,
        );

        // Self-edit replay. The admin-users Edge Function requires an admin
        // caller, so a non-admin editing their OWN profile can't go through it.
        // RLS lets a user update their own profiles row (non-role columns).
        if (remoteId == client.auth.currentUser?.id) {
          if (pendingPassword != null) {
            await client.auth.updateUser(
              UserAttributes(password: pendingPassword),
            );
          }
          final response = await client
              .from('profiles')
              .update({'full_name': user.fullName, 'username': user.username})
              .eq('id', remoteId)
              .select('updated_at')
              .single();
          await _writeUser(
            user.id,
            UsersCompanion(
              syncStatus: const Value(domain.SyncStatus.synced),
              updatedAt: Value(_parseDate(response['updated_at'])),
            ),
          );
        } else {
          final result = await _adminUserService.updateUser(
            userId: remoteId,
            email: user.email,
            fullName: user.fullName ?? '',
            username: user.username,
            role: user.role,
            password: pendingPassword,
          );

          if (result.isBackendUnavailable) {
            debugPrint(_adminUserDeferredMessage('update', user.fullName));
            continue;
          }
          if (!result.isSuccess) {
            throw Exception(result.message ?? 'Admin user update failed');
          }
          await _writeUser(
            user.id,
            UsersCompanion(
              syncStatus: const Value(domain.SyncStatus.synced),
              updatedAt: Value(_parseDate(result.updatedAt)),
            ),
          );
        }
        if (pendingPassword != null) {
          await credentials?.deletePendingUserPassword(remoteId);
        }
      } catch (e) {
        _report(errors, 'Gagal update user ${user.fullName}: $e');
      }
    }

    for (final user in await _usersWithStatus(
      domain.SyncStatus.pendingDelete,
    )) {
      try {
        if (user.remoteId != null) {
          final result = await _adminUserService.deleteUser(user.remoteId!);
          if (result.isBackendUnavailable) {
            debugPrint(_adminUserDeferredMessage('delete', user.fullName));
            continue;
          }
          if (!result.isSuccess) {
            throw Exception(result.message ?? 'Admin user delete failed');
          }
          await credentials?.deletePendingUserPassword(user.remoteId!);
        }
        await (_db.delete(_db.users)..where((r) => r.id.equals(user.id))).go();
        await credentials?.deleteUserCredentials(
          email: user.email,
          username: user.username,
        );
      } catch (e) {
        _report(errors, 'Gagal delete user ${user.fullName}: $e');
      }
    }
    return errors;
  }

  String _adminUserDeferredMessage(String action, String? name) {
    final userName = (name == null || name.trim().isEmpty)
        ? 'pengguna'
        : name.trim();
    return 'Sync user $action untuk $userName ditunda: Edge Function admin-users belum tersedia';
  }

  // The user table is tiny and server-side deletes are hard deletes, so this is
  // a full mirror: it is the only way a removed account disappears (together
  // with its offline login) from other devices.
  Future<List<String>> _pullUsers() async {
    final errors = <String>[];
    try {
      final remoteUsers = <Map<String, dynamic>>[];
      for (var from = 0; ; from += _pageSize) {
        final page = await _supabase!
            .from('profiles')
            .select()
            .order('id', ascending: true)
            .range(from, from + _pageSize - 1);
        remoteUsers.addAll(page);
        if (page.length < _pageSize) break;
      }

      for (final remote in remoteUsers) {
        final remoteId = remote['id'] as String;
        await _db.transaction(() async {
          final local =
              await (_db.select(_db.users)
                    ..where((t) => t.remoteId.equals(remoteId))
                    ..limit(1))
                  .getSingleOrNull();
          if (local != null && local.syncStatus != domain.SyncStatus.synced) {
            return;
          }
          final companion = UsersCompanion(
            remoteId: Value(remoteId),
            email: Value(remote['email'] ?? ''),
            username: Value(remote['username']),
            fullName: Value(remote['full_name']),
            role: Value(remote['role'] ?? 'viewer'),
            syncStatus: const Value(domain.SyncStatus.synced),
            updatedAt: Value(_parseDate(remote['updated_at'])),
          );
          if (local == null) {
            await _db
                .into(_db.users)
                .insert(
                  companion.copyWith(
                    createdAt: Value(
                      _parseDate(remote['created_at']) ?? DateTime.now(),
                    ),
                  ),
                );
          } else {
            await (_db.update(
              _db.users,
            )..where((t) => t.id.equals(local.id))).write(companion);
          }
        });
      }

      final remoteIds = {for (final r in remoteUsers) r['id'] as String};
      // Only trust the list for removals if it is demonstrably complete enough
      // to contain the account asking for it.
      if (!remoteIds.contains(_supabase.auth.currentUser?.id)) return errors;
      final remoteEmails = {
        for (final r in remoteUsers)
          (r['email'] ?? '').toString().toLowerCase(),
      };
      for (final local in await _usersWithStatus(domain.SyncStatus.synced)) {
        if (local.remoteId == null || remoteIds.contains(local.remoteId)) {
          continue;
        }
        await (_db.delete(_db.users)..where((t) => t.id.equals(local.id))).go();
        if (!remoteEmails.contains(local.email.toLowerCase())) {
          await _authLocalDatasource?.deleteUserCredentials(
            email: local.email,
            username: local.username,
          );
        }
      }
    } catch (e) {
      _report(errors, 'Gagal pull users: $e');
    }
    return errors;
  }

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
        // Persist the remote id BEFORE the insert so a retry after a lost
        // response collides on it instead of duplicating the log.
        final remoteId = log.remoteId ?? const Uuid().v4();
        if (log.remoteId == null) {
          await (_db.update(_db.auditLogs)..where((r) => r.id.equals(log.id)))
              .write(AuditLogsCompanion(remoteId: Value(remoteId)));
        }

        // A plain insert on purpose. audit_logs is readable by admin/ketua
        // only, and any ON CONFLICT clause makes Postgres demand read access
        // too -- which would strand every other role's logs forever.
        // created_by is deliberately NOT sent: the server stamps it from
        // auth.uid() (unforgeable), which is the column auditors can trust.
        try {
          await _supabase!.from('audit_logs').insert({
            'id': remoteId,
            'user_id': log.userId,
            'action': log.action,
            'table_name': log.targetTable,
            'record_id': log.recordId,
            'description': log.description,
            'created_at': _iso(log.createdAt),
          });
        } on PostgrestException catch (e) {
          if (e.code != '23505') rethrow; // 23505: already uploaded
        }

        await (_db.update(
          _db.auditLogs,
        )..where((r) => r.id.equals(log.id))).write(
          const AuditLogsCompanion(syncStatus: Value(domain.SyncStatus.synced)),
        );
      } catch (e) {
        _report(errors, 'Gagal sync audit log ${log.id}: $e');
      }
    }
    return errors;
  }

  Future<bool> _applyAuditLog(Map<String, dynamic> remote) {
    return _db.transaction(() async {
      final remoteId = remote['id'] as String;
      final local =
          await (_db.select(_db.auditLogs)
                ..where((t) => t.remoteId.equals(remoteId))
                ..limit(1))
              .getSingleOrNull();
      if (local != null) return true;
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
              syncStatus: const Value(domain.SyncStatus.synced),
            ),
          );
      return true;
    });
  }

  Future<List<String>> _pullAuditLogs() async {
    final errors = <String>[];
    try {
      try {
        // received_at is when the SERVER got the row. created_at is when the
        // action happened, so an entry uploaded days late would sit behind the
        // watermark and never be downloaded.
        await _pullChanges(
          'audit_logs',
          cursorColumn: 'received_at',
          apply: _applyAuditLog,
        );
      } on PostgrestException catch (e) {
        if (e.code != '42703') rethrow; // column missing: migration not applied
        await _pullChanges(
          'audit_logs',
          cursorColumn: 'created_at',
          apply: _applyAuditLog,
        );
      }
    } catch (e) {
      _report(errors, 'Gagal pull audit logs: $e');
    }
    return errors;
  }

  // --- Storage ---

  Future<String?> _uploadFile(String path, String bucket) async {
    final supabase = _supabase;
    if (supabase == null) return null;

    final userId = supabase.auth.currentUser?.id;
    if (userId == null) {
      debugPrint('Error: Cannot upload file without authenticated user');
      return null;
    }

    // The local filename already carries a timestamp, so retries overwrite the
    // same object instead of piling up duplicates.
    final sanitizedFileName = p
        .basename(path)
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final fileName = '$userId/$sanitizedFileName';

    try {
      if (kIsWeb) {
        // Only blob/data URLs are readable from a web context.
        if (!path.startsWith('blob:') && !path.startsWith('data:')) {
          debugPrint(
            'Warning: Cannot upload local file from web context: $path',
          );
          return null;
        }
        final data = await NetworkAssetBundle(Uri.parse(path)).load(path);
        await supabase.storage
            .from(bucket)
            .uploadBinary(
              fileName,
              data.buffer.asUint8List(),
              fileOptions: const FileOptions(upsert: true),
            );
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
      }
      return supabase.storage.from(bucket).getPublicUrl(fileName);
    } catch (e) {
      debugPrint('Error uploading file ($path) to bucket ($bucket): $e');
      rethrow;
    }
  }
}

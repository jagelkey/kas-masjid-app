import 'package:drift/drift.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain_status;
import 'package:masjid_app/domain/entities/user.dart' as domain;
import 'package:masjid_app/domain/repositories/user_repository.dart';

import 'package:masjid_app/domain/repositories/audit_log_repository.dart';

@LazySingleton(as: UserRepository)
class UserRepositoryImpl implements UserRepository {
  final AppDatabase _db;
  final AuditLogRepository _auditLogRepository;

  UserRepositoryImpl(this._db, this._auditLogRepository);

  @override
  Stream<List<domain.UserEntity>> watchUsers() {
    return (_db.select(_db.users)..where(
          (t) => t.syncStatus.isNotValue(
            domain_status.SyncStatus.pendingDelete.index,
          ),
        ))
        .watch()
        .map((rows) => rows.map((row) => _mapToDomain(row)).toList());
  }

  @override
  Future<List<domain.UserEntity>> getUsers() async {
    final rows =
        await (_db.select(_db.users)..where(
              (t) => t.syncStatus.isNotValue(
                domain_status.SyncStatus.pendingDelete.index,
              ),
            ))
            .get();
    return rows.map((row) => _mapToDomain(row)).toList();
  }

  @override
  Future<void> addUser(domain.UserEntity user) async {
    // Wrapped in a transaction so the audit trail entry can never be lost
    // (or the write silently un-recorded) if the app is killed between the
    // two statements.
    await _db.transaction(() async {
      await _db
          .into(_db.users)
          .insert(
            UsersCompanion(
              remoteId: Value(user.remoteId),
              email: Value(user.email),
              username: Value(user.username),
              fullName: Value(user.fullName),
              role: Value(user.role),
              // Respect the caller's status: a user the server already has
              // (online admin creation, registration, login) must be stored
              // as synced, otherwise the sync engine would try to create it
              // a second time. Only offline-created users are pendingCreate.
              syncStatus: Value(_syncStatusFromIndex(user.syncStatus)),
            ),
          );

      await _auditLogRepository.logActivity(
        action: 'CREATE',
        targetTable: 'users',
        recordId: user.remoteId,
        description: 'User: ${user.fullName} (${user.role})',
      );
    });
  }

  @override
  Future<void> updateUser(domain.UserEntity user) async {
    if (user.id == null) return;

    // Check existing sync status to preserve unsynced state.
    final existing = await (_db.select(
      _db.users,
    )..where((t) => t.id.equals(user.id!))).getSingleOrNull();
    if (existing == null) return;

    // A caller that explicitly reports `synced` has just confirmed the row
    // against the server (login refresh, online profile edit, a pending user
    // promoted via the admin-users function), so store it as synced.
    // Otherwise preserve pendingCreate: a new user that hasn't been synced yet
    // should remain pendingCreate even after an edit -- otherwise the update
    // would mark it as synced locally without ever pushing to the server.
    final domain_status.SyncStatus newSyncStatus;
    if (user.syncStatus == domain_status.SyncStatus.synced.index) {
      newSyncStatus = domain_status.SyncStatus.synced;
    } else if (existing.syncStatus == domain_status.SyncStatus.pendingCreate) {
      newSyncStatus = domain_status.SyncStatus.pendingCreate;
    } else {
      newSyncStatus = domain_status.SyncStatus.pendingUpdate;
    }

    // An edit builds on the version the caller was looking at, even when a sync
    // has refreshed the row since. A row already pending keeps its own.
    final takeVersion =
        user.serverVersion != null &&
        (newSyncStatus == domain_status.SyncStatus.synced ||
            existing.syncStatus == domain_status.SyncStatus.synced);

    await _db.transaction(() async {
      await (_db.update(_db.users)..where((t) => t.id.equals(user.id!))).write(
        UsersCompanion(
          // Keep the server id in step: legacy rows matched on login and
          // pending users promoted to the server get their real auth id here.
          // Never clear an existing remoteId with null.
          remoteId: user.remoteId != null
              ? Value(user.remoteId)
              : const Value.absent(),
          email: Value(user.email),
          fullName: Value(user.fullName),
          username: Value(user.username),
          role: Value(user.role),
          syncStatus: Value(newSyncStatus),
          serverVersion: takeVersion
              ? Value(user.serverVersion)
              : const Value.absent(),
          // A synced row never carries this device's clock. Null = "server
          // time unknown"; the next pull brings the server's.
          updatedAt: newSyncStatus == domain_status.SyncStatus.synced
              ? const Value(null)
              : Value(DateTime.now()),
        ),
      );

      await _auditLogRepository.logActivity(
        action: 'UPDATE',
        targetTable: 'users',
        // Server (auth) id, the same on every device; see
        // TransactionRepositoryImpl for the record-id convention.
        recordId: user.remoteId ?? existing.remoteId ?? 'local:${user.id}',
        description: 'Updated User: ${user.fullName}',
      );
    });
  }

  @override
  Future<void> deleteUser(int id) async {
    final user = await (_db.select(
      _db.users,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (user == null) return;

    // Audit logs are NOT a reason to refuse: every action writes one, so the
    // old check made any user who had ever done anything undeletable. The
    // log keeps the user id as plain text and stays readable afterwards.
    // picName is a free-text copy of the user's name, not a real foreign
    // key, so this match is inherently best-effort. Guard against the
    // specific bug where a null fullName silently matched against an
    // empty-string picName -- which never matches a NULL picName column in
    // SQL, so the check always passed vacuously for any user with no
    // stored full name, without anyone intending that as a valid outcome.
    final trimmedFullName = user.fullName?.trim();
    final relatedActivities =
        (trimmedFullName == null || trimmedFullName.isEmpty)
        ? const <ActivityEntity>[]
        : await (_db.select(
            _db.activities,
          )..where((t) => t.picName.equals(trimmedFullName))).get();

    if (relatedActivities.isNotEmpty) {
      throw Exception(
        'Tidak dapat menghapus user karena masih menjadi PIC kegiatan. '
        'Ganti PIC kegiatan tersebut terlebih dahulu.',
      );
    }

    // Wrapped in a transaction so the audit trail entry can never be lost
    // (or the delete silently un-recorded) if the app is killed between the
    // two statements.
    await _db.transaction(() async {
      if (user.remoteId != null) {
        await (_db.update(_db.users)..where((t) => t.id.equals(id))).write(
          UsersCompanion(
            syncStatus: Value(domain_status.SyncStatus.pendingDelete),
            updatedAt: Value(DateTime.now()),
            // A conflict about an edit is moot now.
            syncError: const Value(null),
            syncErrorRevision: const Value(null),
          ),
        );
      } else {
        await (_db.delete(_db.users)..where((t) => t.id.equals(id))).go();
      }

      await _auditLogRepository.logActivity(
        action: 'DELETE',
        targetTable: 'users',
        recordId: user.remoteId ?? 'local:$id',
        description: 'Deleted User: ${user.fullName}',
      );
    });
  }

  @override
  Future<domain.UserEntity?> getUserByRemoteId(String remoteId) async {
    final row = await (_db.select(
      _db.users,
    )..where((t) => t.remoteId.equals(remoteId))).getSingleOrNull();
    if (row == null) return null;
    return _mapToDomain(row);
  }

  @override
  Future<domain.UserEntity?> getUserByUsername(String username) async {
    final normalized = username.toLowerCase();
    final row = await (_db.select(
      _db.users,
    )..where((t) => t.username.equals(normalized))).getSingleOrNull();
    if (row == null) return null;
    return _mapToDomain(row);
  }

  @override
  Future<domain.UserEntity?> getUserByEmail(String email) async {
    final normalized = email.toLowerCase();
    final row = await (_db.select(
      _db.users,
    )..where((t) => t.email.equals(normalized))).getSingleOrNull();
    if (row == null) return null;
    return _mapToDomain(row);
  }

  @override
  Future<domain.UserEntity?> getUserById(int id) async {
    final row = await (_db.select(
      _db.users,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    return _mapToDomain(row);
  }

  domain_status.SyncStatus _syncStatusFromIndex(int index) {
    if (index < 0 || index >= domain_status.SyncStatus.values.length) {
      return domain_status.SyncStatus.pendingCreate;
    }
    return domain_status.SyncStatus.values[index];
  }

  domain.UserEntity _mapToDomain(UserEntity row) {
    return domain.UserEntity(
      id: row.id,
      remoteId: row.remoteId,
      email: row.email,
      username: row.username,
      fullName: row.fullName,
      role: row.role,
      syncStatus: row.syncStatus.index,
      serverVersion: row.serverVersion,
    );
  }
}

import 'package:drift/drift.dart';
import 'package:get_it/get_it.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/data/datasources/local/auth_local_datasource.dart';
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
              syncStatus: Value(
                domain_status.SyncStatus.values[user.syncStatus],
              ),
            ),
          );

      await _auditLogRepository.logActivity(
        action: 'CREATE',
        targetTable: 'users',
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

    // `synced` means the server already accepted this exact change. Otherwise a
    // user that was never uploaded stays pendingCreate -- flipping it to
    // pendingUpdate would mean it is never created on the server.
    final domain_status.SyncStatus newSyncStatus;
    if (user.syncStatus == domain_status.SyncStatus.synced.index) {
      newSyncStatus = domain_status.SyncStatus.synced;
    } else if (existing.syncStatus ==
        domain_status.SyncStatus.pendingCreate) {
      newSyncStatus = domain_status.SyncStatus.pendingCreate;
    } else {
      newSyncStatus = domain_status.SyncStatus.pendingUpdate;
    }

    await _db.transaction(() async {
      await (_db.update(_db.users)..where((t) => t.id.equals(user.id!))).write(
        UsersCompanion(
          remoteId: user.remoteId == null
              ? const Value.absent()
              : Value(user.remoteId),
          email: Value(user.email),
          fullName: Value(user.fullName),
          username: Value(user.username),
          role: Value(user.role),
          syncStatus: Value(newSyncStatus),
          updatedAt: Value(DateTime.now()),
        ),
      );

      await _auditLogRepository.logActivity(
        action: 'UPDATE',
        targetTable: 'users',
        recordId: user.id.toString(),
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

    // Validate relations before deleting.
    // Audit logs are an append-only historical trail and must not block account deletion.
    // Active activities where this user is the PIC do block deletion to preserve operational integrity.
    final trimmedFullName = user.fullName?.trim();
    final relatedActivities = (trimmedFullName == null || trimmedFullName.isEmpty)
        ? const <ActivityEntity>[]
        : await (_db.select(_db.activities)
              ..where(
                (t) =>
                    t.picName.equals(trimmedFullName) &
                    t.syncStatus.isNotValue(
                      domain_status.SyncStatus.pendingDelete.index,
                    ),
              ))
            .get();

    if (relatedActivities.isNotEmpty) {
      throw Exception(
        'Tidak dapat menghapus user karena masih ditugaskan sebagai PIC pada kegiatan aktif.',
      );
    }

    // An account that never reached the server has nothing to delete there.
    final localOnly =
        user.remoteId == null ||
        user.syncStatus == domain_status.SyncStatus.pendingCreate;

    // Wrapped in a transaction so the audit trail entry can never be lost
    // (or the delete silently un-recorded) if the app is killed between the
    // two statements.
    await _db.transaction(() async {
      if (localOnly) {
        await (_db.delete(_db.users)..where((t) => t.id.equals(id))).go();
      } else {
        await (_db.update(_db.users)..where((t) => t.id.equals(id))).write(
          UsersCompanion(
            syncStatus: Value(domain_status.SyncStatus.pendingDelete),
            updatedAt: Value(DateTime.now()),
          ),
        );
      }

      await _auditLogRepository.logActivity(
        action: 'DELETE',
        targetTable: 'users',
        recordId: id.toString(),
        description: 'Deleted User: ${user.fullName}',
      );
    });

    // Revoke the offline login on this device right away, not at the next sync.
    if (GetIt.I.isRegistered<AuthLocalDatasource>()) {
      final credentials = GetIt.I<AuthLocalDatasource>();
      await credentials.deleteUserCredentials(
        email: user.email,
        username: user.username,
      );
      if (localOnly && user.remoteId != null) {
        await credentials.deletePendingUserPassword(user.remoteId!);
      }
    }
  }

  @override
  Future<void> cacheRemoteUser(domain.UserEntity user) async {
    await _db.transaction(() async {
      final username = user.username?.trim().toLowerCase();
      var existing = user.remoteId == null
          ? null
          : await _firstWhere((t) => t.remoteId.equals(user.remoteId!));
      existing ??= await _firstWhere(
        (t) => t.email.lower().equals(user.email.toLowerCase()),
      );
      if (existing == null && username != null && username.isNotEmpty) {
        existing = await _firstWhere(
          (t) => t.username.lower().equals(username),
        );
      }

      if (existing == null) {
        await _db
            .into(_db.users)
            .insert(
              UsersCompanion(
                remoteId: Value(user.remoteId),
                email: Value(user.email),
                username: Value(user.username),
                fullName: Value(user.fullName),
                role: Value(user.role),
                syncStatus: const Value(domain_status.SyncStatus.synced),
              ),
            );
        return;
      }

      if (existing.syncStatus == domain_status.SyncStatus.pendingDelete) return;

      // An offline edit that hasn't been uploaded keeps its fields; only the
      // server-owned id and role are refreshed.
      final keepLocalEdit =
          existing.syncStatus == domain_status.SyncStatus.pendingUpdate;
      final id = existing.id;
      await (_db.update(_db.users)..where((t) => t.id.equals(id))).write(
        UsersCompanion(
          remoteId: Value(user.remoteId),
          role: Value(user.role),
          email: keepLocalEdit ? const Value.absent() : Value(user.email),
          username: keepLocalEdit || user.username == null
              ? const Value.absent()
              : Value(user.username),
          fullName: keepLocalEdit || user.fullName == null
              ? const Value.absent()
              : Value(user.fullName),
          syncStatus: keepLocalEdit
              ? const Value.absent()
              : const Value(domain_status.SyncStatus.synced),
        ),
      );
    });
  }

  Future<UserEntity?> _firstWhere(
    Expression<bool> Function($UsersTable t) filter,
  ) {
    return (_db.select(_db.users)
          ..where(filter)
          ..limit(1))
        .getSingleOrNull();
  }

  @override
  Future<domain.UserEntity?> getUserByRemoteId(String remoteId) async {
    final row = await _firstWhere((t) => t.remoteId.equals(remoteId));
    if (row == null) return null;
    return _mapToDomain(row);
  }

  @override
  Future<domain.UserEntity?> getUserByUsername(String username) async {
    final normalized = username.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    final row = await _firstWhere(
      (t) => t.username.lower().equals(normalized),
    );
    if (row == null) return null;
    return _mapToDomain(row);
  }

  @override
  Future<domain.UserEntity?> getUserByEmail(String email) async {
    final normalized = email.trim().toLowerCase();
    final row = await _firstWhere((t) => t.email.lower().equals(normalized));
    if (row == null) return null;
    return _mapToDomain(row);
  }

  @override
  Future<domain.UserEntity?> getUserById(int id) async {
    final row = await _firstWhere((t) => t.id.equals(id));
    if (row == null) return null;
    return _mapToDomain(row);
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
    );
  }
}

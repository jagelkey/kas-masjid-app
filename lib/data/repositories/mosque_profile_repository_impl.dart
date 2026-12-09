import 'package:drift/drift.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart' as domain;
import 'package:masjid_app/domain/entities/transaction.dart' as domain_status;
import 'package:masjid_app/domain/repositories/mosque_profile_repository.dart';

import 'package:masjid_app/domain/repositories/audit_log_repository.dart';

@LazySingleton(as: MosqueProfileRepository)
class MosqueProfileRepositoryImpl implements MosqueProfileRepository {
  final AppDatabase _db;
  final AuditLogRepository _auditLogRepository;

  MosqueProfileRepositoryImpl(this._db, this._auditLogRepository);

  // Defensive: order + limit(1) instead of a throwing getSingleOrNull(), in
  // case a pre-fix duplicate row still exists on this device (see
  // saveProfile below for why there used to be a race that could create one).
  Future<MosqueProfileEntity?> _getFirstRow() {
    return (_db.select(_db.mosqueProfiles)
          ..orderBy([(t) => OrderingTerm.asc(t.id)])
          ..limit(1))
        .getSingleOrNull();
  }

  @override
  Future<domain.MosqueProfile?> getProfile() async {
    final row = await _getFirstRow();
    return row == null ? null : _mapRow(row);
  }

  @override
  Stream<domain.MosqueProfile?> watchProfile() {
    return (_db.select(_db.mosqueProfiles)
          ..orderBy([(t) => OrderingTerm.asc(t.id)])
          ..limit(1))
        .watchSingleOrNull()
        .map((row) => row == null ? null : _mapRow(row));
  }

  domain.MosqueProfile _mapRow(MosqueProfileEntity row) {
    // Logic to separate local path and remote URL stored in the same column
    String? localPath;
    String? remoteUrl;

    if (row.logoPath != null) {
      if (row.logoPath!.startsWith('http://') ||
          row.logoPath!.startsWith('https://')) {
        remoteUrl = row.logoPath;
      } else {
        localPath = row.logoPath;
      }
    }

    return domain.MosqueProfile(
      id: row.id,
      name: row.name,
      address: row.address,
      logoPath: localPath,
      logoUrl: remoteUrl,
    );
  }

  @override
  Future<void> saveProfile(domain.MosqueProfile profile) async {
    // Determine what to save in logoPath column
    // If local path exists, save it (it will be uploaded later).
    // If only URL exists, save URL.
    final pathOrUrl = profile.logoPath ?? profile.logoUrl;

    // Upsert logic (since only 1 row is expected). Wrapped in a single DB
    // transaction so two near-simultaneous saves (double-tap, retry after a
    // timeout) can't both see "no row yet" and both insert -- Drift
    // serializes concurrent transactions against this database, so the
    // second call always sees the first one's write before deciding.
    await _db.transaction(() async {
      final existing = await _getFirstRow();

      if (existing != null) {
        // If this row was never synced yet (still pendingCreate), keep it
        // pendingCreate rather than flipping to pendingUpdate -- otherwise
        // the push logic (which currently branches on remoteId presence
        // rather than this status) stays correct even if it's ever
        // refactored to branch on syncStatus like the other repositories.
        final nextStatus =
            existing.syncStatus == domain_status.SyncStatus.pendingCreate
            ? domain_status.SyncStatus.pendingCreate
            : domain_status.SyncStatus.pendingUpdate;
        await (_db.update(
          _db.mosqueProfiles,
        )..where((t) => t.id.equals(existing.id))).write(
          MosqueProfilesCompanion(
            name: Value(profile.name),
            address: Value(profile.address),
            // No logo on the incoming profile means the caller didn't touch
            // the logo (no screen can remove one) -- e.g. the settings dialog
            // editing a stale placeholder profile loaded before the first
            // sync. Writing null here used to wipe the logo locally and, on
            // the next push, on the server. Keep the stored value instead.
            logoPath: pathOrUrl == null
                ? const Value.absent()
                : Value(pathOrUrl),
            syncStatus: Value(nextStatus),
            updatedAt: Value(DateTime.now()),
          ),
        );

        await _auditLogRepository.logActivity(
          action: 'UPDATE',
          targetTable: 'mosque_profiles',
          // Server id (same on every device), not the local SQLite id.
          recordId: existing.remoteId ?? 'local:${existing.id}',
          description: 'Updated Profile: ${profile.name}',
        );
      } else {
        await _db
            .into(_db.mosqueProfiles)
            .insert(
              MosqueProfilesCompanion(
                name: Value(profile.name),
                address: Value(profile.address),
                logoPath: Value(pathOrUrl),
                syncStatus: Value(domain_status.SyncStatus.pendingCreate),
              ),
            );

        await _auditLogRepository.logActivity(
          action: 'CREATE',
          targetTable: 'mosque_profiles',
          description: 'Created Profile: ${profile.name}',
        );
      }
    });
  }
}

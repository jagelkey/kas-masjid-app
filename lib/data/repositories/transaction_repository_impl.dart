import 'package:drift/drift.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:injectable/injectable.dart';
import 'package:masjid_app/data/datasources/local/app_database.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain;
import 'package:masjid_app/domain/repositories/transaction_repository.dart';

import 'package:masjid_app/domain/repositories/audit_log_repository.dart';
import 'package:uuid/uuid.dart';

// Audit log record ids are the row's server id (UUID), which is the same on
// every device. The local SQLite id differs per device and meant nothing on
// the server. Rows without a server id (deleted before ever syncing) are
// tagged "local:<id>" so they are never mistaken for a server id.

@LazySingleton(as: TransactionRepository)
class TransactionRepositoryImpl implements TransactionRepository {
  final AppDatabase _db;
  final AuditLogRepository _auditLogRepository;

  TransactionRepositoryImpl(this._db, this._auditLogRepository);

  @override
  Stream<List<domain.Transaction>> watchTransactions({
    DateTimeRange? dateRange,
    domain.TransactionType? type,
    String? category,
  }) {
    final query = _db.select(_db.transactions)
      ..where(
        (t) => t.syncStatus.isNotValue(domain.SyncStatus.pendingDelete.index),
      );

    if (dateRange != null) {
      query.where(
        (t) => t.date.isBetweenValues(
          dateRange.start.subtract(const Duration(seconds: 1)),
          dateRange.end.add(const Duration(seconds: 1)),
        ),
      );
    }

    if (type != null) {
      query.where((t) => t.type.equalsValue(type));
    }

    if (category != null && category.isNotEmpty) {
      query.where((t) => t.category.equals(category));
    }

    // Sort by date descending
    // Entries default to midnight of their day, so same-day rows tie on
    // date; newest-entered first keeps "Transaksi Terakhir" honest.
    query.orderBy([
      (t) => OrderingTerm(expression: t.date, mode: OrderingMode.desc),
      (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc),
      (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
    ]);

    return query.watch().map((rows) {
      return rows.map((row) => _mapToDomain(row)).toList();
    });
  }

  @override
  Future<List<domain.Transaction>> getTransactions() async {
    final rows =
        await (_db.select(_db.transactions)..where(
              (t) => t.syncStatus.isNotValue(
                domain.SyncStatus.pendingDelete.index,
              ),
            ))
            .get();
    return rows.map((row) => _mapToDomain(row)).toList();
  }

  @override
  Future<void> addTransaction(domain.Transaction transaction) async {
    // Wrapped in a transaction so the audit trail entry can never be lost
    // (or the write silently un-recorded) if the app is killed between the
    // two statements.
    final remoteId = transaction.remoteId ?? const Uuid().v4();
    await _db.transaction(() async {
      await _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion(
              remoteId: Value(remoteId),
              type: Value(transaction.type),
              amount: Value(transaction.amount),
              category: Value(transaction.category),
              description: Value(transaction.description),
              date: Value(transaction.date),
              proofPaths: Value(transaction.proofPaths),
              proofUrls: Value(transaction.proofUrls),
              source: Value(transaction.source),
              sourceRef: Value(transaction.sourceRef),
              syncStatus: Value(domain.SyncStatus.pendingCreate),
            ),
          );

      await _auditLogRepository.logActivity(
        action: 'CREATE',
        targetTable: 'transactions',
        recordId: remoteId,
        description:
            'Transaction: ${transaction.category} - ${transaction.amount}',
      );
    });
  }

  @override
  Future<void> updateTransaction(domain.Transaction transaction) async {
    if (transaction.id == null) return;

    // Check existing sync status and remoteId
    final existing = await (_db.select(
      _db.transactions,
    )..where((t) => t.id.equals(transaction.id!))).getSingleOrNull();

    if (existing == null) {
      // Deleted meanwhile (e.g. pulled from another device while the edit
      // form was open). Returning silently reported "berhasil" for an edit
      // that was never stored.
      throw Exception(
        'Transaksi ini sudah dihapus (mungkin dari perangkat lain). '
        'Perubahan tidak disimpan.',
      );
    }
    if (existing.source == domain.TransactionSource.qurban) {
      throw Exception(
        'Transaksi iuran qurban hanya bisa diedit dari menu Qurban',
      );
    }

    final newSyncStatus = existing.syncStatus == domain.SyncStatus.pendingCreate
        ? domain.SyncStatus.pendingCreate
        : domain.SyncStatus.pendingUpdate;
    final remoteId = existing.remoteId ?? const Uuid().v4();

    await _db.transaction(() async {
      await (_db.update(
        _db.transactions,
      )..where((t) => t.id.equals(transaction.id!))).write(
        TransactionsCompanion(
          remoteId: Value(remoteId),
          type: Value(transaction.type),
          amount: Value(transaction.amount),
          category: Value(transaction.category),
          description: Value(transaction.description),
          date: Value(transaction.date),
          proofPaths: Value(transaction.proofPaths),
          proofUrls: Value(transaction.proofUrls),
          source: Value(transaction.source),
          sourceRef: Value(transaction.sourceRef),
          syncStatus: Value(newSyncStatus),
          updatedAt: Value(DateTime.now()),
        ),
      );

      await _auditLogRepository.logActivity(
        action: 'UPDATE',
        targetTable: 'transactions',
        recordId: remoteId,
        description:
            'Updated Transaction: ${transaction.category} - ${transaction.amount}',
      );
    });
  }

  @override
  Future<void> deleteTransaction(int id) async {
    // Soft delete or Hard delete?
    // For sync, we usually need soft delete (mark as deleted) or keep track of deleted IDs.
    // For now, let's just mark as pendingDelete if it has remoteId, else hard delete.
    final transaction = await (_db.select(
      _db.transactions,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (transaction == null) return;
    if (transaction.source == domain.TransactionSource.qurban) {
      throw Exception(
        'Transaksi iuran qurban hanya bisa dihapus dari menu Qurban',
      );
    }

    await _db.transaction(() async {
      if (transaction.remoteId != null) {
        // Mark for deletion on server
        await (_db.update(
          _db.transactions,
        )..where((t) => t.id.equals(id))).write(
          TransactionsCompanion(
            syncStatus: Value(domain.SyncStatus.pendingDelete),
            updatedAt: Value(DateTime.now()),
          ),
        );
      } else {
        // Local only, safe to delete
        await (_db.delete(
          _db.transactions,
        )..where((t) => t.id.equals(id))).go();
      }

      await _auditLogRepository.logActivity(
        action: 'DELETE',
        targetTable: 'transactions',
        recordId: transaction.remoteId ?? 'local:$id',
        description:
            'Deleted Transaction: ${transaction.category} - ${transaction.amount}',
      );
    });
  }

  @override
  Future<double> getTotalBalance() async {
    // Cap at "now": the entry form no longer allows future dates, but this
    // guards existing data (from before that fix, or synced from another
    // client) from inflating/deflating today's balance with money that
    // technically hasn't moved yet.
    final now = DateTime.now();

    final incomeQuery = _db.selectOnly(_db.transactions)
      ..addColumns([_db.transactions.amount.sum()])
      ..where(_db.transactions.type.equalsValue(domain.TransactionType.income))
      ..where(_db.transactions.date.isSmallerOrEqualValue(now))
      ..where(
        _db.transactions.syncStatus.isNotValue(
          domain.SyncStatus.pendingDelete.index,
        ),
      );

    final expenseQuery = _db.selectOnly(_db.transactions)
      ..addColumns([_db.transactions.amount.sum()])
      ..where(_db.transactions.type.equalsValue(domain.TransactionType.expense))
      ..where(_db.transactions.date.isSmallerOrEqualValue(now))
      ..where(
        _db.transactions.syncStatus.isNotValue(
          domain.SyncStatus.pendingDelete.index,
        ),
      );

    final incomeResult = await incomeQuery.getSingle();
    final expenseResult = await expenseQuery.getSingle();

    final totalIncome = incomeResult.read(_db.transactions.amount.sum()) ?? 0.0;
    final totalExpense =
        expenseResult.read(_db.transactions.amount.sum()) ?? 0.0;

    return totalIncome - totalExpense;
  }

  @override
  Future<double> getIncomeThisMonth() async {
    final now = DateTime.now();
    final startOfMonth = DateTime(now.year, now.month, 1);
    // Upper bound is "now", not the end of the month: "this month's income
    // so far" shouldn't include transactions dated later this month that
    // haven't happened yet.

    final query = _db.select(_db.transactions)
      ..where((t) => t.type.equalsValue(domain.TransactionType.income))
      ..where((t) => t.date.isBetweenValues(startOfMonth, now))
      ..where(
        (t) => t.syncStatus.isNotValue(domain.SyncStatus.pendingDelete.index),
      );

    final rows = await query.get();
    return rows.fold<double>(0.0, (sum, row) => sum + row.amount);
  }

  @override
  Future<double> getExpenseThisMonth() async {
    final now = DateTime.now();
    final startOfMonth = DateTime(now.year, now.month, 1);
    // Upper bound is "now", not the end of the month -- see getIncomeThisMonth.

    final query = _db.select(_db.transactions)
      ..where((t) => t.type.equalsValue(domain.TransactionType.expense))
      ..where((t) => t.date.isBetweenValues(startOfMonth, now))
      ..where(
        (t) => t.syncStatus.isNotValue(domain.SyncStatus.pendingDelete.index),
      );

    final rows = await query.get();
    return rows.fold<double>(0.0, (sum, row) => sum + row.amount);
  }

  // Mappers
  domain.Transaction _mapToDomain(TransactionEntity row) {
    return domain.Transaction(
      id: row.id,
      remoteId: row.remoteId,
      type: row.type,
      amount: row.amount,
      category: row.category,
      description: row.description,
      date: row.date,
      proofPaths: row.proofPaths,
      proofUrls: row.proofUrls,
      source: row.source,
      sourceRef: row.sourceRef,
      syncStatus: row.syncStatus,
    );
  }
}

import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter/material.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/domain/repositories/transaction_repository.dart';

/// The whole calendar month [date] falls in.
DateTimeRange monthRange(DateTime date) => DateTimeRange(
  start: DateTime(date.year, date.month),
  end: DateTime(date.year, date.month + 1, 0),
);

// Events
abstract class TransactionEvent extends Equatable {
  const TransactionEvent();
  @override
  List<Object?> get props => [];
}

class LoadTransactions extends TransactionEvent {}

class ApplyFilterEvent extends TransactionEvent {
  final DateTimeRange? dateRange;
  final TransactionType? type;
  final String? category;

  const ApplyFilterEvent({this.dateRange, this.type, this.category});

  @override
  List<Object?> get props => [dateRange, type, category];
}

class AddTransactionEvent extends TransactionEvent {
  final Transaction transaction;
  const AddTransactionEvent(this.transaction);
  @override
  List<Object?> get props => [transaction];
}

class UpdateTransactionEvent extends TransactionEvent {
  final Transaction transaction;
  const UpdateTransactionEvent(this.transaction);
  @override
  List<Object?> get props => [transaction];
}

class DeleteTransactionEvent extends TransactionEvent {
  final int id;
  const DeleteTransactionEvent(this.id);
  @override
  List<Object?> get props => [id];
}

// States
abstract class TransactionState extends Equatable {
  const TransactionState();
  @override
  List<Object?> get props => [];
}

class TransactionInitial extends TransactionState {}

class TransactionLoading extends TransactionState {}

class TransactionLoaded extends TransactionState {
  final List<Transaction> transactions;
  final List<Transaction> filteredTransactions; // Added for filtered view
  final double totalBalance;
  final double incomeThisMonth;
  final double expenseThisMonth;
  final DateTimeRange? filterDateRange;
  final TransactionType? filterType;
  final String? filterCategory;

  const TransactionLoaded({
    this.transactions = const [],
    this.filteredTransactions = const [],
    this.totalBalance = 0,
    this.incomeThisMonth = 0,
    this.expenseThisMonth = 0,
    this.filterDateRange,
    this.filterType,
    this.filterCategory,
  });

  @override
  List<Object?> get props => [
    transactions,
    filteredTransactions,
    totalBalance,
    incomeThisMonth,
    expenseThisMonth,
    filterDateRange,
    filterType,
    filterCategory,
  ];

  // Deliberately no copyWith(): the three filter fields are nullable and
  // "null" is a meaningful value (= no filter). A `x ?? this.x` copyWith
  // cannot express clearing them, so a Reset would silently keep the old
  // filter in state -- and the PDF export reads the period straight off
  // state.filterDateRange. Build TransactionLoaded explicitly instead.
}

// Monotonic id stamped on every operation result. Bloc drops an emit equal
// to the current state, so a repeated identical failure (same message,
// unchanged list) used to be swallowed and the form kept spinning.
int _transactionOperationSeq = 0;

class TransactionOperationFailure extends TransactionLoaded {
  final String operationMessage;
  final int operationId = ++_transactionOperationSeq;

  TransactionOperationFailure(TransactionLoaded state, this.operationMessage)
    : super(
        transactions: state.transactions,
        filteredTransactions: state.filteredTransactions,
        totalBalance: state.totalBalance,
        incomeThisMonth: state.incomeThisMonth,
        expenseThisMonth: state.expenseThisMonth,
        filterDateRange: state.filterDateRange,
        filterType: state.filterType,
        filterCategory: state.filterCategory,
      );

  @override
  List<Object?> get props => [...super.props, operationMessage, operationId];
}

class TransactionOperationSuccess extends TransactionLoaded {
  final String operationMessage;
  final int operationId = ++_transactionOperationSeq;

  TransactionOperationSuccess(TransactionLoaded state, this.operationMessage)
    : super(
        transactions: state.transactions,
        filteredTransactions: state.filteredTransactions,
        totalBalance: state.totalBalance,
        incomeThisMonth: state.incomeThisMonth,
        expenseThisMonth: state.expenseThisMonth,
        filterDateRange: state.filterDateRange,
        filterType: state.filterType,
        filterCategory: state.filterCategory,
      );

  @override
  List<Object?> get props => [...super.props, operationMessage, operationId];
}

class TransactionError extends TransactionState {
  final String message;
  const TransactionError(this.message);
  @override
  List<Object?> get props => [message];
}

// Bloc
@injectable
class TransactionBloc extends Bloc<TransactionEvent, TransactionState> {
  final TransactionRepository _repository;

  /// Latest DB snapshot, so the "this month" totals can be recomputed when
  /// the calendar month changes without waiting for the next DB write.
  List<Transaction>? _lastTransactions;
  DateTime _computedFor = DateTime.now();
  Timer? _monthTimer;
  AppLifecycleListener? _lifecycle;

  TransactionBloc(this._repository) : super(TransactionInitial()) {
    on<LoadTransactions>(_onLoadTransactions, transformer: restartable());
    // restartable(): if the DB stream emits again before the previous
    // balance/income/expense refresh finished, drop the stale one instead
    // of letting two overlapping refreshes resolve out of order.
    on<TransactionsUpdated>(_onTransactionsUpdated, transformer: restartable());
    // droppable(): ignore a new Add/Update/Delete while one is already
    // in flight, so a double-tap (or any duplicate dispatch) can't create
    // two transactions for a single user action.
    on<AddTransactionEvent>(_onAddTransaction, transformer: droppable());
    on<UpdateTransactionEvent>(_onUpdateTransaction, transformer: droppable());
    on<DeleteTransactionEvent>(_onDeleteTransaction, transformer: droppable());
    on<ApplyFilterEvent>(_onApplyFilter);
    _scheduleMonthRollover();
    try {
      _lifecycle = AppLifecycleListener(onResume: _refreshIfMonthChanged);
    } catch (_) {
      // No WidgetsBinding (plain unit tests).
    }
  }

  void _refreshIfMonthChanged() {
    final now = DateTime.now();
    final last = _lastTransactions;
    if (isClosed || last == null) return;
    if (now.year == _computedFor.year && now.month == _computedFor.month) {
      return;
    }
    add(TransactionsUpdated(last));
  }

  /// Fires at the next local month start; a phone left open on the
  /// dashboard otherwise kept showing last month's income/expense.
  void _scheduleMonthRollover() {
    _monthTimer?.cancel();
    final now = DateTime.now();
    final next = DateTime(now.year, now.month + 1, 1, 0, 0, 1);
    _monthTimer = Timer(next.difference(now), () {
      _refreshIfMonthChanged();
      _scheduleMonthRollover();
    });
  }

  @override
  Future<void> close() {
    _monthTimer?.cancel();
    _lifecycle?.dispose();
    return super.close();
  }

  Future<void> _onLoadTransactions(
    LoadTransactions event,
    Emitter<TransactionState> emit,
  ) async {
    emit(TransactionLoading());

    await emit.forEach<List<Transaction>>(
      _repository.watchTransactions(), // Initial watch with no filters
      onData: (transactions) {
        add(TransactionsUpdated(transactions));
        return state;
      },
      onError: (e, s) => TransactionError('Gagal memuat data: ${e.toString()}'),
    );
  }

  Future<void> _onTransactionsUpdated(
    TransactionsUpdated event,
    Emitter<TransactionState> emit,
  ) async {
    _lastTransactions = event.transactions;
    final previousMonth = monthRange(_computedFor);
    _computedFor = DateTime.now();
    try {
      final totalBalance = await _repository.getTotalBalance();
      final income = await _repository.getIncomeThisMonth();
      final expense = await _repository.getExpenseThisMonth();

      // With the new logic, event.transactions IS ALREADY FILTERED by the repository stream
      // if we were using a reactive variable for filters.
      // However, since we are using a single stream subscription in _onLoadTransactions,
      // changing filters needs to RE-SUBSCRIBE.
      //
      // WAIT! The standard Bloc pattern for search/filter usually involves:
      // 1. Changing state variables
      // 2. Triggering a new fetch/subscription

      // Let's adapt. _onLoadTransactions is only called once at start.
      // To support dynamic DB filtering, we need to cancel previous subscription and start new one
      // OR use a StreamSwitch (RxDart) but we want to keep it simple.

      // CURRENT APPROACH IS HYBRID:
      // 1. We kept the Repository filter capability.
      // 2. But _onLoadTransactions uses NO filter.
      // 3. So event.transactions contains ALL data (except deleted).
      // 4. We can still use in-memory filtering for now OR refactor _onApplyFilter to re-subscribe.

      // Let's stick to in-memory for this specific bloc structure to avoid complexity of stream management
      // BUT we already implemented the repo method.
      // Ideally, we should restart the stream.

      // For now, let's use the IN-MEMORY logic as it's safer for this current turn without rewriting the whole bloc.
      // I will keep the in-memory logic but use the repo method for the initial load ensuring "pendingDelete" are ignored.

      List<Transaction> filtered = event.transactions;
      DateTimeRange? currentRange;
      TransactionType? currentType;
      String? currentCategory;

      if (state is TransactionLoaded) {
        final currentState = state as TransactionLoaded;
        currentRange = currentState.filterDateRange;
        // An app left open over midnight on the 1st: "this month" moves along.
        if (currentRange == previousMonth) {
          currentRange = monthRange(_computedFor);
        }
        currentType = currentState.filterType;
        currentCategory = currentState.filterCategory;
        filtered = filter(
          event.transactions,
          currentRange,
          currentType,
          currentCategory,
        );
      } else {
        // First load: the kas list opens on the current month.
        currentRange = monthRange(_computedFor);
        filtered = filter(event.transactions, currentRange, null, null);
      }

      emit(
        TransactionLoaded(
          transactions: event.transactions,
          filteredTransactions: filtered,
          totalBalance: totalBalance,
          incomeThisMonth: income,
          expenseThisMonth: expense,
          filterDateRange: currentRange,
          filterType: currentType,
          filterCategory: currentCategory,
        ),
      );
    } catch (e) {
      emit(TransactionError('Gagal memperbarui data: ${e.toString()}'));
    }
  }

  Future<void> _onApplyFilter(
    ApplyFilterEvent event,
    Emitter<TransactionState> emit,
  ) async {
    // Note: To fully utilize DB filtering, we would need to emit.forEach again with new params.
    // But standard Bloc `emit.forEach` doesn't support "switching" streams easily within the same handler
    // without cancelling the previous one manually.
    // For now, we will stick to in-memory filtering which is fast enough for <10k records.
    // The Repo update was still useful for "pendingDelete" exclusion globally.

    if (state is TransactionLoaded) {
      final currentState = state as TransactionLoaded;
      final filtered = filter(
        currentState.transactions,
        event.dateRange,
        event.type,
        event.category,
      );

      emit(
        TransactionLoaded(
          transactions: currentState.transactions,
          filteredTransactions: filtered,
          totalBalance: currentState.totalBalance,
          incomeThisMonth: currentState.incomeThisMonth,
          expenseThisMonth: currentState.expenseThisMonth,
          // Assigned unconditionally, including null: a Reset must actually
          // clear the filter, otherwise _onTransactionsUpdated re-applies the
          // stale one on the next DB change and the PDF export keeps labelling
          // the report with a period the user already cleared.
          filterDateRange: event.dateRange,
          filterType: event.type,
          filterCategory: event.category,
        ),
      );
    }
  }

  /// Also used by the filter panel to preview how many rows a choice yields.
  static List<Transaction> filter(
    List<Transaction> transactions,
    DateTimeRange? range,
    TransactionType? type,
    String? category,
  ) {
    return transactions.where((t) {
      bool matchDate = true;
      if (range != null) {
        // Normalize dates to ensure we cover the full day of the end range
        final start = DateTime(
          range.start.year,
          range.start.month,
          range.start.day,
        );
        final end = DateTime(
          range.end.year,
          range.end.month,
          range.end.day,
        ).add(const Duration(days: 1));

        matchDate =
            t.date.isAfter(start.subtract(const Duration(seconds: 1))) &&
            t.date.isBefore(end);
      }

      bool matchType = true;
      if (type != null) {
        matchType = t.type == type;
      }

      bool matchCategory = true;
      if (category != null && category.isNotEmpty) {
        matchCategory = t.category == category;
      }

      return matchDate && matchType && matchCategory;
    }).toList();
  }

  Future<void> _onAddTransaction(
    AddTransactionEvent event,
    Emitter<TransactionState> emit,
  ) => _runOperation(
    emit,
    () => _repository.addTransaction(event.transaction),
    'Transaksi berhasil ditambahkan',
    'Gagal menambah transaksi',
  );

  Future<void> _onUpdateTransaction(
    UpdateTransactionEvent event,
    Emitter<TransactionState> emit,
  ) => _runOperation(
    emit,
    () => _repository.updateTransaction(event.transaction),
    'Transaksi berhasil diupdate',
    'Gagal mengupdate transaksi',
  );

  Future<void> _onDeleteTransaction(
    DeleteTransactionEvent event,
    Emitter<TransactionState> emit,
  ) => _runOperation(
    emit,
    () => _repository.deleteTransaction(event.id),
    'Transaksi berhasil dihapus',
    'Gagal menghapus transaksi',
  );

  // Always emits a TransactionOperationSuccess/Failure. Previously the result
  // was only emitted when the state was already TransactionLoaded; before the
  // first load finished (or after a load error) the form, which listens only
  // for these two states, spun forever. When the bloc isn't loaded yet the
  // result is built on an empty TransactionLoaded and the previous state is
  // restored right after, so the list keeps its loading/error view.
  // The base state is read after the await so that a fresher list emitted
  // by the watch stream meanwhile isn't overwritten.
  Future<void> _runOperation(
    Emitter<TransactionState> emit,
    Future<void> Function() operation,
    String successMessage,
    String failurePrefix,
  ) async {
    try {
      await operation();
      final previous = state;
      emit(
        TransactionOperationSuccess(
          previous is TransactionLoaded ? previous : const TransactionLoaded(),
          successMessage,
        ),
      );
      if (previous is! TransactionLoaded) emit(previous);
    } catch (e) {
      final previous = state;
      emit(
        TransactionOperationFailure(
          previous is TransactionLoaded ? previous : const TransactionLoaded(),
          '$failurePrefix: ${e.toString()}',
        ),
      );
      if (previous is! TransactionLoaded) emit(previous);
    }
  }
}

class TransactionsUpdated extends TransactionEvent {
  final List<Transaction> transactions;
  const TransactionsUpdated(this.transactions);
  @override
  List<Object?> get props => [transactions];
}

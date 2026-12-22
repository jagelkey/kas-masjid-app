import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';

import 'support/app_harness.dart';

void main() {
  test('Kas opens on the current month and can show everything', () async {
    final now = DateTime.now();
    Transaction on(DateTime date) => Transaction(
      type: TransactionType.income,
      amount: 1000,
      category: 'Infak',
      date: date,
    );
    final thisMonth = on(DateTime(now.year, now.month, 1));
    final lastMonth = on(DateTime(now.year, now.month, 0, 23, 59));
    final bloc = TransactionBloc(
      FakeTransactions()..rows = [thisMonth, lastMonth],
    )..add(LoadTransactions());
    addTearDown(bloc.close);
    await pumpEventQueue();

    var state = bloc.state as TransactionLoaded;
    expect(state.filteredTransactions, [thisMonth]);
    expect(state.transactions, hasLength(2));

    bloc.add(const ApplyFilterEvent());
    await pumpEventQueue();
    state = bloc.state as TransactionLoaded;
    expect(state.filteredTransactions, hasLength(2));
    expect(state.filterDateRange, isNull);
  });
}

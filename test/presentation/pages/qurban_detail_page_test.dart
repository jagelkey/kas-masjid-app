import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/pages/qurban_page.dart';
import 'package:mockito/mockito.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

import 'edit_profile_page_test.mocks.dart';

class _IdleQurbanBloc extends Cubit<QurbanState> implements QurbanBloc {
  _IdleQurbanBloc() : super(QurbanInitial());

  @override
  void add(QurbanEvent event) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() => initializeDateFormatting('id_ID'));

  // The only way to record a qurban payment is this button. Under the app
  // theme it once failed to lay out and simply wasn't there.
  testWidgets('participant detail shows a usable "Bayar" button', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final user = User(
      id: 'id',
      appMetadata: {},
      userMetadata: {},
      aud: 'authenticated',
      createdAt: '2026-12-01T00:00:00Z',
    );
    final auth = MockAuthBloc();
    final state = Authenticated(user, role: UserRole.admin);
    when(auth.state).thenReturn(state);
    when(auth.stream).thenAnswer((_) => Stream.value(state));
    final qurban = _IdleQurbanBloc();
    addTearDown(qurban.close);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AuthBloc>.value(value: auth),
          BlocProvider<QurbanBloc>.value(value: qurban),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: QurbanParticipantDetailPage(
            progress: QurbanParticipantProgress(
              participant: QurbanParticipant(
                id: 1,
                name: 'Ahmad',
                startMonth: DateTime(2026, 12),
                monthlyAmount: 250000,
              ),
              payments: const [],
              paidAmount: 0,
              dueAmount: 0,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final button = find.text('Bayar');
    expect(button, findsOneWidget);
    expect(button.hitTestable(), findsOneWidget);
    expect(find.text('Belum ada pembayaran'), findsOneWidget);
  });
}

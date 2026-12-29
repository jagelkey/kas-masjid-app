import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/pages/edit_profile_page.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'edit_profile_page_test.mocks.dart';

@GenerateMocks([AuthBloc])
void main() {
  late MockAuthBloc mockAuthBloc;

  setUp(() {
    mockAuthBloc = MockAuthBloc();
  });

  // The label sits above the input, not inside it.
  Finder field(String label) => find.descendant(
    of: find.widgetWithText(AppTextField, label),
    matching: find.byType(TextFormField),
  );

  Widget createWidgetUnderTest() {
    return MaterialApp(
      home: BlocProvider<AuthBloc>.value(
        value: mockAuthBloc,
        child: const EditProfilePage(),
      ),
    );
  }

  group('EditProfilePage Widget Tests', () {
    testWidgets('should display all form fields', (WidgetTester tester) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Profil saya'), findsOneWidget);
      expect(find.text('Nama lengkap'), findsOneWidget);
      expect(find.text('Username'), findsOneWidget);
      expect(find.text('Email'), findsOneWidget);
      expect(find.text('Kata sandi baru'), findsOneWidget);
      expect(find.text('Ulangi kata sandi baru'), findsOneWidget);
      expect(find.text('Simpan perubahan'), findsOneWidget);
    });

    testWidgets('only admin and ketua can edit their e-mail here', (
      WidgetTester tester,
    ) async {
      for (final role in UserRole.values) {
        final user = User(
          id: 'test-id',
          appMetadata: {},
          userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
          aud: 'authenticated',
          createdAt: DateTime.now().toIso8601String(),
          email: 'test@example.com',
        );
        final state = Authenticated(user, role: role);
        when(mockAuthBloc.state).thenReturn(state);
        when(mockAuthBloc.stream).thenAnswer((_) => Stream.value(state));

        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(createWidgetUnderTest());
        await tester.pumpAndSettle();

        final allowed = role == UserRole.admin || role == UserRole.ketua;
        expect(
          tester.widget<TextFormField>(field('Email')).enabled,
          allowed,
          reason: role.name,
        );
        expect(
          find.text('Minta admin masjid untuk menggantinya'),
          allowed ? findsNothing : findsOneWidget,
          reason: role.name,
        );
      }
    });

    testWidgets('should load user data on init', (WidgetTester tester) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Test User'), findsOneWidget);
      expect(find.text('testuser'), findsOneWidget);
      expect(find.text('test@example.com'), findsOneWidget);
    });

    testWidgets('should show validation error for empty full name', (
      WidgetTester tester,
    ) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Clear full name field
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Test User'),
        '',
      );

      // Tap save button
      await tester.tap(find.text('Simpan perubahan'));
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Wajib diisi'), findsOneWidget);
    });

    testWidgets('should show validation error for invalid username', (
      WidgetTester tester,
    ) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Enter username with space
      final usernameFinder = find.widgetWithText(TextFormField, 'testuser');
      await tester.enterText(usernameFinder, 'test user');

      // Tap save button
      await tester.tap(find.text('Simpan perubahan'));
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Tidak boleh ada spasi'), findsOneWidget);
    });

    testWidgets('should show validation error for short username', (
      WidgetTester tester,
    ) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Enter short username
      final usernameFinder = find.widgetWithText(TextFormField, 'testuser');
      await tester.enterText(usernameFinder, 'ab');

      // Tap save button
      await tester.tap(find.text('Simpan perubahan'));
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Minimal 3 karakter'), findsOneWidget);
    });

    testWidgets('should show validation error for invalid email', (
      WidgetTester tester,
    ) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Enter invalid email
      final emailFinder = find.widgetWithText(
        TextFormField,
        'test@example.com',
      );
      await tester.enterText(emailFinder, 'invalidemail');

      // Tap save button
      await tester.tap(find.text('Simpan perubahan'));
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Format email tidak valid'), findsOneWidget);
    });

    testWidgets('should show confirmation dialog when saving', (
      WidgetTester tester,
    ) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Change full name
      final fullNameFinder = find.widgetWithText(TextFormField, 'Test User');
      await tester.enterText(fullNameFinder, 'Updated Name');

      // Tap save button
      await tester.tap(find.text('Simpan perubahan'));
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Konfirmasi perubahan'), findsOneWidget);
      expect(
        find.text('Apakah Anda yakin ingin menyimpan perubahan ini?'),
        findsOneWidget,
      );
      final dialog = find.byType(Dialog);
      for (final button in ['Batal', 'Simpan']) {
        expect(
          find.descendant(of: dialog, matching: find.text(button)),
          findsOneWidget,
        );
      }
    });

    testWidgets('should show password warning in confirmation dialog', (
      WidgetTester tester,
    ) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Enter new password
      final passwordFinder = field('Kata sandi baru');
      await tester.enterText(passwordFinder, 'newpass123');

      final confirmPasswordFinder = field('Ulangi kata sandi baru');
      await tester.enterText(confirmPasswordFinder, 'newpass123');

      // Tap save button
      await tester.tap(find.text('Simpan perubahan'));
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Kata sandi akan diubah'), findsOneWidget);
    });

    testWidgets('should show snackbar for no changes', (
      WidgetTester tester,
    ) async {
      // Arrange
      final mockUser = User(
        id: 'test-id',
        appMetadata: {},
        userMetadata: {'full_name': 'Test User', 'username': 'testuser'},
        aud: 'authenticated',
        createdAt: DateTime.now().toIso8601String(),
        email: 'test@example.com',
      );

      when(
        mockAuthBloc.state,
      ).thenReturn(Authenticated(mockUser, role: UserRole.admin));
      when(mockAuthBloc.stream).thenAnswer(
        (_) => Stream.value(Authenticated(mockUser, role: UserRole.admin)),
      );

      // Act
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Tap save without making changes
      await tester.tap(find.text('Simpan perubahan'));
      await tester.pumpAndSettle();

      // Assert
      expect(find.text('Tidak ada perubahan untuk disimpan'), findsOneWidget);
    });
  });
}

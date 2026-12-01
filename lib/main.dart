import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' show Intl;
import 'package:intl/date_symbol_data_local.dart';
import 'package:masjid_app/core/di/injection.dart';
import 'package:masjid_app/core/router/app_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';
import 'package:masjid_app/domain/repositories/transaction_repository.dart';

import 'package:masjid_app/presentation/blocs/activity/activity_bloc.dart';
import 'package:masjid_app/domain/repositories/activity_repository.dart';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/profile/profile_bloc.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/blocs/sync/sync_cubit.dart';
import 'package:masjid_app/domain/repositories/mosque_profile_repository.dart';
import 'package:masjid_app/core/constants/env.dart';

void main() {
  // runZonedGuarded + the framework error hooks below make uncaught errors
  // observable instead of silently vanishing in release. This app runs a
  // background sync engine and several fire-and-forget futures (e.g. PDF
  // export) that can throw; without this, those failures leave no trace.
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();

      final previousOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        previousOnError?.call(details);
        debugPrint('FlutterError: ${details.exceptionAsString()}');
      };

      if (kReleaseMode) {
        // Calm fallback instead of the raw red error screen in production.
        ErrorWidget.builder = (details) => const Directionality(
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: Color(0xFFF7F7F5),
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Terjadi kesalahan pada tampilan. Silakan mulai ulang aplikasi.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF333333)),
                ),
              ),
            ),
          ),
        );
      }

      WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
        debugPrint('Uncaught platform error: $error\n$stack');
        return true;
      };

      await _bootstrapApp();
      runApp(const MyApp());
    },
    (error, stack) {
      debugPrint('Uncaught zone error: $error\n$stack');
    },
  );
}

Future<void> _bootstrapApp() async {
  if (Env.hasValidConfig) {
    try {
      await Supabase.initialize(
        url: Env.supabaseUrl,
        anonKey: Env.supabaseAnonKey,
      );
    } catch (e) {
      debugPrint('Supabase init failed: $e');
    }
  }

  configureDependencies();

  try {
    await initializeDateFormatting('id_ID', null);
    await initializeDateFormatting('id', null);
    // For every DateFormat that doesn't name a locale.
    Intl.defaultLocale = 'id';
  } catch (e) {
    debugPrint('Date formatting init failed: $e');
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<AuthBloc>(
          create: (context) => getIt<AuthBloc>()..add(CheckAuthStatus()),
        ),
        BlocProvider<TransactionBloc>(
          create: (context) =>
              TransactionBloc(getIt<TransactionRepository>())
                ..add(LoadTransactions()),
        ),
        BlocProvider<ActivityBloc>(
          create: (context) =>
              ActivityBloc(getIt<ActivityRepository>())..add(LoadActivities()),
        ),
        BlocProvider<ProfileBloc>(
          create: (context) =>
              ProfileBloc(getIt<MosqueProfileRepository>())..add(LoadProfile()),
        ),
        BlocProvider<QurbanBloc>(
          create: (context) => getIt<QurbanBloc>()..add(LoadQurban()),
        ),
        BlocProvider<SyncCubit>(create: (context) => getIt<SyncCubit>()),
      ],
      child: MaterialApp.router(
        title: 'Manajemen Kas Masjid',
        theme: AppTheme.light,
        routerConfig: appRouter,
        locale: const Locale('id'),
        supportedLocales: const [Locale('id'), Locale('en')],
        // Without these the locale above is ignored and date/time pickers
        // come up in English.
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
      ),
    );
  }
}

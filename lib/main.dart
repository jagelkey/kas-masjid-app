import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' show Intl;
import 'package:intl/date_symbol_data_local.dart';
import 'package:masjid_app/core/di/injection.dart';
import 'package:masjid_app/core/network/retry_reads_client.dart';
import 'package:masjid_app/core/router/app_router.dart';
import 'package:masjid_app/core/services/pdf_service.dart';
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
import 'package:masjid_app/core/update/app_updater.dart';
import 'package:masjid_app/presentation/blocs/update/update_cubit.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      final updateCubit = await _createUpdateCubit();
      runApp(MyApp(updateCubit: updateCubit));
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
        httpClient: RetryReadsClient(http.Client()),
      );
    } catch (e) {
      debugPrint('Supabase init failed: $e');
    }
  }

  configureDependencies();

  // Android has the fonts on disk. A web page downloads them, and reports must
  // still export if the connection drops after it loaded.
  if (kIsWeb) {
    unawaited(
      getIt<PdfService>().preloadFonts().then<void>((_) {}).catchError((
        Object e,
      ) {
        debugPrint('PDF fonts not preloaded: $e');
      }),
    );
  }

  try {
    await initializeDateFormatting('id_ID', null);
    await initializeDateFormatting('id', null);
    // Every DateFormat that doesn't name a locale formats in Indonesian.
    Intl.defaultLocale = 'id';
  } catch (e) {
    debugPrint('Date formatting init failed: $e');
  }
}

/// Pembaruan APK otomatis. Kegagalan di sini tidak boleh menghalangi aplikasi
/// terbuka; tanpa `UPDATE_REPO` fitur ini hanya diam (kartu "Versi aplikasi"
/// tetap tampil).
Future<UpdateCubit> _createUpdateCubit() async {
  final prefs = await SharedPreferences.getInstance();
  final cubit = UpdateCubit(prefs: prefs, feed: HttpUpdateFeed());
  unawaited(
    cubit.start().catchError((Object e) {
      debugPrint('Update init failed: $e');
    }),
  );
  return cubit;
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, required this.updateCubit});

  final UpdateCubit updateCubit;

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
        BlocProvider<UpdateCubit>.value(value: updateCubit),
      ],
      child: MaterialApp.router(
        title: 'Manajemen Kas Masjid',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        routerConfig: appRouter,
        locale: const Locale('id'),
        supportedLocales: const [Locale('id'), Locale('en')],
        // Without these delegates the locale above is ignored and the date
        // and time pickers come up in English.
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
      ),
    );
  }
}

import 'package:injectable/injectable.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

@module
abstract class RegisterModule {
  @lazySingleton
  SupabaseClient get supabaseClient {
    try {
      return Supabase.instance.client;
    } catch (_) {
      // Callers check Env.hasValidConfig before resolving the client; reaching
      // here means Supabase.initialize() was skipped, which is a startup bug.
      throw Exception(
        'Supabase not initialized. Call Supabase.initialize() first.',
      );
    }
  }
}

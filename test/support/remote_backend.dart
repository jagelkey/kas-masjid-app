// Shared by the two tests that talk to a real Supabase project.
import 'dart:io';

import 'package:masjid_app/data/datasources/remote/sync_service.dart';

/// flutter_test_config.dart starts the widget binding, which answers every
/// HTTP request with a fake 400. Call this before reaching the server.
void useRealNetwork() {
  HttpOverrides.global = null;
  // Only the syncs the test asks for, not one a few seconds after each write.
  SyncService.autoSyncDebounce = const Duration(hours: 1);
}

/// Runs a sync and returns its result. A new SyncService starts one by itself
/// (the sign-in event is replayed to it) and syncData() does not overlap, so
/// this waits for that one to finish first.
Future<SyncResult> syncNow(SyncService sync) async {
  final deadline = DateTime.now().add(const Duration(seconds: 60));
  while (true) {
    final result = await sync.syncData();
    if (!result.errors.contains('Sync already in progress') ||
        DateTime.now().isAfter(deadline)) {
      return result;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

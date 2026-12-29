import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/data/datasources/remote/sync_service.dart';

class SyncState extends Equatable {
  final bool isSyncing;
  final bool isSuccess;
  final List<String> errorMessages;

  /// The finished sync was started by the user (sync button / pull to
  /// refresh), not by the background auto-sync -- only those deserve a
  /// "Sinkronisasi berhasil" toast.
  final bool userInitiated;

  /// The failure is only a dropped connection, which is retried by itself.
  final bool networkOnly;

  const SyncState({
    this.isSyncing = false,
    this.isSuccess = true,
    this.errorMessages = const [],
    this.userInitiated = false,
    this.networkOnly = false,
  });

  @override
  List<Object?> get props => [
    isSyncing,
    isSuccess,
    errorMessages,
    userInitiated,
    networkOnly,
  ];

  factory SyncState.initial() => const SyncState();
  factory SyncState.loading() => const SyncState(isSyncing: true);
  factory SyncState.success() =>
      const SyncState(isSuccess: true, isSyncing: false);
  factory SyncState.failure(List<String> messages) =>
      SyncState(isSuccess: false, isSyncing: false, errorMessages: messages);
}

@injectable
class SyncCubit extends Cubit<SyncState> {
  final SyncService _syncService;
  StreamSubscription? _syncStatusSubscription;
  StreamSubscription? _syncResultSubscription;
  AppLifecycleListener? _lifecycle;
  DateTime? _lastResumeSync;

  SyncCubit(this._syncService) : super(SyncState.initial()) {
    // Listen to loading status
    _syncStatusSubscription = _syncService.isSyncing.listen((isSyncing) {
      if (isSyncing) {
        emit(SyncState.loading());
      }
      // We rely on onSyncResult to set the final state (success/failure)
    });

    // Listen to results (success/failure)
    _syncResultSubscription = _syncService.onSyncResult.listen((result) {
      final manual = _userRequested;
      _userRequested = false;
      emit(
        SyncState(
          isSyncing: false,
          isSuccess: result.isSuccess,
          errorMessages: result.isSuccess ? const [] : result.errors,
          userInitiated: manual,
          networkOnly: result.networkOnly,
        ),
      );
    });

    // Trigger initial sync on startup
    Future.microtask(() => forceSync(userInitiated: false));

    // Coming back to the app: pull what other devices changed meanwhile
    // (at most once a minute, so quick app switches don't hammer the server).
    try {
      _lifecycle = AppLifecycleListener(
        onResume: () {
          final now = DateTime.now();
          final last = _lastResumeSync;
          if (last != null && now.difference(last).inMinutes < 1) return;
          _lastResumeSync = now;
          forceSync(userInitiated: false);
        },
      );
    } catch (_) {
      // No WidgetsBinding (plain unit tests): lifecycle sync not needed.
    }
  }

  @override
  Future<void> close() {
    _lifecycle?.dispose();
    _syncStatusSubscription?.cancel();
    _syncResultSubscription?.cancel();
    return super.close();
  }

  bool _userRequested = false;

  Future<void> forceSync({bool userInitiated = true}) async {
    if (userInitiated) _userRequested = true;
    await _syncService.syncData();
  }

  void clearError() {
    emit(const SyncState(isSuccess: true, isSyncing: false, errorMessages: []));
  }
}

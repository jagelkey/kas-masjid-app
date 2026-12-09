import 'dart:async';
import 'dart:io' show SocketException;

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// - [offline]: no client/session on this device (app is in offline mode).
/// - [network]: the request never got an answer (no connectivity, DNS,
///   timeout). Safe to queue the operation for a later sync.
/// - [backendUnavailable]: the admin-users Edge Function is not deployed.
/// - [failed]: the server answered and refused (403, duplicate email, the
///   last-admin guard, validation...). Do NOT queue it locally: replaying it
///   later would fail the same way.
enum AdminUserFailureKind { offline, network, backendUnavailable, failed }

class AdminUserResult {
  final bool isSuccess;
  final String? userId;
  final String? updatedAt;
  final String? message;
  final AdminUserFailureKind? failureKind;

  const AdminUserResult({
    required this.isSuccess,
    this.userId,
    this.updatedAt,
    this.message,
    this.failureKind,
  });

  factory AdminUserResult.success({String? userId, String? updatedAt}) {
    return AdminUserResult(
      isSuccess: true,
      userId: userId,
      updatedAt: updatedAt,
    );
  }

  factory AdminUserResult.failure(
    String message, {
    AdminUserFailureKind kind = AdminUserFailureKind.failed,
  }) {
    return AdminUserResult(
      isSuccess: false,
      message: message,
      failureKind: kind,
    );
  }

  bool get isBackendUnavailable =>
      failureKind == AdminUserFailureKind.backendUnavailable;

  /// True when the failure means "could not reach the server" rather than
  /// "the server said no".
  bool get isNetworkFailure =>
      failureKind == AdminUserFailureKind.offline ||
      failureKind == AdminUserFailureKind.network;
}

class AdminUserService {
  final SupabaseClient? _client;

  const AdminUserService(this._client);

  bool get canInvoke {
    final client = _client;
    if (client == null) return false;
    return client.auth.currentSession != null;
  }

  Future<AdminUserResult> createUser({
    required String email,
    required String password,
    required String fullName,
    required String role,
    String? username,
  }) {
    return _invoke(
      action: 'create',
      payload: {
        'email': email,
        'password': password,
        'full_name': fullName,
        'username': username,
        'role': role,
      },
    );
  }

  Future<AdminUserResult> updateUser({
    required String userId,
    required String email,
    required String fullName,
    required String role,
    String? username,
    String? password,
  }) {
    return _invoke(
      action: 'update',
      payload: {
        'user_id': userId,
        'email': email,
        'password': password,
        'full_name': fullName,
        'username': username,
        'role': role,
      },
    );
  }

  Future<AdminUserResult> deleteUser(String userId) {
    return _invoke(action: 'delete', payload: {'user_id': userId});
  }

  Future<AdminUserResult> _invoke({
    required String action,
    required Map<String, dynamic> payload,
  }) async {
    final client = _client;
    if (client == null || client.auth.currentSession == null) {
      return AdminUserResult.failure(
        'Admin user backend tidak tersedia dalam mode offline',
        kind: AdminUserFailureKind.offline,
      );
    }

    try {
      final response = await client.functions.invoke(
        'admin-users',
        body: {'action': action, ...payload},
      );

      final data = response.data;
      if (data is Map) {
        final success = data['success'] == true;
        if (success) {
          return AdminUserResult.success(
            userId: data['user_id']?.toString(),
            updatedAt: data['updated_at']?.toString(),
          );
        }
        return AdminUserResult.failure(
          data['error']?.toString() ?? 'Operasi admin user gagal',
        );
      }

      return AdminUserResult.failure('Response admin user tidak valid');
    } on FunctionException catch (e) {
      debugPrint('Admin user function failed: $e');
      if (_isMissingFunction(e)) {
        return AdminUserResult.failure(
          'Edge Function admin-users belum deploy. Operasi pengguna ditunda.',
          kind: AdminUserFailureKind.backendUnavailable,
        );
      }
      // The function answers refusals as JSON {success:false, error:...}
      // with a 4xx/5xx status (e.g. 403 role check, 409 last-admin guard,
      // duplicate email). Surface that message instead of the raw exception.
      final serverMessage = _extractErrorMessage(e.details);
      if (serverMessage != null) {
        return AdminUserResult.failure(serverMessage);
      }
      return AdminUserResult.failure(
        'Admin user backend gagal (HTTP ${e.status}): '
        '${e.reasonPhrase ?? e.details ?? ''}',
      );
    } catch (e) {
      debugPrint('Admin user function failed: $e');
      if (_isNetworkError(e)) {
        return AdminUserResult.failure(
          'Tidak dapat terhubung ke server. Periksa koneksi internet.',
          kind: AdminUserFailureKind.network,
        );
      }
      return AdminUserResult.failure(
        'Admin user backend belum tersedia atau gagal dipanggil: $e',
      );
    }
  }

  String? _extractErrorMessage(dynamic details) {
    if (details is Map) {
      final error = details['error'] ?? details['message'];
      if (error != null && error.toString().trim().isNotEmpty) {
        return error.toString();
      }
    } else if (details is String && details.trim().isNotEmpty) {
      return details;
    }
    return null;
  }

  bool _isNetworkError(Object e) {
    if (e is SocketException || e is TimeoutException) return true;
    // package:http's ClientException (not a direct dependency of this app).
    return e.runtimeType.toString() == 'ClientException' ||
        e.toString().startsWith('ClientException');
  }

  bool _isMissingFunction(FunctionException e) {
    if (e.status == 404) return true;
    final details = e.details;
    if (details is Map && details['code'] == 'NOT_FOUND') return true;
    return e.reasonPhrase?.toLowerCase() == 'not found';
  }
}

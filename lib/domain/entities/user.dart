import 'package:equatable/equatable.dart';

class UserEntity extends Equatable {
  final int? id;
  final String? remoteId;
  final String email;
  final String? username;
  final String? fullName;
  final String role; // admin, ketua, bendahara, sekretaris, viewer
  final int
  syncStatus; // 0: Synced, 1: PendingCreate, 2: PendingUpdate, 3: PendingDelete

  /// The server version this copy was read at; an edit made from it is only
  /// written over that version. Null keeps what the database already has.
  final String? serverVersion;

  const UserEntity({
    this.id,
    this.remoteId,
    required this.email,
    this.username,
    this.fullName,
    this.role = 'viewer',
    this.syncStatus = 1,
    this.serverVersion,
  });

  @override
  List<Object?> get props => [
    id,
    remoteId,
    email,
    username,
    fullName,
    role,
    syncStatus,
    serverVersion,
  ];

  UserEntity copyWith({
    int? id,
    String? remoteId,
    String? email,
    String? username,
    String? fullName,
    String? role,
    int? syncStatus,
    String? serverVersion,
  }) {
    return UserEntity(
      id: id ?? this.id,
      remoteId: remoteId ?? this.remoteId,
      email: email ?? this.email,
      username: username ?? this.username,
      fullName: fullName ?? this.fullName,
      role: role ?? this.role,
      syncStatus: syncStatus ?? this.syncStatus,
      serverVersion: serverVersion ?? this.serverVersion,
    );
  }
}

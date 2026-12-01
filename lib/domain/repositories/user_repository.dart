import 'package:masjid_app/domain/entities/user.dart';

abstract class UserRepository {
  Stream<List<UserEntity>> watchUsers();
  Future<List<UserEntity>> getUsers();

  /// Inserts a user with the sync status carried by [user]: pass `synced` (0)
  /// only when the server already holds the account.
  Future<void> addUser(UserEntity user);

  /// Saves an edit. Pass `synced` (0) only when the server already accepted it;
  /// any other status queues the edit for the next sync.
  Future<void> updateUser(UserEntity user);

  /// Mirrors an account the server just vouched for (login / online signup).
  /// Not a user action: nothing is queued and no audit entry is written.
  Future<void> cacheRemoteUser(UserEntity user);

  Future<void> deleteUser(int id);
  Future<UserEntity?> getUserByRemoteId(String remoteId);
  Future<UserEntity?> getUserByUsername(String username);
  Future<UserEntity?> getUserByEmail(String email);
  Future<UserEntity?> getUserById(int id);
}

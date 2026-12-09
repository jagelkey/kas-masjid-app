import 'package:masjid_app/domain/entities/mosque_profile.dart';

abstract class MosqueProfileRepository {
  Future<MosqueProfile?> getProfile();

  /// Emits the stored profile now and again whenever the row changes
  /// (including when a sync pulls the server copy), or null if none exists.
  Stream<MosqueProfile?> watchProfile();
  Future<void> saveProfile(MosqueProfile profile);
}

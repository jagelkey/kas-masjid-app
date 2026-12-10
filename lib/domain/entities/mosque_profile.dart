import 'package:equatable/equatable.dart';

class MosqueProfile extends Equatable {
  final int? id;
  final String name;
  final String? address;
  final String? logoPath;
  final String? logoUrl;

  const MosqueProfile({
    this.id,
    required this.name,
    this.address,
    this.logoPath,
    this.logoUrl,
  });

  /// The stand-in shown before any profile exists locally (fresh install,
  /// before the first pull). Never print it on reports or push it over the
  /// server's real profile.
  bool get isPlaceholder =>
      id == null &&
      name == ProfilePlaceholder.name &&
      (address == null || address == ProfilePlaceholder.address);

  @override
  List<Object?> get props => [id, name, address, logoPath, logoUrl];
}

abstract final class ProfilePlaceholder {
  static const name = 'Nama Masjid';
  static const address = 'Alamat Masjid';
  static const profile = MosqueProfile(name: name, address: address);
}

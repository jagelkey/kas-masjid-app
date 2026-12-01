import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:equatable/equatable.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/domain/entities/mosque_profile.dart';
import 'package:masjid_app/domain/repositories/mosque_profile_repository.dart';

// Events
abstract class ProfileEvent extends Equatable {
  const ProfileEvent();
  @override
  List<Object?> get props => [];
}

class LoadProfile extends ProfileEvent {}

class SaveProfile extends ProfileEvent {
  final MosqueProfile profile;
  const SaveProfile(this.profile);
  @override
  List<Object?> get props => [profile];
}

// States
abstract class ProfileState extends Equatable {
  const ProfileState();
  @override
  List<Object?> get props => [];
}

class ProfileInitial extends ProfileState {}

class ProfileLoading extends ProfileState {}

class ProfileLoaded extends ProfileState {
  final MosqueProfile profile;
  final bool isSaving;
  const ProfileLoaded(this.profile, {this.isSaving = false});
  @override
  List<Object?> get props => [profile, isSaving];
}

class ProfileOperationFailure extends ProfileLoaded {
  final String operationMessage;
  final Object _occurrence = Object();
  ProfileOperationFailure(super.profile, this.operationMessage);
  @override
  List<Object?> get props => [
    profile,
    isSaving,
    operationMessage,
    _occurrence,
  ];
}

class ProfileError extends ProfileState {
  final String message;
  const ProfileError(this.message);
  @override
  List<Object?> get props => [message];
}

// Bloc
@injectable
class ProfileBloc extends Bloc<ProfileEvent, ProfileState> {
  final MosqueProfileRepository _repository;

  /// Shown until a profile exists. It has no id, which is how screens and
  /// reports tell it apart from real data.
  static const emptyProfile = MosqueProfile(name: 'Profil masjid belum diisi');

  ProfileBloc(this._repository) : super(ProfileInitial()) {
    on<LoadProfile>(_onLoadProfile, transformer: restartable());
    on<SaveProfile>(_onSaveProfile);
  }

  Future<void> _onLoadProfile(
    LoadProfile event,
    Emitter<ProfileState> emit,
  ) async {
    emit(ProfileLoading());
    // A subscription, not a one-off read: the profile usually arrives from the
    // first sync, well after this bloc was created.
    await emit.forEach<MosqueProfile?>(
      _repository.watchProfile(),
      onData: (profile) => ProfileLoaded(profile ?? emptyProfile),
      onError: (e, s) => ProfileError(e.toString()),
    );
  }

  Future<void> _onSaveProfile(
    SaveProfile event,
    Emitter<ProfileState> emit,
  ) async {
    final current = state;
    final previous = current is ProfileLoaded ? current.profile : null;
    if (previous != null) {
      emit(ProfileLoaded(event.profile, isSaving: true));
    } else {
      emit(ProfileLoading());
    }

    try {
      await _repository.saveProfile(event.profile);
      final saved = await _repository.getProfile();
      emit(ProfileLoaded(saved ?? event.profile));
    } catch (e) {
      if (previous != null) {
        emit(ProfileOperationFailure(previous, e.toString()));
      } else {
        emit(ProfileError(e.toString()));
      }
    }
  }
}

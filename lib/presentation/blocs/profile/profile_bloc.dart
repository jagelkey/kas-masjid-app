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

int _profileOperationSeq = 0;

class ProfileOperationFailure extends ProfileLoaded {
  final String operationMessage;
  // Distinct per failure so two identical failures in a row both surface.
  final int operationId = ++_profileOperationSeq;
  ProfileOperationFailure(super.profile, this.operationMessage);
  @override
  List<Object?> get props => [profile, isSaving, operationMessage, operationId];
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

  static const _placeholder = MosqueProfile(
    name: 'Nama Masjid',
    address: 'Alamat Masjid',
  );

  ProfileBloc(this._repository) : super(ProfileInitial()) {
    on<LoadProfile>(_onLoadProfile, transformer: restartable());
    on<SaveProfile>(_onSaveProfile);
  }

  // Subscribes to the local profile row instead of reading it once. The bloc
  // is created at app start -- typically before the first sync has pulled
  // the real profile -- so a one-shot read left settings (and PDF headers)
  // on the placeholder until restart, and saving from there sent a null logo.
  Future<void> _onLoadProfile(
    LoadProfile event,
    Emitter<ProfileState> emit,
  ) async {
    emit(ProfileLoading());
    await emit.forEach<MosqueProfile?>(
      _repository.watchProfile(),
      onData: (profile) {
        final current = state;
        // Keep the saving indicator while a save is in flight.
        final isSaving = current is ProfileLoaded && current.isSaving;
        return ProfileLoaded(profile ?? _placeholder, isSaving: isSaving);
      },
      onError: (e, _) => ProfileError(e.toString()),
    );
  }

  Future<void> _onSaveProfile(
    SaveProfile event,
    Emitter<ProfileState> emit,
  ) async {
    if (state is ProfileLoaded) {
      emit(ProfileLoaded(event.profile, isSaving: true));
    } else {
      emit(ProfileLoading());
    }

    try {
      await _repository.saveProfile(event.profile);
      // Re-read rather than echo event.profile: the repository may have kept
      // fields the caller left empty (e.g. the stored logo).
      final saved = await _repository.getProfile();
      emit(ProfileLoaded(saved ?? event.profile, isSaving: false));
    } catch (e) {
      if (state is ProfileLoaded) {
        emit(
          ProfileOperationFailure(
            (state as ProfileLoaded).profile,
            e.toString().replaceFirst('Exception: ', ''),
          ),
        );
      } else {
        emit(ProfileError(e.toString()));
      }
    }
  }
}

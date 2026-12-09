import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:equatable/equatable.dart';
import 'package:injectable/injectable.dart';
import 'package:masjid_app/domain/entities/activity.dart';
import 'package:masjid_app/domain/repositories/activity_repository.dart';

// Events
abstract class ActivityEvent extends Equatable {
  const ActivityEvent();
  @override
  List<Object?> get props => [];
}

class LoadActivities extends ActivityEvent {}

class AddActivityEvent extends ActivityEvent {
  final Activity activity;
  const AddActivityEvent(this.activity);
  @override
  List<Object?> get props => [activity];
}

class UpdateActivityEvent extends ActivityEvent {
  final Activity activity;
  const UpdateActivityEvent(this.activity);
  @override
  List<Object?> get props => [activity];
}

class DeleteActivityEvent extends ActivityEvent {
  final int id;
  const DeleteActivityEvent(this.id);
  @override
  List<Object?> get props => [id];
}

class ActivitiesUpdated extends ActivityEvent {
  final List<Activity> activities;
  const ActivitiesUpdated(this.activities);
  @override
  List<Object?> get props => [activities];
}

// States
abstract class ActivityState extends Equatable {
  const ActivityState();
  @override
  List<Object?> get props => [];
}

class ActivityInitial extends ActivityState {}

class ActivityLoading extends ActivityState {}

class ActivityLoaded extends ActivityState {
  final List<Activity> activities;
  const ActivityLoaded(this.activities);
  @override
  List<Object?> get props => [activities];
}

/// Monotonic id so two identical results in a row are still distinct states
/// (Equatable would otherwise swallow the second one and leave the form's
/// save button spinning forever).
int _activityOperationSeq = 0;

class ActivityOperationFailure extends ActivityLoaded {
  final String operationMessage;
  final int operationId = ++_activityOperationSeq;
  ActivityOperationFailure(super.activities, this.operationMessage);
  @override
  List<Object?> get props => [activities, operationMessage, operationId];
}

class ActivityOperationSuccess extends ActivityLoaded {
  final String operationMessage;
  final int operationId = ++_activityOperationSeq;
  ActivityOperationSuccess(super.activities, this.operationMessage);
  @override
  List<Object?> get props => [activities, operationMessage, operationId];
}

class ActivityError extends ActivityState {
  final String message;
  const ActivityError(this.message);
  @override
  List<Object?> get props => [message];
}

// Bloc
@injectable
class ActivityBloc extends Bloc<ActivityEvent, ActivityState> {
  final ActivityRepository _repository;

  ActivityBloc(this._repository) : super(ActivityInitial()) {
    on<LoadActivities>(_onLoadActivities, transformer: restartable());
    // droppable(): a double-tap must not create two activities.
    on<AddActivityEvent>(_onAddActivity, transformer: droppable());
    on<UpdateActivityEvent>(_onUpdateActivity, transformer: droppable());
    on<DeleteActivityEvent>(_onDeleteActivity, transformer: droppable());
  }

  Future<void> _onLoadActivities(
    LoadActivities event,
    Emitter<ActivityState> emit,
  ) async {
    emit(ActivityLoading());
    await emit.forEach<List<Activity>>(
      _repository.watchActivities(),
      onData: (activities) => ActivityLoaded(activities),
      onError: (e, s) =>
          ActivityError('Gagal memuat kegiatan: ${e.toString()}'),
    );
  }

  Future<void> _onAddActivity(
    AddActivityEvent event,
    Emitter<ActivityState> emit,
  ) => _runOperation(
    emit,
    () => _repository.addActivity(event.activity),
    'Kegiatan berhasil ditambahkan',
    'Gagal menambah kegiatan',
  );

  Future<void> _onUpdateActivity(
    UpdateActivityEvent event,
    Emitter<ActivityState> emit,
  ) => _runOperation(
    emit,
    () => _repository.updateActivity(event.activity),
    'Kegiatan berhasil diupdate',
    'Gagal mengupdate kegiatan',
  );

  Future<void> _onDeleteActivity(
    DeleteActivityEvent event,
    Emitter<ActivityState> emit,
  ) => _runOperation(
    emit,
    () => _repository.deleteActivity(event.id),
    'Kegiatan berhasil dihapus',
    'Gagal menghapus kegiatan',
  );

  /// Always emits a result -- also when the list is in [ActivityError] --
  /// so a form waiting for it never spins forever.
  Future<void> _runOperation(
    Emitter<ActivityState> emit,
    Future<void> Function() operation,
    String successMessage,
    String failurePrefix,
  ) async {
    List<Activity> current() {
      final s = state;
      return s is ActivityLoaded ? s.activities : const [];
    }

    try {
      await operation();
      emit(ActivityOperationSuccess(current(), successMessage));
    } catch (e) {
      final message = e.toString().replaceFirst('Exception: ', '');
      emit(ActivityOperationFailure(current(), '$failurePrefix: $message'));
    }
  }
}

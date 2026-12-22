import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:masjid_app/domain/entities/transaction.dart' as domain_status;
import 'package:masjid_app/domain/entities/activity.dart';
import 'package:masjid_app/presentation/blocs/activity/activity_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

class ActivityFormPage extends StatefulWidget {
  final Activity? activity;
  const ActivityFormPage({super.key, this.activity});

  @override
  State<ActivityFormPage> createState() => _ActivityFormPageState();
}

class _ActivityFormPageState extends State<ActivityFormPage> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _titleController;
  late TextEditingController _descriptionController;
  late TextEditingController _picController;
  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;
  late String _selectedType;
  bool _isSubmitting = false;

  final List<String> _types = [
    'Pengajian',
    'Sholat Jumat',
    'Kajian Rutin',
    'Acara Khusus',
    'Lainnya',
  ];

  @override
  void initState() {
    super.initState();
    final activity = widget.activity;
    _titleController = TextEditingController(text: activity?.title ?? '');
    _descriptionController = TextEditingController(
      text: activity?.description ?? '',
    );
    _picController = TextEditingController(text: activity?.picName ?? '');

    if (activity != null) {
      _selectedDate = activity.date;
      _selectedTime = TimeOfDay.fromDateTime(activity.date);
      _selectedType = activity.type;
    } else {
      _selectedDate = DateTime.now();
      _selectedTime = TimeOfDay.now();
      _selectedType = 'Pengajian';
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _picController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
    );
    if (date != null) setState(() => _selectedDate = date);
  }

  Future<void> _pickTime() async {
    final time = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
    );
    if (time != null) setState(() => _selectedTime = time);
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.activity != null;
    final compact = AppSize.of(context).isCompact;
    return BlocListener<ActivityBloc, ActivityState>(
      listener: (context, state) {
        // Only results of THIS form's save.
        if (!_isSubmitting) return;
        if (state is ActivityOperationSuccess) {
          showAppMessage(context, state.operationMessage);
          if (mounted) AppPage.goBack(context, '/activities');
        } else if (state is ActivityOperationFailure) {
          setState(() => _isSubmitting = false);
          showAppMessage(context, state.operationMessage, error: true);
        }
      },
      child: Form(
        key: _formKey,
        child: AppPage(
          title: editing ? 'Ubah kegiatan' : 'Tambah kegiatan',
          backTo: '/activities',
          maxWidth: 720,
          bottomBar: AppFormBar(
            label: editing ? 'Simpan perubahan' : 'Simpan kegiatan',
            busy: _isSubmitting,
            onPressed: _submit,
            onCancel: () => AppPage.goBack(context, '/activities'),
          ),
          slivers: (context, width) => [
            sliverBox(
              AppFormCard(
                children: [
                  AppTextField(
                    label: 'Nama kegiatan',
                    controller: _titleController,
                    textCapitalization: TextCapitalization.words,
                    validator: (v) =>
                        v!.isEmpty ? 'Nama kegiatan wajib diisi' : null,
                  ),
                  AppChipsField<String>(
                    label: 'Jenis kegiatan',
                    options: [
                      for (final type in _types) AppOption(type, type),
                      // An older record can carry a type no longer offered.
                      if (!_types.contains(_selectedType))
                        AppOption(_selectedType, _selectedType),
                    ],
                    value: _selectedType,
                    onChanged: (value) => setState(() => _selectedType = value),
                  ),
                  AppColumns(
                    width: width,
                    breakpoint: 320,
                    gap: 12,
                    leftFlex: 3,
                    rightFlex: 2,
                    left: [
                      AppPickerField(
                        label: 'Tanggal',
                        value: compact
                            ? shortDate(_selectedDate)
                            : fullDate(_selectedDate),
                        onTap: _pickDate,
                      ),
                    ],
                    right: [
                      AppPickerField(
                        label: 'Jam',
                        value: _selectedTime.format(context),
                        icon: Icons.schedule_rounded,
                        onTap: _pickTime,
                      ),
                    ],
                  ),
                  AppTextField(
                    label: 'Penanggung jawab',
                    optional: true,
                    controller: _picController,
                    icon: Icons.person_outline_rounded,
                    textCapitalization: TextCapitalization.words,
                  ),
                  AppTextField(
                    label: 'Deskripsi',
                    optional: true,
                    controller: _descriptionController,
                    maxLines: 4,
                    textCapitalization: TextCapitalization.sentences,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _submit() {
    if (_isSubmitting) return;
    if (validateForm(_formKey)) {
      setState(() => _isSubmitting = true);
      final dateTime = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _selectedTime.hour,
        _selectedTime.minute,
      );

      final activity = Activity(
        id: widget.activity?.id,
        remoteId: widget.activity?.remoteId,
        syncStatus:
            widget.activity?.syncStatus ??
            domain_status.SyncStatus.pendingCreate,
        title: _titleController.text,
        type: _selectedType,
        date: dateTime,
        picName: _picController.text.trim().isEmpty
            ? null
            : _picController.text.trim(),
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
      );

      if (widget.activity == null) {
        context.read<ActivityBloc>().add(AddActivityEvent(activity));
      } else {
        context.read<ActivityBloc>().add(UpdateActivityEvent(activity));
      }
    }
  }
}

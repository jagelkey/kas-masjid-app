import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

class QurbanParticipantFormPage extends StatefulWidget {
  final QurbanParticipant? participant;

  const QurbanParticipantFormPage({super.key, this.participant});

  @override
  State<QurbanParticipantFormPage> createState() =>
      _QurbanParticipantFormPageState();
}

class _QurbanParticipantFormPageState extends State<QurbanParticipantFormPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _addressController;
  late final TextEditingController _notesController;
  late final TextEditingController _amountController;
  late DateTime _startMonth;
  int? _selectedPackageId;

  /// "Nominal lain" was chosen: don't jump back to a package that happens to
  /// have the same amount.
  bool _customAmount = false;
  List<QurbanPackage> _packages = const [];
  bool _submitted = false;

  @override
  void initState() {
    super.initState();
    final participant = widget.participant;
    _nameController = TextEditingController(text: participant?.name ?? '');
    _phoneController = TextEditingController(text: participant?.phone ?? '');
    _addressController = TextEditingController(
      text: participant?.address ?? '',
    );
    _notesController = TextEditingController(text: participant?.notes ?? '');
    _amountController = TextEditingController(
      text: rupiahInputText(participant?.monthlyAmount ?? 250000),
    );
    final now = DateTime.now();
    _startMonth = participant?.startMonth ?? DateTime(now.year, now.month);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _notesController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  /// Offered packages: active ones, minus any that disappeared while the form
  /// was open. Preselects the one that matches the current amount.
  void _syncPackages(QurbanState state) {
    _packages = state is QurbanLoaded
        ? state.packages.where((p) => p.isActive && p.id != null).toList()
        : const [];
    if (_selectedPackageId != null && _selectedPackage == null) {
      _selectedPackageId = null;
    }
    if (_selectedPackageId != null || _customAmount) return;
    final amount = parseRupiah(_amountController.text);
    for (final package in _packages) {
      if (package.monthlyAmount == amount) {
        _selectedPackageId = package.id;
        return;
      }
    }
  }

  QurbanPackage? get _selectedPackage {
    for (final package in _packages) {
      if (package.id == _selectedPackageId) return package;
    }
    return null;
  }

  double? get _monthlyAmount =>
      _selectedPackage?.monthlyAmount ?? parseRupiah(_amountController.text);

  int get _totalMonths => widget.participant?.totalMonths ?? 10;

  @override
  Widget build(BuildContext context) {
    final editing = widget.participant != null;
    return BlocConsumer<QurbanBloc, QurbanState>(
      listener: (context, state) {
        // Only results of THIS form's save.
        if (!_submitted) return;
        if (state is QurbanOperationSuccess) {
          showAppMessage(context, state.operationMessage);
          AppPage.goBack(context, '/qurban');
        } else if (state is QurbanOperationFailure) {
          setState(() => _submitted = false);
          showAppMessage(context, state.operationMessage, error: true);
        }
      },
      builder: (context, state) {
        _syncPackages(state);
        return Form(
          key: _formKey,
          child: AppPage(
            title: editing ? 'Ubah peserta' : 'Tambah peserta',
            backTo: '/qurban',
            maxWidth: 1040,
            bottomBar: AppFormBar(
              label: editing ? 'Simpan perubahan' : 'Simpan peserta',
              busy: _submitted,
              onPressed: _submit,
              onCancel: () => AppPage.goBack(context, '/qurban'),
            ),
            slivers: (context, width) => [
              sliverBox(
                AppColumns(
                  width: width,
                  gap: width < 640 ? 16 : 20,
                  left: [_buildPersonCard()],
                  right: [_buildPlanCard()],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPersonCard() => AppCard(
    child: AppStack(
      gap: 18,
      children: [
        const _Heading('Data peserta'),
        AppTextField(
          label: 'Nama peserta',
          controller: _nameController,
          icon: Icons.person_outline_rounded,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          validator: (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Nama peserta wajib diisi';
            }
            if (value.trim().length < 3) return 'Nama minimal 3 karakter';
            return null;
          },
        ),
        AppTextField(
          label: 'Nomor HP',
          optional: true,
          controller: _phoneController,
          icon: Icons.phone_outlined,
          keyboardType: TextInputType.phone,
          textInputAction: TextInputAction.next,
        ),
        AppTextField(
          label: 'Alamat',
          optional: true,
          controller: _addressController,
          icon: Icons.location_on_outlined,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
        ),
        AppTextField(
          label: 'Catatan',
          optional: true,
          controller: _notesController,
          maxLines: 2,
          textCapitalization: TextCapitalization.sentences,
        ),
      ],
    ),
  );

  Widget _buildPlanCard() {
    final custom = _selectedPackageId == null;
    return AppCard(
      child: AppStack(
        gap: 18,
        children: [
          const _Heading('Cicilan'),
          if (_packages.isNotEmpty)
            AppLabeled(
              label: 'Paket cicilan',
              gap: 8,
              child: AppStack(
                gap: 8,
                children: [
                  for (final package in _packages)
                    AppRadioTile(
                      label: package.name,
                      trailing:
                          '${formatNumber(package.monthlyAmount)} / bulan',
                      selected: package.id == _selectedPackageId,
                      onTap: () => setState(() {
                        _selectedPackageId = package.id;
                        _customAmount = false;
                        _amountController.text = rupiahInputText(
                          package.monthlyAmount,
                        );
                      }),
                    ),
                  AppRadioTile(
                    label: 'Nominal lain',
                    trailing: 'Isi sendiri',
                    selected: custom,
                    onTap: () => setState(() {
                      _selectedPackageId = null;
                      _customAmount = true;
                    }),
                  ),
                ],
              ),
            ),
          if (custom)
            AppTextField(
              label: 'Nominal per bulan',
              controller: _amountController,
              prefixText: 'Rp',
              keyboardType: TextInputType.number,
              inputFormatters: const [RupiahInputFormatter(allowDecimal: true)],
              validator: (value) {
                final amount = parseRupiah(value);
                if (amount == null || amount <= 0) {
                  return 'Nominal wajib lebih dari 0';
                }
                if (amount > 50000000) {
                  return 'Nominal cicilan bulanan terlalu besar, periksa kembali';
                }
                return null;
              },
            ),
          ValueListenableBuilder(
            valueListenable: _amountController,
            builder: (context, _, _) {
              final end = DateTime(
                _startMonth.year,
                _startMonth.month + _totalMonths - 1,
              );
              final amount = _monthlyAmount;
              return AppPickerField(
                label: 'Bulan mulai',
                value: monthYear(_startMonth),
                icon: Icons.calendar_month_outlined,
                help:
                    'Selesai ${monthYear(end)}, $_totalMonths kali cicilan.'
                    '${amount == null ? '' : ' Total ${formatRupiah(amount * _totalMonths)}'}',
                onTap: _pickStartMonth,
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _pickStartMonth() async {
    final picked = await showAppOverlay<DateTime>(
      context,
      title: 'Bulan mulai',
      maxWidth: 420,
      body: (_) => _MonthPicker(selected: _startMonth),
    );
    if (picked != null) setState(() => _startMonth = picked);
  }

  void _submit() {
    if (_submitted || !validateForm(_formKey)) return;
    final amount = _monthlyAmount;
    if (amount == null) return;
    setState(() => _submitted = true);

    final participant = QurbanParticipant(
      id: widget.participant?.id,
      remoteId: widget.participant?.remoteId,
      name: _nameController.text.trim(),
      phone: _phoneController.text.trim(),
      address: _addressController.text.trim(),
      notes: _notesController.text.trim(),
      startMonth: DateTime(_startMonth.year, _startMonth.month),
      monthlyAmount: amount,
      totalMonths: _totalMonths,
      syncStatus: widget.participant?.syncStatus ?? SyncStatus.pendingCreate,
    );

    if (widget.participant == null) {
      context.read<QurbanBloc>().add(AddQurbanParticipant(participant));
    } else {
      context.read<QurbanBloc>().add(UpdateQurbanParticipant(participant));
    }
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Semantics(header: true, child: Text(text, style: AppFonts.heading(17)));
}

/// Twelve months of one year; a day picker would ask for a day that is then
/// thrown away.
class _MonthPicker extends StatefulWidget {
  const _MonthPicker({required this.selected});

  final DateTime selected;

  @override
  State<_MonthPicker> createState() => _MonthPickerState();
}

class _MonthPickerState extends State<_MonthPicker> {
  static const _firstYear = 2020;
  static const _lastYear = 2035;

  late int _year = widget.selected.year.clamp(_firstYear, _lastYear);

  @override
  Widget build(BuildContext context) => AppStack(
    gap: 12,
    children: [
      Row(
        children: [
          IconButton(
            tooltip: 'Tahun sebelumnya',
            icon: const Icon(Icons.chevron_left_rounded),
            onPressed: _year <= _firstYear
                ? null
                : () => setState(() => _year--),
          ),
          Expanded(
            child: Text(
              '$_year',
              textAlign: TextAlign.center,
              style: AppFonts.heading(18),
            ),
          ),
          IconButton(
            tooltip: 'Tahun berikutnya',
            icon: const Icon(Icons.chevron_right_rounded),
            onPressed: _year >= _lastYear
                ? null
                : () => setState(() => _year++),
          ),
        ],
      ),
      for (var row = 0; row < 4; row++)
        Row(
          children: [
            for (var column = 0; column < 3; column++) ...[
              if (column > 0) const SizedBox(width: 8),
              Expanded(child: _month(row * 3 + column + 1)),
            ],
          ],
        ),
    ],
  );

  Widget _month(int month) {
    final date = DateTime(_year, month);
    final selected =
        widget.selected.year == _year && widget.selected.month == month;
    void choose() => Navigator.of(context).pop(date);
    final label = Text(monthShort(date));
    const style = ButtonStyle(
      padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4)),
    );
    return Semantics(
      label: monthYear(date),
      excludeSemantics: true,
      button: true,
      selected: selected,
      child: selected
          ? FilledButton(onPressed: choose, style: style, child: label)
          : OutlinedButton(onPressed: choose, style: style, child: label),
    );
  }
}

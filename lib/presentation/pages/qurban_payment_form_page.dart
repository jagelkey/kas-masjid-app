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
import 'package:masjid_app/presentation/widgets/qurban_widgets.dart';

class QurbanPaymentFormArgs {
  final QurbanParticipant participant;
  final QurbanPayment? payment;

  const QurbanPaymentFormArgs({required this.participant, this.payment});
}

class QurbanPaymentFormPage extends StatefulWidget {
  final QurbanParticipant participant;
  final QurbanPayment? payment;

  const QurbanPaymentFormPage({
    super.key,
    required this.participant,
    this.payment,
  });

  @override
  State<QurbanPaymentFormPage> createState() => _QurbanPaymentFormPageState();
}

class _QurbanPaymentFormPageState extends State<QurbanPaymentFormPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountController;
  late final TextEditingController _noteController;
  late DateTime _paymentDate;
  bool _submitted = false;

  @override
  void initState() {
    super.initState();
    final payment = widget.payment;
    var initialAmount = payment?.amount ?? widget.participant.monthlyAmount;
    if (payment == null) {
      // Don't prefill a full installment when less than that is left -- it
      // would be rejected as an overpayment on save.
      final maxAllowed = _maxAllowedAmount(context.read<QurbanBloc>().state);
      if (maxAllowed != null && maxAllowed > 0 && maxAllowed < initialAmount) {
        initialAmount = maxAllowed.floorToDouble();
      }
    }
    _amountController = TextEditingController(
      text: rupiahInputText(initialAmount),
    );
    _noteController = TextEditingController(text: payment?.note ?? '');
    final now = DateTime.now();
    _paymentDate =
        payment?.paymentDate ?? DateTime(now.year, now.month, now.day);
  }

  QurbanParticipantProgress? _progress(QurbanState state) {
    if (state is! QurbanLoaded) return null;
    for (final p in state.progress) {
      if (p.participant.id == widget.participant.id) return p;
    }
    return null;
  }

  /// Remaining balance this payment may cover: target minus everything
  /// already paid, not counting this payment's old amount when editing.
  /// Mirrors QurbanRepositoryImpl._ensureWithinRemaining. Null when the
  /// participant's progress isn't loaded (the repository still enforces it).
  double? _maxAllowedAmount(QurbanState state) {
    final progress = _progress(state);
    if (progress == null) return null;
    final editingId = widget.payment?.id;
    final paidExcludingThis = progress.payments
        .where((p) => editingId == null || p.id != editingId)
        .fold<double>(0, (sum, p) => sum + p.amount);
    return progress.targetAmount - paidExcludingThis;
  }

  @override
  void dispose() {
    _amountController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  String? _validateAmount(String? value) {
    final amount = parseRupiah(value);
    if (amount == null || amount <= 0) return 'Nominal wajib lebih dari 0';
    if (amount > 1000000000) {
      return 'Nominal terlalu besar, periksa kembali angkanya';
    }
    final maxAllowed = _maxAllowedAmount(context.read<QurbanBloc>().state);
    if (maxAllowed != null && amount > maxAllowed + 0.005) {
      if (maxAllowed <= 0.005) return 'Peserta sudah lunas';
      return 'Melebihi sisa tagihan (sisa ${formatRupiah(maxAllowed)})';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.payment != null;
    final expanded = AppSize.of(context).isExpanded;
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
        final info = _InfoCard(
          participant: widget.participant,
          progress: _progress(state),
          packages: state is QurbanLoaded ? state.packages : const [],
        );
        final fields = AppFormCard(
          padding: expanded ? 28 : 24,
          children: _fields(state),
        );
        return Form(
          key: _formKey,
          child: AppPage(
            title: editing ? 'Ubah pembayaran' : 'Catat pembayaran',
            backTo: '/qurban',
            maxWidth: expanded ? 1040 : 720,
            bottomBar: AppFormBar(
              label: editing ? 'Simpan perubahan' : 'Simpan pembayaran',
              busy: _submitted,
              onPressed: _submit,
              onCancel: () => AppPage.goBack(context, '/qurban'),
            ),
            slivers: (context, width) => [
              sliverBox(
                expanded && width >= 760
                    ? AppColumns(
                        width: width,
                        leftFlex: 3,
                        rightFlex: 2,
                        gap: 24,
                        left: [fields],
                        right: [info],
                      )
                    : AppStack(gap: 20, children: [info, fields]),
              ),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _fields(QurbanState state) {
    final quick = _quickAmounts(state);
    return [
      ValueListenableBuilder(
        valueListenable: _amountController,
        builder: (context, value, _) => AppStack(
          gap: 20,
          children: [
            AppTextField(
              label: 'Nominal pembayaran',
              controller: _amountController,
              big: true,
              prefixText: 'Rp',
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: const [RupiahInputFormatter(allowDecimal: true)],
              help: terbilang(parseRupiah(value.text)),
              validator: _validateAmount,
            ),
            if (quick.isNotEmpty)
              AppLabeled(
                label: 'Isi cepat',
                gap: 8,
                child: AppChoiceChips<double?>(
                  options: quick,
                  value: parseRupiah(value.text),
                  onChanged: (amount) =>
                      _amountController.text = rupiahInputText(amount!),
                ),
              ),
          ],
        ),
      ),
      AppPickerField(
        label: 'Tanggal pembayaran',
        value: fullDate(_paymentDate),
        onTap: _pickPaymentDate,
      ),
      AppTextField(
        label: 'Catatan',
        optional: true,
        controller: _noteController,
        hint: 'Contoh: titip lewat bendahara',
        maxLines: 2,
        textCapitalization: TextCapitalization.sentences,
      ),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 20,
            color: AppColors.teal,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Pembayaran otomatis tercatat sebagai pemasukan kas.',
              style: AppFonts.body(14, color: AppColors.muted),
            ),
          ),
        ],
      ),
    ];
  }

  /// Amounts most payments are for. Only for new payments: when editing, what
  /// is owed depends on the very payment being changed.
  List<AppOption<double?>> _quickAmounts(QurbanState state) {
    final progress = _progress(state);
    if (widget.payment != null || progress == null) return const [];
    final remaining = progress.remainingAmount;
    final options = <double, String>{};
    void offer(double amount, String label) {
      if (amount <= 0 || amount > remaining) return;
      options.putIfAbsent(amount, () => '$label, ${formatNumber(amount)}');
    }

    offer(widget.participant.monthlyAmount, '1 bulan');
    offer(progress.arrearsAmount, 'Lunasi tunggakan');
    offer(remaining, 'Lunasi semua');
    return [
      for (final MapEntry(:key, :value) in options.entries)
        AppOption<double?>(key, value),
    ];
  }

  Future<void> _pickPaymentDate() async {
    // No future dates: the cash balance ignores future-dated income, so a
    // payment dated ahead would count for the participant but not the kas.
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _paymentDate.isAfter(now) ? now : _paymentDate,
      firstDate: DateTime(2020),
      lastDate: now,
    );
    if (picked != null) {
      setState(() => _paymentDate = picked);
    }
  }

  void _submit() {
    if (_submitted || !validateForm(_formKey)) return;
    final amount = parseRupiah(_amountController.text);
    if (amount == null) return;
    setState(() => _submitted = true);

    final payment = QurbanPayment(
      id: widget.payment?.id,
      remoteId: widget.payment?.remoteId,
      participantId: widget.participant.id!,
      transactionId: widget.payment?.transactionId,
      amount: amount,
      paymentDate: _paymentDate,
      note: _noteController.text.trim(),
      syncStatus: widget.payment?.syncStatus ?? SyncStatus.pendingCreate,
    );

    if (widget.payment == null) {
      context.read<QurbanBloc>().add(AddQurbanPayment(payment));
    } else {
      context.read<QurbanBloc>().add(UpdateQurbanPayment(payment));
    }
  }
}

/// Who is paying and what they still owe.
class _InfoCard extends StatelessWidget {
  const _InfoCard({
    required this.participant,
    required this.progress,
    required this.packages,
  });

  final QurbanParticipant participant;
  final QurbanParticipantProgress? progress;
  final List<QurbanPackage> packages;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final plan = qurbanPlanName(participant, packages);
    if (p == null) {
      return AppCard(
        padding: const EdgeInsets.all(18),
        child: AppRowText(participant.name, subtitle: plan),
      );
    }
    final months = qurbanMonths(p);
    final paid = months.where((m) => m == QurbanMonth.paid).length;
    final due = months.where((m) => m == QurbanMonth.due).length;
    return AppCard(
      padding: const EdgeInsets.all(18),
      child: AppStack(
        gap: 10,
        children: [
          Row(
            children: [
              AppAvatar(
                participant.name,
                size: 44,
                tone: qurbanStatusInfo(p.status).$2,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AppRowText(
                  participant.name,
                  subtitle: '$plan, $paid dari ${months.length} bulan',
                ),
              ),
              const SizedBox(width: 8),
              QurbanStatusBadge(p.status),
            ],
          ),
          QurbanMonthStrip(p, height: 10),
          Column(
            children: [
              if (p.arrearsAmount > 0)
                AppKeyValue(
                  'Tunggakan $due bulan',
                  formatRupiah(p.arrearsAmount),
                ),
              AppKeyValue(
                'Sisa seluruhnya',
                formatRupiah(p.remainingAmount),
                strong: true,
                last: true,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

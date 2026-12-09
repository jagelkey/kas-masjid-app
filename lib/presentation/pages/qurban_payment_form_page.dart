import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';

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
      text: initialAmount.toStringAsFixed(0),
    );
    _noteController = TextEditingController(text: payment?.note ?? '');
    final now = DateTime.now();
    _paymentDate =
        payment?.paymentDate ?? DateTime(now.year, now.month, now.day);
  }

  static final _rupiah = NumberFormat.currency(
    locale: 'id',
    symbol: 'Rp ',
    decimalDigits: 0,
  );

  /// Remaining balance this payment may cover: target minus everything
  /// already paid, not counting this payment's old amount when editing.
  /// Mirrors QurbanRepositoryImpl._ensureWithinRemaining. Null when the
  /// participant's progress isn't loaded (the repository still enforces it).
  double? _maxAllowedAmount(QurbanState state) {
    if (state is! QurbanLoaded) return null;
    final id = widget.participant.id;
    QurbanParticipantProgress? progress;
    for (final p in state.progress) {
      if (p.participant.id == id) {
        progress = p;
        break;
      }
    }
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

  @override
  Widget build(BuildContext context) {
    return BlocListener<QurbanBloc, QurbanState>(
      listener: (context, state) {
        if (state is QurbanOperationSuccess && _submitted) {
          Navigator.pop(context);
        } else if (state is QurbanOperationFailure) {
          setState(() => _submitted = false);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(state.operationMessage),
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
            );
          }
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.payment == null ? 'Tambah Pembayaran' : 'Edit Pembayaran',
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: Text(widget.participant.name),
                    subtitle: Builder(
                      builder: (context) {
                        final maxAllowed = _maxAllowedAmount(
                          context.watch<QurbanBloc>().state,
                        );
                        final cicilan =
                            'Cicilan ${_rupiah.format(widget.participant.monthlyAmount)}/bulan';
                        return Text(
                          maxAllowed == null
                              ? cicilan
                              : '$cicilan\nSisa tagihan: '
                                    '${_rupiah.format(maxAllowed < 0 ? 0 : maxAllowed)}',
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _amountController,
                  decoration: const InputDecoration(
                    labelText: 'Nominal pembayaran',
                    prefixText: 'Rp ',
                    prefixIcon: Icon(Icons.payments_outlined),
                  ),
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  validator: (value) {
                    final amount = double.tryParse(value ?? '');
                    if (amount == null || amount <= 0) {
                      return 'Nominal wajib lebih dari 0';
                    }
                    if (amount > 1000000000) {
                      return 'Nominal terlalu besar, periksa kembali angkanya';
                    }
                    final maxAllowed = _maxAllowedAmount(
                      context.read<QurbanBloc>().state,
                    );
                    if (maxAllowed != null && amount > maxAllowed + 0.005) {
                      if (maxAllowed <= 0.005) {
                        return 'Peserta sudah lunas';
                      }
                      return 'Melebihi sisa tagihan '
                          '(sisa ${_rupiah.format(maxAllowed)})';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                InkWell(
                  onTap: _pickPaymentDate,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Tanggal pembayaran',
                      prefixIcon: Icon(Icons.event_outlined),
                    ),
                    child: Text(
                      DateFormat('dd MMMM yyyy', 'id_ID').format(_paymentDate),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _noteController,
                  decoration: const InputDecoration(
                    labelText: 'Catatan',
                    prefixIcon: Icon(Icons.notes_outlined),
                  ),
                  maxLines: 2,
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: FilledButton(
                    onPressed: _submitted ? null : _submit,
                    child: _submitted
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            widget.payment == null
                                ? 'Simpan Pembayaran'
                                : 'Update Pembayaran',
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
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
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitted = true);

    final payment = QurbanPayment(
      id: widget.payment?.id,
      remoteId: widget.payment?.remoteId,
      participantId: widget.participant.id!,
      transactionId: widget.payment?.transactionId,
      amount: double.parse(_amountController.text),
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

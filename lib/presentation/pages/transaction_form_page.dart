import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:image_picker/image_picker.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/core/utils/web_image.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/transaction_widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

class TransactionFormPage extends StatefulWidget {
  final Transaction? transaction;
  const TransactionFormPage({super.key, this.transaction});

  @override
  State<TransactionFormPage> createState() => _TransactionFormPageState();
}

class _TransactionFormPageState extends State<TransactionFormPage> {
  final _formKey = GlobalKey<FormState>();
  late TransactionType _type;
  late TextEditingController _amountController;
  late TextEditingController _descriptionController;
  String? _selectedCategory;
  late DateTime _selectedDate;
  List<String> _proofPaths = [];
  List<String> _proofUrls = [];
  bool _isSubmitting = false;

  final List<String> _incomeCategories = [
    'Infaq',
    'Sedekah',
    'Donasi',
    'Wakaf',
    'Lainnya',
  ];
  final List<String> _expenseCategories = [
    'Operasional',
    'Listrik & Air',
    'Kegiatan',
    'Perawatan',
    'Honor',
    'Lainnya',
  ];

  @override
  void initState() {
    super.initState();
    final t = widget.transaction;
    _type = t?.type ?? TransactionType.income;
    _amountController = TextEditingController(
      text: t == null ? '' : rupiahInputText(t.amount),
    );
    _descriptionController = TextEditingController(text: t?.description ?? '');
    _selectedCategory = t?.category;
    final now = DateTime.now();
    _selectedDate = t?.date ?? DateTime(now.year, now.month, now.day);
    _proofPaths = t?.proofPaths != null ? List.from(t!.proofPaths) : [];
    _proofUrls = t?.proofUrls != null ? List.from(t!.proofUrls) : [];
  }

  @override
  void dispose() {
    _amountController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<bool> _checkPermission(Permission permission) async {
    final status = await permission.status;
    if (status.isGranted) {
      return true;
    }

    // Special case for Android 13+ gallery permissions
    if (Platform.isAndroid &&
        permission == Permission.storage &&
        await Permission.photos.status.isGranted) {
      return true;
    }

    final result = await permission.request();
    if (result.isGranted) {
      return true;
    }

    if (Platform.isAndroid &&
        permission == Permission.storage &&
        await Permission.photos.request().isGranted) {
      return true;
    }

    if (result.isPermanentlyDenied) {
      if (!mounted) return false;
      final openSettings = await showAppConfirm(
        context,
        title: 'Izin diperlukan',
        message:
            'Aplikasi perlu izin kamera atau galeri untuk menambahkan foto '
            'bukti. Aktifkan izinnya di pengaturan perangkat.',
        confirmLabel: 'Buka pengaturan',
        danger: false,
      );
      if (openSettings) await openAppSettings();
    }
    return false;
  }

  Future<void> _pickImage(ImageSource source) async {
    final totalImages = _proofPaths.length + _proofUrls.length;
    if (totalImages >= 10) {
      if (mounted) {
        showAppMessage(context, 'Maksimal 10 foto');
      }
      return;
    }

    if (!kIsWeb) {
      final permission = source == ImageSource.camera
          ? Permission.camera
          : Permission.storage;

      if (!await _checkPermission(permission)) {
        return;
      }
    }

    try {
      final picker = ImagePicker();
      // Allow multiple selection only for Gallery
      if (source == ImageSource.gallery) {
        final pickedFiles = await picker.pickMultiImage(
          imageQuality: 70,
          maxWidth: 1024,
        );
        if (pickedFiles.isNotEmpty) {
          for (var picked in pickedFiles) {
            if ((_proofPaths.length + _proofUrls.length) >= 10) break;
            if (kIsWeb) {
              final url = imageDataUrl(
                await picked.readAsBytes(),
                mimeType: picked.mimeType,
              );
              setState(() => _proofPaths.add(url));
            } else {
              await _saveImageLocally(picked.path);
            }
          }
        }
      } else {
        final picked = await picker.pickImage(
          source: source,
          imageQuality: 70,
          maxWidth: 1024,
        );
        if (picked != null) {
          if (kIsWeb) {
            final url = imageDataUrl(
              await picked.readAsBytes(),
              mimeType: picked.mimeType,
            );
            setState(() => _proofPaths.add(url));
          } else {
            await _saveImageLocally(picked.path);
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Gagal mengambil foto: $e'),
            action: SnackBarAction(
              label: 'Coba lagi',
              onPressed: () => _pickImage(source),
            ),
          ),
        );
      }
    }
  }

  Future<void> _saveImageLocally(String sourcePath) async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final fileName =
          'proof_${DateTime.now().millisecondsSinceEpoch}_${p.basename(sourcePath)}';
      final localImage = File('${appDir.path}/transaction_proofs/$fileName');

      if (!await localImage.parent.exists()) {
        await localImage.parent.create(recursive: true);
      }

      await File(sourcePath).copy(localImage.path);

      setState(() {
        _proofPaths.add(localImage.path);
      });
    } catch (e) {
      if (mounted) {
        showAppMessage(context, 'Gagal menyimpan gambar: $e', error: true);
      }
    }
  }

  Future<void> _choosePhotoSource() async {
    final source = await showAppOverlay<ImageSource>(
      context,
      title: 'Tambah foto bukti',
      maxWidth: 420,
      body: (overlay) => AppCardList(
        children: [
          for (final (source, icon, label) in const [
            (ImageSource.camera, Icons.photo_camera_outlined, 'Kamera'),
            (ImageSource.gallery, Icons.photo_library_outlined, 'Galeri'),
          ])
            AppCardListItem(
              onTap: () => Navigator.of(overlay).pop(source),
              child: Row(
                children: [
                  AppIconTile(icon),
                  const SizedBox(width: 12),
                  Expanded(child: AppRowText(label)),
                ],
              ),
            ),
        ],
      ),
    );
    if (source != null) await _pickImage(source);
  }

  void _removeProof(int index) => setState(() {
    if (index < _proofUrls.length) {
      _proofUrls.removeAt(index);
    } else {
      _proofPaths.removeAt(index - _proofUrls.length);
    }
  });

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      // A cash transaction records money that has already moved, so future
      // dates aren't a valid entry -- they used to silently count toward
      // "today's" balance.
      initialDate: _selectedDate.isAfter(now) ? now : _selectedDate,
      firstDate: DateTime(2020),
      lastDate: now,
    );
    if (picked != null) setState(() => _selectedDate = picked);
  }

  String? _validateAmount(String? value) {
    if (value == null || value.isEmpty) return 'Nominal wajib diisi';
    final amount = parseRupiah(value);
    if (amount == null) return 'Format nominal salah';
    if (amount <= 0) return 'Nominal harus lebih dari 0';
    // Sanity ceiling against fat-fingered extra digits -- money is still
    // stored as double with no DB-level bound, so this is the one real
    // backstop today.
    if (amount > 1000000000) {
      return 'Nominal terlalu besar, periksa kembali angkanya';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.transaction != null;
    final expanded = AppSize.of(context).isExpanded;
    return BlocListener<TransactionBloc, TransactionState>(
      listener: (context, state) {
        // The bloc is shared with the list: a delete finishing there must not
        // close this form as if it had been saved.
        if (!_isSubmitting) return;
        if (state is TransactionOperationSuccess) {
          showAppMessage(context, state.operationMessage);
          if (mounted) AppPage.goBack(context, '/transactions');
        } else if (state is TransactionOperationFailure) {
          setState(() => _isSubmitting = false);
          showAppMessage(context, state.operationMessage, error: true);
        }
      },
      child: Form(
        key: _formKey,
        child: AppPage(
          title: editing ? 'Ubah transaksi' : 'Catat transaksi',
          backTo: '/transactions',
          maxWidth: expanded ? 1040 : 720,
          bottomBar: AppFormBar(
            label: editing ? 'Simpan perubahan' : 'Simpan transaksi',
            busy: _isSubmitting,
            onPressed: _submitForm,
            onCancel: () => AppPage.goBack(context, '/transactions'),
          ),
          slivers: (context, width) => [
            sliverBox(
              expanded && width >= 760
                  ? AppColumns(
                      width: width,
                      gap: 24,
                      leftFlex: 2,
                      left: [
                        AppFormCard(
                          padding: 28,
                          children: [
                            ..._mainFields(),
                            _buildDateField(),
                            _buildDescriptionField(),
                          ],
                        ),
                      ],
                      right: [
                        AppCard(
                          padding: const EdgeInsets.all(24),
                          child: _buildProofs(),
                        ),
                        _BalanceAfter(
                          original: widget.transaction,
                          type: _type,
                          amount: _amountController,
                        ),
                      ],
                    )
                  : AppFormCard(
                      children: [
                        ..._mainFields(),
                        AppColumns(
                          width: width,
                          breakpoint: 600,
                          left: [_buildDateField()],
                          right: [_buildDescriptionField()],
                        ),
                        _buildProofs(),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _mainFields() {
    final categories = _type == TransactionType.income
        ? _incomeCategories
        : _expenseCategories;
    final selected = _selectedCategory;
    return [
      AppLabeled(
        label: 'Jenis transaksi',
        child: AppSegmented(
          options: const [
            AppOption(
              TransactionType.income,
              'Pemasukan',
              icon: Icons.south_west_rounded,
            ),
            AppOption(
              TransactionType.expense,
              'Pengeluaran',
              icon: Icons.north_east_rounded,
            ),
          ],
          value: _type,
          onChanged: (type) {
            if (type == _type) return;
            setState(() {
              _type = type;
              _selectedCategory = null;
            });
          },
        ),
      ),
      ValueListenableBuilder(
        valueListenable: _amountController,
        builder: (context, value, _) => AppTextField(
          label: 'Nominal',
          controller: _amountController,
          big: true,
          prefixText: 'Rp',
          autofocus:
              widget.transaction == null && AppSize.of(context).isExpanded,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          // Decimals stay possible: amounts from the server are numeric, and
          // dropping the separator would save them back 100x too large.
          inputFormatters: const [RupiahInputFormatter(allowDecimal: true)],
          help: terbilang(parseRupiah(value.text)),
          validator: _validateAmount,
        ),
      ),
      AppChipsField<String>(
        label: 'Kategori',
        options: [
          for (final category in categories) AppOption(category, category),
          // An older record can carry a category that is no longer offered.
          if (selected != null && !categories.contains(selected))
            AppOption(selected, selected),
        ],
        value: selected,
        onChanged: (value) => setState(() => _selectedCategory = value),
        validator: (value) => value == null ? 'Pilih kategori' : null,
      ),
    ];
  }

  Widget _buildDateField() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    return AppStack(
      gap: 8,
      children: [
        AppPickerField(
          label: 'Tanggal',
          value: fullDate(_selectedDate),
          onTap: _pickDate,
        ),
        AppChoiceChips<DateTime>(
          options: [
            AppOption(today, 'Hari ini'),
            AppOption(yesterday, 'Kemarin'),
          ],
          value: dateOnly(_selectedDate),
          onChanged: (date) => setState(() => _selectedDate = date),
        ),
      ],
    );
  }

  Widget _buildDescriptionField() => AppTextField(
    label: 'Keterangan',
    optional: true,
    controller: _descriptionController,
    hint: 'Contoh: kotak amal Jumat',
    maxLines: 2,
    textCapitalization: TextCapitalization.sentences,
  );

  Widget _buildProofs() {
    final proofs = <Proof>[
      for (final url in _proofUrls) (source: url, remote: true),
      for (final path in _proofPaths) (source: path, remote: false),
    ];
    return AppLabeled(
      label: 'Foto bukti',
      note: '(opsional, ${proofs.length} dari 10)',
      gap: 8,
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (var i = 0; i < proofs.length; i++)
            ProofThumb(
              proof: proofs[i],
              label: 'Bukti ${i + 1}, ketuk untuk memperbesar',
              onTap: () => showProofGallery(context, proofs, initial: i),
              onRemove: () => _removeProof(i),
            ),
          if (proofs.length < 10)
            SizedBox.square(
              dimension: 92,
              child: OutlinedButton(
                onPressed: _choosePhotoSource,
                style: OutlinedButton.styleFrom(padding: EdgeInsets.zero),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.add_a_photo_outlined, size: 24),
                    const SizedBox(height: 4),
                    Text(
                      'Tambah',
                      style: AppFonts.body(
                        14,
                        weight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _submitForm() {
    if (_isSubmitting) return;
    if (validateForm(_formKey)) {
      final amount = parseRupiah(_amountController.text);
      if (amount == null) return;
      setState(() => _isSubmitting = true);

      final transaction = Transaction(
        id: widget.transaction?.id,
        remoteId: widget.transaction?.remoteId ?? const Uuid().v4(),
        type: _type,
        amount: amount,
        category: _selectedCategory!,
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        date: _selectedDate,
        proofPaths: _proofPaths, // Pass the list of local paths
        proofUrls: _proofUrls,
        syncStatus: widget.transaction?.remoteId != null
            ? SyncStatus.pendingUpdate
            : SyncStatus.pendingCreate,
      );

      if (widget.transaction == null) {
        context.read<TransactionBloc>().add(AddTransactionEvent(transaction));
      } else {
        context.read<TransactionBloc>().add(
          UpdateTransactionEvent(transaction),
        );
      }
      // context.pop(); // Di-handle oleh BlocListener
    }
  }
}

/// What the balance becomes, so a wrong type or an extra zero stands out
/// before it is saved.
class _BalanceAfter extends StatelessWidget {
  const _BalanceAfter({
    required this.original,
    required this.type,
    required this.amount,
  });

  final Transaction? original;
  final TransactionType type;
  final TextEditingController amount;

  static double _effect(TransactionType type, double amount) =>
      type == TransactionType.income ? amount : -amount;

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<TransactionBloc, TransactionState>(
        builder: (context, state) {
          if (state is! TransactionLoaded) return const SizedBox.shrink();
          final before = original;
          final balance = state.totalBalance;
          return ValueListenableBuilder(
            valueListenable: amount,
            builder: (context, value, _) {
              final after =
                  balance -
                  (before == null ? 0 : _effect(before.type, before.amount)) +
                  _effect(type, parseRupiah(value.text) ?? 0);
              return Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: AppColors.primarySoft,
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                ),
                child: AppStack(
                  gap: 10,
                  children: [
                    Text(
                      'Saldo setelah disimpan',
                      style: AppFonts.body(15, weight: FontWeight.w600),
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        formatRupiah(after),
                        style: AppFonts.heading(
                          26,
                          color: after < 0 ? AppColors.danger : AppColors.ink,
                        ),
                      ),
                    ),
                    Text(
                      'Saldo sekarang ${formatRupiah(balance)}',
                      style: AppFonts.body(14, color: AppColors.muted),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
}

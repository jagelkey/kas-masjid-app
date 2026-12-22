import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/qurban.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/qurban/qurban_bloc.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';
import 'package:masjid_app/presentation/widgets/qurban_widgets.dart';

class QurbanPackageSettingsPage extends StatelessWidget {
  const QurbanPackageSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    void add() => _openForm(context);
    return BlocConsumer<QurbanBloc, QurbanState>(
      listener: showQurbanResult,
      builder: (context, state) => AppPage(
        title: 'Paket cicilan',
        backTo: '/qurban',
        maxWidth: 960,
        actions: [
          FilledButton.icon(
            onPressed: add,
            icon: const Icon(Icons.add_rounded, size: 20),
            label: const Text('Tambah paket'),
          ),
        ],
        fab: FloatingActionButton.extended(
          onPressed: add,
          icon: const Icon(Icons.add_rounded),
          label: const Text('Paket'),
        ),
        slivers: (context, width) => switch (state) {
          QurbanLoaded() when state.packages.isEmpty => [
            sliverFill(
              AppEmptyState(
                icon: Icons.sell_outlined,
                title: 'Belum ada paket cicilan',
                message:
                    'Paket mempercepat pendaftaran: nominal per bulan terisi '
                    'otomatis.',
                action: FilledButton.icon(
                  onPressed: add,
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: const Text('Tambah paket'),
                ),
              ),
            ),
          ],
          QurbanLoaded() => _content(context, state, width),
          QurbanError() => [
            sliverFill(
              AppErrorState(
                title: 'Paket belum bisa dimuat',
                message: state.message,
                onRetry: () => context.read<QurbanBloc>().add(LoadQurban()),
              ),
            ),
          ],
          _ => [sliverBox(const AppSkeleton(rows: 4))],
        },
      ),
    );
  }

  List<Widget> _content(
    BuildContext context,
    QurbanLoaded state,
    double width,
  ) {
    final columns = width >= 600 ? 2 : 1;
    final cardWidth = (width - (columns - 1) * 12) / columns;
    return [
      sliverBox(
        Text(
          'Mengubah paket tidak mengubah cicilan peserta yang sudah '
          'terdaftar.',
          style: AppFonts.body(15, color: AppColors.muted, height: 1.5),
        ),
        bottom: 12,
      ),
      sliverBox(
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final package in state.packages)
              SizedBox(
                width: cardWidth.floorToDouble(),
                child: AppCardRow(
                  first: true,
                  last: true,
                  minHeight: 76,
                  onTap: () => _openForm(context, package: package),
                  child: Row(
                    children: [
                      AppIconTile(
                        Icons.sell_outlined,
                        size: 44,
                        tone: package.isActive ? AppTone.ok : AppTone.neutral,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: AppRowText(
                          package.name,
                          subtitle:
                              '${formatRupiah(package.monthlyAmount)} per bulan',
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (package.syncStatus != SyncStatus.synced)
                        const AppPendingBadge()
                      else if (!package.isActive)
                        const AppBadge('Nonaktif', tone: AppTone.neutral),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.muted,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    ];
  }

  Future<void> _openForm(BuildContext context, {QurbanPackage? package}) async {
    final bloc = context.read<QurbanBloc>();
    final form = GlobalKey<_PackageFormState>();
    final result = await showAppOverlay<QurbanPackage>(
      context,
      title: package == null ? 'Tambah paket' : 'Ubah paket',
      maxWidth: 480,
      body: (_) => _PackageForm(key: form, package: package),
      footer: (overlay) => AppOverlayActions(
        stretch: true,
        secondary: package?.id == null
            ? null
            : AppDeleteButton(
                onPressed: () {
                  Navigator.of(overlay).pop();
                  _confirmDelete(context, package!);
                },
              ),
        primary: FilledButton(
          onPressed: () {
            final next = form.currentState!.validated();
            if (next != null) Navigator.of(overlay).pop(next);
          },
          child: const Text('Simpan paket'),
        ),
      ),
    );
    if (result == null) return;
    bloc.add(
      package == null ? AddQurbanPackage(result) : UpdateQurbanPackage(result),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    QurbanPackage package,
  ) async {
    final bloc = context.read<QurbanBloc>();
    final confirmed = await showAppConfirm(
      context,
      title: 'Hapus paket ini?',
      message:
          'Paket "${package.name}" akan dihapus. Data peserta yang sudah ada '
          'tidak terpengaruh.',
      confirmLabel: 'Hapus paket',
      icon: Icons.delete_outline_rounded,
    );
    if (confirmed) bloc.add(DeleteQurbanPackage(package.id!));
  }
}

class _PackageForm extends StatefulWidget {
  const _PackageForm({super.key, this.package});

  final QurbanPackage? package;

  @override
  State<_PackageForm> createState() => _PackageFormState();
}

class _PackageFormState extends State<_PackageForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.package?.name ?? '');
  late final _amount = TextEditingController(
    text: widget.package == null
        ? ''
        : rupiahInputText(widget.package!.monthlyAmount),
  );
  late bool _isActive = widget.package?.isActive ?? true;

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    super.dispose();
  }

  /// The package as filled in, or null when something still needs fixing.
  QurbanPackage? validated() {
    if (!validateForm(_formKey)) return null;
    final package = widget.package;
    return QurbanPackage(
      id: package?.id,
      remoteId: package?.remoteId,
      name: _name.text.trim(),
      monthlyAmount: parseRupiah(_amount.text)!,
      isActive: _isActive,
      syncStatus: package?.syncStatus ?? SyncStatus.pendingCreate,
    );
  }

  @override
  Widget build(BuildContext context) => Form(
    key: _formKey,
    child: AppStack(
      gap: 18,
      children: [
        AppTextField(
          label: 'Nama paket',
          controller: _name,
          hint: 'Contoh: Sapi 1/7',
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.next,
          validator: (value) => (value ?? '').trim().isEmpty
              ? 'Nama paket tidak boleh kosong'
              : null,
        ),
        ValueListenableBuilder(
          valueListenable: _amount,
          builder: (context, value, _) {
            final amount = parseRupiah(value.text);
            return AppTextField(
              label: 'Nominal per bulan',
              controller: _amount,
              prefixText: 'Rp',
              keyboardType: TextInputType.number,
              inputFormatters: const [RupiahInputFormatter(allowDecimal: true)],
              help: amount == null
                  ? null
                  : 'Total 10 bulan: ${formatRupiah(amount * 10)}',
              validator: (value) {
                final amount = parseRupiah(value);
                if (amount == null || amount <= 0) {
                  return 'Nominal harus lebih dari 0';
                }
                if (amount > 50000000) {
                  return 'Nominal maksimal Rp 50.000.000';
                }
                return null;
              },
            );
          },
        ),
        MergeSemantics(
          child: InkWell(
            onTap: () => setState(() => _isActive = !_isActive),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Row(
                children: [
                  const Expanded(
                    child: AppRowText(
                      'Aktif',
                      subtitle: 'Paket bisa dipilih untuk peserta baru',
                    ),
                  ),
                  const SizedBox(width: 14),
                  Switch(
                    value: _isActive,
                    onChanged: (value) => setState(() => _isActive = value),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

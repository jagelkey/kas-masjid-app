import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:masjid_app/core/theme/app_theme.dart';
import 'package:masjid_app/core/utils/rupiah.dart';
import 'package:masjid_app/domain/entities/transaction.dart';
import 'package:masjid_app/presentation/blocs/auth/auth_bloc.dart';
import 'package:masjid_app/presentation/blocs/transaction/transaction_bloc.dart';
import 'package:masjid_app/presentation/utils/dates.dart';
import 'package:masjid_app/presentation/utils/session.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';
import 'package:masjid_app/presentation/widgets/app_layout.dart';

IconData transactionIcon(TransactionType type) => type == TransactionType.income
    ? Icons.south_west_rounded
    : Icons.north_east_rounded;

AppTone transactionTone(TransactionType type) =>
    type == TransactionType.income ? AppTone.ok : AppTone.expense;

/// A transaction in a list: used on Beranda and on Kas.
class TransactionRow extends StatelessWidget {
  const TransactionRow(this.transaction, {super.key, this.showDate = false});

  final Transaction transaction;

  /// Off where the rows are already grouped by day.
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final t = transaction;
    final note = t.description?.trim() ?? '';
    final date = showDate ? dayMonth(t.date) : '';
    final pending = t.syncStatus != SyncStatus.synced;
    final qurban = t.source == TransactionSource.qurban;
    return Row(
      children: [
        AppIconTile(transactionIcon(t.type), tone: transactionTone(t.type)),
        const SizedBox(width: 12),
        Expanded(
          child: AppRowText(
            t.category,
            subtitle: [date, note].where((s) => s.isNotEmpty).join(' · '),
          ),
        ),
        const SizedBox(width: 10),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            AppAmount(t.amount, income: t.type == TransactionType.income),
            if (pending)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.cloud_upload_outlined,
                    size: 15,
                    color: AppColors.warning,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Antre',
                    style: AppFonts.body(
                      13,
                      weight: FontWeight.w500,
                      color: AppColors.warning,
                    ),
                  ),
                ],
              )
            else if (qurban)
              Text(
                'Qurban',
                style: AppFonts.body(
                  13,
                  weight: FontWeight.w500,
                  color: AppColors.teal,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Everything about one transaction, with what the user may do with it.
/// Installments are managed from the Qurban menu, so those only link there.
Future<void> showTransactionDetail(BuildContext context, Transaction t) {
  final canManage =
      sessionOf(context.read<AuthBloc>().state)?.role.canManageTransactions ??
      false;
  final income = t.type == TransactionType.income;
  final qurban = t.source == TransactionSource.qurban;
  final note = t.description?.trim() ?? '';
  final proofs = proofsOf(t);

  return showAppOverlay<void>(
    context,
    title: 'Detail transaksi',
    side: true,
    body: (_) => AppStack(
      gap: 18,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppIconTile(
                  transactionIcon(t.type),
                  tone: transactionTone(t.type),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    t.category,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.body(16, weight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 10),
                AppBadge(
                  income ? 'Pemasukan' : 'Pengeluaran',
                  tone: transactionTone(t.type),
                ),
              ],
            ),
            const SizedBox(height: 10),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                '${income ? '+' : '−'} ${formatRupiah(t.amount)}',
                style: AppFonts.heading(
                  32,
                  color: income ? AppColors.primary : AppColors.expense,
                ),
              ),
            ),
          ],
        ),
        Column(
          children: [
            AppKeyValue('Tanggal', fullDate(t.date)),
            if (note.isNotEmpty) AppKeyValue('Keterangan', note),
            AppKeyValue(
              'Status data',
              t.syncStatus == SyncStatus.synced
                  ? 'Terkirim ke server'
                  : 'Menunggu dikirim',
            ),
          ],
        ),
        if (proofs.isNotEmpty)
          AppLabeled(
            label: 'Bukti transaksi',
            note: '(${proofs.length})',
            gap: 8,
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (var i = 0; i < proofs.length; i++)
                  ProofThumb(
                    proof: proofs[i],
                    label: 'Bukti ${i + 1}, ketuk untuk memperbesar',
                    size: 112,
                    onTap: () => showProofGallery(context, proofs, initial: i),
                  ),
              ],
            ),
          ),
        if (qurban)
          const AppStatusBanner(
            icon: Icons.info_outline_rounded,
            title: 'Dikelola dari menu Qurban',
            message: 'Ubah atau hapus lewat detail peserta qurban.',
          ),
      ],
    ),
    footer: qurban
        ? (overlay) => SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () {
                Navigator.of(overlay).pop();
                context.go('/qurban');
              },
              icon: const Icon(Icons.volunteer_activism_outlined, size: 20),
              label: const Text('Buka menu Qurban'),
            ),
          )
        : !canManage
        ? null
        : (overlay) => AppOverlayActions(
            stretch: true,
            secondary: AppDeleteButton(
              onPressed: () {
                Navigator.of(overlay).pop();
                _confirmDelete(context, t);
              },
            ),
            primary: FilledButton.icon(
              onPressed: () {
                Navigator.of(overlay).pop();
                context.push('/transactions/edit', extra: t);
              },
              icon: const Icon(Icons.edit_outlined, size: 20),
              label: const Text('Ubah transaksi'),
            ),
          ),
  );
}

Future<void> _confirmDelete(BuildContext context, Transaction t) async {
  final id = t.id;
  if (id == null) return;
  final bloc = context.read<TransactionBloc>();
  final confirmed = await showAppConfirm(
    context,
    title: 'Hapus transaksi ini?',
    message:
        'Saldo kas akan berubah setelah transaksi dihapus. Tindakan ini '
        'tercatat di log aktivitas dan tidak bisa dibatalkan.',
    confirmLabel: 'Hapus transaksi',
    icon: Icons.delete_outline_rounded,
    item: AppCard(
      padding: const EdgeInsets.all(14),
      child: TransactionRow(t, showDate: true),
    ),
  );
  if (confirmed) bloc.add(DeleteTransactionEvent(id));
}

// ---------------------------------------------------------------------------
// Proof photos

/// A photo that is on the server ([remote]) or only on this device.
typedef Proof = ({String source, bool remote});

List<Proof> proofsOf(Transaction t) => [
  for (final url in t.proofUrls) (source: url, remote: true),
  for (final path in t.proofPaths) (source: path, remote: false),
];

class ProofImage extends StatelessWidget {
  const ProofImage(this.proof, {super.key, this.fit = BoxFit.cover});

  final Proof proof;
  final BoxFit fit;

  static Widget _broken(BuildContext _, Object _, StackTrace? _) =>
      const Center(
        child: Icon(
          Icons.broken_image_outlined,
          size: 32,
          color: AppColors.muted,
        ),
      );

  @override
  Widget build(BuildContext context) {
    // On web a local photo is a data: URL, which Image.network can show.
    if (proof.remote || kIsWeb) {
      return Image.network(
        proof.source,
        fit: fit,
        errorBuilder: _broken,
        loadingBuilder: (context, child, progress) => progress == null
            ? child
            : const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    return Image.file(File(proof.source), fit: fit, errorBuilder: _broken);
  }
}

class ProofThumb extends StatelessWidget {
  const ProofThumb({
    super.key,
    required this.proof,
    required this.label,
    this.size = 92,
    this.onTap,
    this.onRemove,
  });

  final Proof proof;
  final String label;
  final double size;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Semantics(
          button: onTap != null,
          image: true,
          label: label,
          child: Material(
            color: AppColors.track,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(AppRadii.md),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ProofImage(proof),
                Material(
                  color: Colors.transparent,
                  child: InkWell(onTap: onTap),
                ),
              ],
            ),
          ),
        ),
        if (onRemove != null)
          Positioned(
            top: 0,
            right: 0,
            child: IconButton(
              tooltip: 'Hapus foto',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.ink,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: EdgeInsets.all(5),
                  child: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: Colors.white,
                  ),
                ),
              ),
              onPressed: onRemove,
            ),
          ),
      ],
    ),
  );
}

Future<void> showProofGallery(
  BuildContext context,
  List<Proof> proofs, {
  int initial = 0,
}) => showDialog<void>(
  context: context,
  builder: (_) => _ProofGallery(proofs: proofs, initial: initial),
);

class _ProofGallery extends StatefulWidget {
  const _ProofGallery({required this.proofs, required this.initial});

  final List<Proof> proofs;
  final int initial;

  @override
  State<_ProofGallery> createState() => _ProofGalleryState();
}

class _ProofGalleryState extends State<_ProofGallery> {
  late final _controller = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _go(int index) => _controller.animateToPage(
    index,
    duration: const Duration(milliseconds: 200),
    curve: Curves.easeOut,
  );

  @override
  Widget build(BuildContext context) {
    final total = widget.proofs.length;
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: SafeArea(
        child: IconButtonTheme(
          data: IconButtonThemeData(
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white38,
              minimumSize: const Size.square(48),
            ),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Bukti ${_index + 1} dari $total',
                        style: AppFonts.body(
                          16,
                          weight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (total > 1) ...[
                      IconButton(
                        tooltip: 'Foto sebelumnya',
                        icon: const Icon(Icons.chevron_left_rounded),
                        onPressed: _index == 0 ? null : () => _go(_index - 1),
                      ),
                      IconButton(
                        tooltip: 'Foto berikutnya',
                        icon: const Icon(Icons.chevron_right_rounded),
                        onPressed: _index == total - 1
                            ? null
                            : () => _go(_index + 1),
                      ),
                    ],
                    IconButton(
                      tooltip: 'Tutup',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: PageView.builder(
                  controller: _controller,
                  itemCount: total,
                  onPageChanged: (i) => setState(() => _index = i),
                  itemBuilder: (_, i) => InteractiveViewer(
                    child: ProofImage(widget.proofs[i], fit: BoxFit.contain),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

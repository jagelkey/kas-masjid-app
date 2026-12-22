import 'package:flutter/material.dart';
import 'package:masjid_app/core/services/pending_changes.dart';
import 'package:masjid_app/presentation/widgets/app_components.dart';

/// Rebuilds with the number of changes still waiting to be sent.
class PendingChangesBuilder extends StatefulWidget {
  const PendingChangesBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, int count) builder;

  @override
  State<PendingChangesBuilder> createState() => _PendingChangesBuilderState();
}

class _PendingChangesBuilderState extends State<PendingChangesBuilder> {
  late final Stream<int> _stream = watchPendingChanges();

  @override
  Widget build(BuildContext context) => StreamBuilder<int>(
    stream: _stream,
    builder: (context, snapshot) => widget.builder(context, snapshot.data ?? 0),
  );
}

/// The count as a badge; nothing when everything has been sent.
class PendingBadge extends StatelessWidget {
  const PendingBadge({super.key});

  @override
  Widget build(BuildContext context) => PendingChangesBuilder(
    builder: (context, count) => count == 0
        ? const SizedBox.shrink()
        : Semantics(
            label: '$count perubahan belum terkirim',
            excludeSemantics: true,
            child: AppBadge('$count', tone: AppTone.warning),
          ),
  );
}

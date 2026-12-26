import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/session/session_controller.dart';

class ChallengeCard extends ConsumerStatefulWidget {
  const ChallengeCard({
    super.key,
    required this.taskId,
    required this.challenge,
  });

  final String taskId;
  final Json challenge;

  @override
  ConsumerState<ChallengeCard> createState() => _ChallengeCardState();
}

class _ChallengeCardState extends ConsumerState<ChallengeCard> {
  final _answer = TextEditingController();

  @override
  void dispose() {
    _answer.dispose();
    super.dispose();
  }

  Future<void> _send(String action, [Json? body]) async {
    final overview = ref.read(
      documentProvider(overviewPath(widget.taskId)).notifier,
    );
    final sync = ref.read(syncProvider.notifier);
    final result = await ref
        .read(accountApiProvider)
        .send(
          'POST',
          '/challenges/${widget.challenge['id']}/$action',
          body: body,
        );
    if (mounted && result['note'] is String) {
      showMessage(context, result['note'] as String);
    }
    await overview.refresh();
    await sync.sync();
  }

  @override
  Widget build(BuildContext context) => Panel(
    color: context.verdicts.uncertain,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.challenge['feedback'] as String? ?? '',
          style: context.text.titleMedium,
        ),
        const SizedBox(height: Spacing.sm),
        Text(
          widget.challenge['prompt'] as String,
          style: context.text.bodyLarge,
        ),
        const SizedBox(height: Spacing.md),
        TextField(
          controller: _answer,
          minLines: 2,
          maxLines: 6,
          maxLength: 4000,
          onChanged: (_) => setState(() {}),
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Your answer'),
        ),
        const SizedBox(height: Spacing.sm),
        ActionButton(
          label: 'Save answer',
          enabled: _answer.text.trim().isNotEmpty,
          onPressed: () => _send('respond', {'response': _answer.text.trim()}),
        ),
        const SizedBox(height: Spacing.sm),
        ActionButton(
          label: 'Skip',
          outlined: true,
          onPressed: () => _send('skip'),
        ),
        const SizedBox(height: Spacing.sm),
        const Muted(
          'This helps you plan and is optional. Skipping has no effect.',
        ),
      ],
    ),
  );
}

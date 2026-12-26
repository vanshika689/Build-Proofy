import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/design/proof_seal.dart';
import '../../core/format.dart';
import '../../core/session/session_controller.dart';
import '../evidence/evidence_views.dart';
import '../tasks/task_detail_screen.dart';

const _basisLabels = {
  'verified_fact': 'Checked automatically',
  'model_assessment': 'Assessed by analysis',
  'combined': 'Checked automatically and assessed',
  'carried_over': 'Kept from an earlier result',
  'no_evidence': 'No suitable evidence',
};

const _verdictLabels = {
  'passed': 'Met',
  'failed': 'Not met',
  'uncertain': 'Not settled',
};

class ReportScreen extends ConsumerWidget {
  const ReportScreen({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: const Text('Verification report')),
    body: DocumentView(
      path: '/attempts/$id',
      builder: (context, data) => _content(context, data),
    ),
  );

  List<Widget> _content(BuildContext context, Json data) {
    final outcome = data['outcome'] as String;
    final results = (data['results'] as List).cast<Json>();
    final evidence = (data['evidence'] as List).cast<Json>();
    final signals = (data['signals'] as List).cast<Json>();
    final facts = ((data['report'] as Json)['facts'] as List? ?? const [])
        .cast<Json>();
    final appeal = data['appeal'] as Json?;
    final finished = readTime(data['finishedAt']);
    String nameOf(Object? id) {
      final index = evidence.indexWhere((item) => item['id'] == id);
      return index < 0 ? 'Evidence' : evidenceTitle(evidence[index]);
    }

    final missing = [
      for (final result in results)
        ...(result['missing'] as List).cast<String>(),
    ];
    return [
      Row(
        children: [
          ProofSeal(
            progress: (data['progress'] as int) / 100,
            color: outcomeColor(context, outcome),
            mark: switch (outcome) {
              'accepted' => SealMark.check,
              'infrastructure_error' => SealMark.gap,
              _ => SealMark.none,
            },
          ),
          const SizedBox(width: Spacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  outcomeLabels[outcome] ?? outcome,
                  style: context.text.headlineSmall,
                ),
                Muted('${data['progress']}% verified'),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: Spacing.md),
      Text(data['summary'] as String? ?? '', style: context.text.bodyLarge),
      TextButton(
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          alignment: Alignment.centerLeft,
        ),
        onPressed: () => context.push('/task/${data['taskId']}'),
        child: Text(data['taskTitle'] as String),
      ),
      if (data['reducedMode'] == true)
        const Muted('Only a part of the evidence could be analysed.'),
      if (outcome != 'infrastructure_error') ...[
        const SectionTitle('Criteria'),
        for (final result in results) _ResultCard(result: result, name: nameOf),
      ],
      if (missing.isNotEmpty) ...[
        const SectionTitle('What would help'),
        for (final text in missing)
          Padding(
            padding: const EdgeInsets.only(bottom: Spacing.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.add_circle_outline, size: 20),
                const SizedBox(width: Spacing.sm),
                Expanded(child: Text(text, style: context.text.bodyLarge)),
              ],
            ),
          ),
      ],
      if (signals.isNotEmpty) ...[
        const SectionTitle('Notes on the evidence'),
        const Muted('These are hints, not proof of anything.'),
        const SizedBox(height: Spacing.sm),
        for (final item in signals)
          Panel(
            color: context.verdicts.uncertain,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item['evidenceId'] != null)
                  Text(
                    nameOf(item['evidenceId']),
                    style: context.text.titleMedium,
                  ),
                Text(item['message'] as String),
              ],
            ),
          ),
      ],
      if (facts.isNotEmpty) ...[
        const SectionTitle('Recorded facts'),
        for (final item in facts)
          Padding(
            padding: const EdgeInsets.only(bottom: Spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  nameOf(item['evidenceId']),
                  style: context.text.titleMedium,
                ),
                for (final line in item['lines'] as List? ?? const [])
                  Text('$line', style: context.text.labelMedium),
                if (item['problem'] != null) Muted('${item['problem']}'),
              ],
            ),
          ),
      ],
      const SectionTitle('Details'),
      for (final (label, value) in [
        ('Attempt', '${data['number']}'),
        ('Criteria version', '${data['criteriaVersion']}'),
        if (finished != null) ('Finished', formatMoment(finished)),
        ('Hosted model', data['usedModel'] == true ? 'Used' : 'Not used'),
      ])
        LabeledValue(label, value),
      const SizedBox(height: Spacing.md),
      const Muted(
        'An assessment can be wrong, and these checks cannot prove that a '
        'file is authentic.',
      ),
      if (appeal != null) _AppealStatus(appeal: appeal),
      if (data['canAppeal'] == true) ...[
        const SizedBox(height: Spacing.lg),
        OutlinedButton(
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (_) => AppealSheet(
              attemptId: data['id'] as String,
              taskId: data['taskId'] as String,
            ),
          ),
          child: const Text('Appeal this result'),
        ),
      ],
    ];
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.result, required this.name});

  final Json result;
  final String Function(Object? id) name;

  @override
  Widget build(BuildContext context) {
    final verdict = result['verdict'] as String;
    final criterion = result['criterion'] as Json;
    final confidence = result['confidence'] as num?;
    final used = (result['evidenceIds'] as List).map(name).toList();
    final reasoning = result['reasoning'] as String;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tag(
            _verdictLabels[verdict] ?? verdict,
            color: outcomeColor(context, verdict),
          ),
          const SizedBox(height: Spacing.sm),
          Text(
            criterion['description'] as String,
            style: context.text.titleMedium,
          ),
          if (reasoning.isNotEmpty) ...[
            const SizedBox(height: Spacing.xs),
            Text(reasoning, style: context.text.bodyMedium),
          ],
          const SizedBox(height: Spacing.sm),
          Muted(
            [
              _basisLabels[result['basis']] ?? 'Assessed',
              'counts ${criterion['weight']}%'
                  '${criterion['mandatory'] == true ? '' : ' optional'}',
              if (confidence != null)
                'confidence ${(confidence * 100).round()}%',
            ].join(', '),
          ),
          if (used.isNotEmpty) Muted('Based on: ${used.join(', ')}'),
        ],
      ),
    );
  }
}

class _AppealStatus extends StatelessWidget {
  const _AppealStatus({required this.appeal});

  final Json appeal;

  @override
  Widget build(BuildContext context) {
    final result = appeal['resultAttemptId'] as String?;
    return Padding(
      padding: const EdgeInsets.only(top: Spacing.lg),
      child: Panel(
        onTap: result == null ? null : () => context.push('/report/$result'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(switch (appeal['status']) {
              'open' => 'Your appeal is being reviewed',
              'overturned' => 'Your appeal changed the result',
              'upheld' => 'The second review agreed with this result',
              _ => 'Your appeal was not finished. You can send it again.',
            }, style: context.text.titleMedium),
            Muted('You wrote: ${appeal['reason']}'),
            if (result != null) const Muted('Tap to open the second review.'),
          ],
        ),
      ),
    );
  }
}

class AppealSheet extends ConsumerStatefulWidget {
  const AppealSheet({super.key, required this.attemptId, required this.taskId});

  final String attemptId;
  final String taskId;

  @override
  ConsumerState<AppealSheet> createState() => _AppealSheetState();
}

class _AppealSheetState extends ConsumerState<AppealSheet> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final router = GoRouter.of(context);
    final sync = ref.read(syncProvider.notifier);
    final report = ref.read(
      documentProvider('/attempts/${widget.attemptId}').notifier,
    );
    final api = ref.read(accountApiProvider);
    await sendOnce(
      ref.read(taskStoreProvider),
      'appeal:${widget.attemptId}',
      (key) => api.send(
        'POST',
        '/attempts/${widget.attemptId}/appeal',
        body: {'key': key, 'reason': _reason.text.trim()},
      ),
    );
    if (!mounted) return;
    ref.invalidate(documentProvider(overviewPath(widget.taskId)));
    Navigator.pop(context);
    await report.refresh();
    await sync.sync();
    await router.push('/task/${widget.taskId}');
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      Spacing.lg,
      Spacing.lg,
      Spacing.lg,
      Spacing.lg + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Appeal', style: context.text.headlineSmall),
        const SizedBox(height: Spacing.sm),
        const Muted(
          'The same evidence is reviewed again with your explanation. Each '
          'result can be appealed once. An appeal counts toward your daily '
          'limit. To show something new, add evidence and verify again.',
        ),
        const SizedBox(height: Spacing.md),
        TextField(
          controller: _reason,
          autofocus: true,
          minLines: 3,
          maxLines: 8,
          maxLength: 2000,
          onChanged: (_) => setState(() {}),
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'What was missed?',
            helperText: 'At least 10 characters',
          ),
        ),
        const SizedBox(height: Spacing.md),
        ActionButton(
          label: 'Send appeal',
          enabled: _reason.text.trim().length >= 10,
          onPressed: _send,
        ),
      ],
    ),
  );
}

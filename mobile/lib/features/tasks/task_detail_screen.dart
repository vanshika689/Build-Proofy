import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/evidence_queue.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_models.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/network/api_client.dart';
import '../../core/session/session_controller.dart';
import '../evidence/evidence_views.dart';
import '../settings/privacy.dart';
import '../verification/challenge_card.dart';
import '../verification/verification_progress.dart';
import 'task_tile.dart';

class TaskDetailScreen extends ConsumerWidget {
  const TaskDetailScreen({super.key, required this.id});

  final String id;

  Future<void> _setProof(
    BuildContext context,
    WidgetRef ref,
    Task task,
    bool on,
  ) async {
    if (!on) {
      final sure = await confirm(
        context,
        title: 'Stop requiring proof?',
        text:
            'You can tick this task off instead. Its criteria and evidence '
            'are kept, and you can switch proof on again later.',
        action: 'Stop requiring proof',
      );
      if (!sure) return;
    }
    await ref.read(taskStoreProvider).updateTask(task, {'requiresProof': on});
    if (on && !task.hasCriteria && context.mounted) {
      await context.push('/task/${task.id}/criteria');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final local = ref.watch(taskProvider(id));
    final task = local.value;
    if (task == null) {
      return Scaffold(
        appBar: AppBar(),
        body: local.isLoading || ref.watch(syncProvider).running
            ? const LoadingNotice()
            : PageBody(
                children: [
                  StateNotice(
                    title: 'Task not found.',
                    text: 'It may have been deleted on another phone.',
                    action: 'All tasks',
                    onAction: () => context.go('/tasks'),
                  ),
                ],
              ),
      );
    }
    final store = ref.read(taskStoreProvider);
    final status = task.status;
    final open = status.isOpen;
    final all = ref.watch(tasksProvider).value ?? const <Task>[];
    final isStep = task.parentTaskId != null;
    // Proof work is kept even when proof was switched off
    final showProof = task.requiresProof || task.hasCriteria;
    return Scaffold(
      appBar: AppBar(
        actions: [
          PopupMenuButton<String>(
            tooltip: 'More actions',
            onSelected: (action) async {
              switch (action) {
                case 'edit':
                  await context.push('/task/$id/edit');
                case 'proof-on':
                  await _setProof(context, ref, task, true);
                case 'proof-off':
                  await _setProof(context, ref, task, false);
                case 'reopen':
                  await store.setStatus(id, 'reopened');
                case 'archive':
                  await store.setStatus(id, 'archived');
                case 'restore':
                  await store.setStatus(id, 'restored');
                case 'step':
                  await context.push('/new-task?parent=$id');
                case 'delete':
                  final sure = await confirm(
                    context,
                    title: 'Delete this task?',
                    text:
                        'Its steps, evidence and results are deleted too. '
                        'This cannot be undone.',
                    action: 'Delete',
                    destructive: true,
                  );
                  if (!sure || !context.mounted) return;
                  context.pop();
                  await store.deleteTask(id);
              }
            },
            itemBuilder: (_) => [
              if (open || status == TaskStatus.done)
                const PopupMenuItem(value: 'edit', child: Text('Edit task')),
              if (open && !task.requiresProof)
                const PopupMenuItem(
                  value: 'proof-on',
                  child: Text('Require proof'),
                ),
              if (task.requiresProof &&
                  open &&
                  !status.isBeingVerified &&
                  status != TaskStatus.completed)
                const PopupMenuItem(
                  value: 'proof-off',
                  child: Text('Stop requiring proof'),
                ),
              if (status == TaskStatus.done && !task.requiresProof)
                const PopupMenuItem(
                  value: 'proof-on',
                  child: Text('Require proof'),
                ),
              if (open && !isStep)
                const PopupMenuItem(value: 'step', child: Text('Add a step')),
              if (status.isFinished)
                const PopupMenuItem(value: 'reopen', child: Text('Reopen')),
              PopupMenuItem(
                value: status == TaskStatus.archived ? 'restore' : 'archive',
                child: Text(
                  status == TaskStatus.archived ? 'Restore' : 'Archive',
                ),
              ),
              const PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
        ],
      ),
      body: PageBody(
        onRefresh: () async {
          await ref.read(syncProvider.notifier).sync();
          if (showProof) {
            await ref
                .read(documentProvider(overviewPath(id)).notifier)
                .refresh();
          }
        },
        children: [
          _Header(
            task: task,
            parent: all.where((t) => t.id == task.parentTaskId).firstOrNull,
          ),
          if (!isStep || all.any((t) => t.parentTaskId == task.id))
            _Steps(task: task, all: all),
          if (!task.requiresProof) _Finish(task: task, all: all),
          if (showProof) _Proof(task: task),
          if (showProof || status == TaskStatus.done)
            _Activity(taskId: task.id),
        ],
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.task, required this.parent});

  final Task task;
  final Task? parent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tags = (ref.watch(tagsProvider).value ?? const [])
        .where((tag) => task.tagIds.contains(tag.id))
        .toList();
    final category = (ref.watch(categoriesProvider).value ?? const [])
        .where((item) => item.id == task.categoryId)
        .firstOrNull;
    final now = DateTime.now();
    final due = task.dueAt;
    final remind = task.remindAt;
    final muted = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final finishedAt = task.finishedAt;
    final parent = this.parent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (parent != null)
          Semantics(
            button: true,
            child: InkWell(
              onTap: () => context.push('/task/${parent.id}'),
              child: Padding(
                padding: const EdgeInsets.only(bottom: Spacing.xs),
                child: Text(
                  'Part of ${parent.title}',
                  style: muted?.copyWith(
                    decoration: TextDecoration.underline,
                    decorationColor: context.rule,
                  ),
                ),
              ),
            ),
          ),
        Semantics(
          header: true,
          child: Text(task.title, style: context.text.headlineSmall),
        ),
        const SizedBox(height: Spacing.sm),
        MetaLine([
          if (task.status.isFinished && finishedAt != null)
            Text(
              '${task.status.label} ${formatMoment(finishedAt)}',
              style: muted?.copyWith(
                color: task.status == TaskStatus.completed
                    ? context.verdicts.verified
                    : null,
                fontVariations: const [FontVariation.weight(600)],
              ),
            )
          else if (task.requiresProof)
            Text(task.status.label, style: muted),
          if (due != null)
            Text(
              task.isOverdue(now)
                  ? 'Overdue since ${formatMoment(due)}'
                  : 'Due ${formatMoment(due)}',
              style: task.isOverdue(now)
                  ? muted?.copyWith(color: context.colors.error)
                  : muted,
            ),
          if (remind != null && task.status.isOpen)
            Text('Reminder ${formatShort(remind, now)}', style: muted),
          if (task.recurrence case final recurrence?)
            Text(recurrence.label, style: muted),
          if (category != null) Text(category.name, style: muted),
          if (task.priority.index > TaskPriority.medium.index)
            Text('${task.priority.label} priority', style: muted),
          for (final tag in tags) Text('#${tag.name}', style: muted),
        ]),
        if (task.description.isNotEmpty) ...[
          const SizedBox(height: Spacing.md),
          Semantics(
            container: true,
            child: SelectableText(
              task.description,
              style: context.text.bodyLarge,
            ),
          ),
        ],
      ],
    );
  }
}

// Steps of a task: ticked off one by one, added on the spot
class _Steps extends ConsumerStatefulWidget {
  const _Steps({required this.task, required this.all});

  final Task task;
  final List<Task> all;

  @override
  ConsumerState<_Steps> createState() => _StepsState();
}

class _StepsState extends ConsumerState<_Steps> {
  final _new = TextEditingController();
  bool _adding = false;

  @override
  void dispose() {
    _new.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final title = _new.text.trim();
    if (title.isEmpty) {
      setState(() => _adding = false);
      return;
    }
    await ref.read(taskStoreProvider).createTask({
      'title': title,
      'parentTaskId': widget.task.id,
    });
    _new.clear();
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final steps =
        widget.all
            .where(
              (item) =>
                  item.parentTaskId == task.id &&
                  item.status != TaskStatus.archived,
            )
            .toList()
          ..sort((a, b) {
            final created = (a.createdAt ?? DateTime(9999)).compareTo(
              b.createdAt ?? DateTime(9999),
            );
            return created != 0 ? created : a.title.compareTo(b.title);
          });
    final finished = steps.where((item) => item.status.isFinished).length;
    final canAdd = task.status.isOpen && task.parentTaskId == null;
    if (steps.isEmpty && !canAdd) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          'Steps',
          note: steps.isEmpty ? null : '$finished of ${steps.length} done',
        ),
        for (final step in steps) TaskTile(step, showParent: false),
        if (canAdd)
          _adding
              ? TextField(
                  onTapOutside: (_) =>
                      FocusManager.instance.primaryFocus?.unfocus(),
                  controller: _new,
                  autofocus: true,
                  maxLength: 160,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    hintText: 'Name the step',
                    counterText: '',
                    suffixIcon: IconButton(
                      tooltip: 'Add step',
                      icon: const Icon(Icons.check),
                      onPressed: _add,
                    ),
                  ),
                  onSubmitted: (_) => _add(),
                )
              : Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: () => setState(() => _adding = true),
                    icon: const Icon(Icons.add, size: 20),
                    label: const Text('Add a step'),
                  ),
                ),
      ],
    );
  }
}

// Everyday tasks are ticked off. With steps, the task says when all are done
class _Finish extends ConsumerWidget {
  const _Finish({required this.task, required this.all});

  final Task task;
  final List<Task> all;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final steps = all
        .where(
          (item) =>
              item.parentTaskId == task.id &&
              item.status != TaskStatus.archived,
        )
        .toList();
    final allDone =
        steps.isNotEmpty && steps.every((item) => item.status.isFinished);
    final stepsWithProof = steps
        .where((item) => item.requiresProof && !item.status.isFinished)
        .length;
    if (task.status == TaskStatus.done) {
      return Padding(
        padding: const EdgeInsets.only(top: Spacing.lg),
        child: OutlinedButton(
          onPressed: () => reopen(context, ref, task),
          child: const Text('Undo: not done yet'),
        ),
      );
    }
    if (!task.status.isOpen) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: Spacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (allDone)
            Padding(
              padding: const EdgeInsets.only(bottom: Spacing.sm),
              child: Text(
                'All steps are done.',
                style: context.text.titleMedium,
              ),
            )
          else if (stepsWithProof > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: Spacing.sm),
              child: Muted(
                '${plural(stepsWithProof, 'step')} still '
                '${stepsWithProof == 1 ? 'needs' : 'need'} proof.',
              ),
            ),
          InkButton(
            label: 'Mark done',
            onPressed: () => markDone(context, ref, task),
          ),
          const SizedBox(height: Spacing.xs),
          const Muted(
            'Ticking off counts as done, not as proven. For proof, choose '
            'Require proof in the menu.',
          ),
        ],
      ),
    );
  }
}

class _Proof extends ConsumerWidget {
  const _Proof({required this.task});

  final Task task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final path = overviewPath(task.id);
    final overview = ref.watch(documentProvider(path));
    // A new task reaches the server with the next sync
    ref.listen(syncProvider.select((sync) => sync.lastSync), (_, last) {
      if (last != null && overview.data == null) {
        ref.read(documentProvider(path).notifier).refresh();
      }
    });
    final data = overview.data;
    if (data == null) {
      final failure = overview.failure;
      if (failure == null) return const LoadingNotice();
      return Padding(
        padding: const EdgeInsets.only(top: Spacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Couldn't load the criteria and evidence",
              style: context.text.titleMedium,
            ),
            const SizedBox(height: Spacing.xs),
            Muted(
              failure.code == 'not_found'
                  ? 'This task is not on the server yet. It follows with the '
                        'next sync.'
                  : failure.message,
            ),
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => ref
                  .read(syncProvider.notifier)
                  .sync()
                  .then(
                    (_) => ref.read(documentProvider(path).notifier).refresh(),
                  ),
              child: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    final criteria = data['criteria'] as Json?;
    final draft = data['draft'] as Json?;
    final job = data['job'] as Json?;
    final challenge = data['challenge'] as Json?;
    final attempts = (data['attempts'] as List).cast<Json>();
    final evidence = (data['evidence'] as List)
        .cast<Json>()
        .where((item) => item['deleted'] != true)
        .toList();
    final drafts = ref.watch(draftsProvider(task.id)).value ?? const [];
    final open = task.status.isOpen;
    final latest = attempts.firstOrNull;
    final points = (criteria?['criteria'] as List?)?.cast<Json>();
    final canChange = open && job == null && task.requiresProof;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StaleNotice(document: overview),
        if (job != null)
          Padding(
            padding: const EdgeInsets.only(top: Spacing.lg),
            child: VerificationProgress(taskId: task.id, job: job),
          )
        else if (latest != null)
          _LatestResult(attempt: latest),
        if (challenge != null && open && job == null)
          ChallengeCard(taskId: task.id, challenge: challenge),
        SectionTitle(
          'Proof',
          action: canChange
              ? points == null
                    ? null
                    : 'Edit criteria'
              : null,
          onAction: () => context.push('/task/${task.id}/criteria'),
        ),
        if (points == null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
            child: Muted(
              draft == null
                  ? 'Say what done looks like, in a few plain sentences. '
                        'Evidence is checked against them.'
                  : 'Suggested criteria are waiting to be saved.',
            ),
          ),
          if (canChange)
            FilledButton(
              onPressed: () => context.push('/task/${task.id}/criteria'),
              child: Text(draft == null ? 'Set criteria' : 'Review criteria'),
            ),
        ] else
          for (final item in points)
            CriterionRow(
              criterion: item,
              verdict: (data['verdicts'] as Json)[item['id']] as String?,
            ),
        if (points != null) ...[
          SectionTitle(
            'Evidence',
            note: plural(evidence.length + drafts.length, 'item'),
          ),
          if (evidence.isEmpty && drafts.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: Spacing.sm),
              child: Muted('Nothing added yet.'),
            )
          else ...[
            for (final draft in drafts) DraftTile(draft),
            for (final item in evidence)
              EvidenceTile(item: item, taskId: task.id, canDelete: job == null),
          ],
          if (canChange) ...[
            const SizedBox(height: Spacing.md),
            _ProofActions(
              task: task,
              points: points,
              evidence: evidence,
              uploading: drafts.length,
            ),
          ],
        ],
        if (attempts.length > 1) ...[
          const SectionTitle('Earlier results'),
          for (final item in attempts.skip(1)) AttemptTile(attempt: item),
        ],
      ],
    );
  }
}

class _ProofActions extends ConsumerWidget {
  const _ProofActions({
    required this.task,
    required this.points,
    required this.evidence,
    required this.uploading,
  });

  final Task task;
  final List<Json> points;
  final List<Json> evidence;
  final int uploading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final add = OutlinedButton(
      onPressed: () => context.push('/task/${task.id}/evidence'),
      child: const Text('Add evidence'),
    );
    if (evidence.isEmpty) {
      return FilledButton.icon(
        onPressed: uploading > 0
            ? null
            : () => context.push('/task/${task.id}/evidence'),
        icon: const Icon(Icons.photo_camera_outlined, size: 19),
        label: Text(uploading > 0 ? 'Uploading evidence' : 'Add evidence'),
      );
    }
    final verify = ActionButton(
      label: uploading > 0
          ? 'Uploading evidence'
          : 'Verify ${plural(evidence.length, 'item')}',
      enabled: uploading == 0,
      onPressed: () => submitForVerification(
        context,
        ref,
        task.id,
        evidence,
        criteriaCount: points.length,
        usesModel: points.any((item) => item['method'] != 'deterministic'),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth / MediaQuery.textScalerOf(context).scale(1) < 280) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              verify,
              const SizedBox(height: Spacing.sm),
              add,
            ],
          );
        }
        return Row(
          children: [
            Expanded(flex: 3, child: verify),
            const SizedBox(width: Spacing.md),
            Expanded(flex: 2, child: add),
          ],
        );
      },
    );
  }
}

class _LatestResult extends StatelessWidget {
  const _LatestResult({required this.attempt});

  final Json attempt;

  @override
  Widget build(BuildContext context) {
    final outcome = attempt['outcome'] as String;
    return Padding(
      padding: const EdgeInsets.only(top: Spacing.lg),
      child: InkWell(
        onTap: () => context.push('/report/${attempt['id']}'),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: Spacing.sm + 2),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: context.rule),
              bottom: BorderSide(color: context.rule),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      outcomeLabels[outcome] ?? 'Result',
                      style: context.text.titleMedium?.copyWith(
                        color: outcomeColor(context, outcome),
                      ),
                    ),
                    if ((attempt['summary'] as String? ?? '').isNotEmpty)
                      Muted(attempt['summary'] as String),
                  ],
                ),
              ),
              const SizedBox(width: Spacing.sm),
              Flexible(
                child: Text(
                  'Read report',
                  textAlign: TextAlign.end,
                  style: context.text.bodyMedium?.copyWith(
                    decoration: TextDecoration.underline,
                    fontVariations: const [FontVariation.weight(600)],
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

Future<void> submitForVerification(
  BuildContext context,
  WidgetRef ref,
  String taskId,
  List<Json> evidence, {
  required bool usesModel,
  int? criteriaCount,
}) async {
  final usage = ref.read(profileProvider)?['usage'] as Json?;
  final left = usage == null
      ? null
      : (usage['verificationsPerDay'] as int? ?? 0) -
            (usage['verificationsToday'] as int? ?? 0);
  final chosen = await showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ChooseEvidence(
      evidence: evidence,
      criteriaCount: criteriaCount,
      left: left,
    ),
  );
  if (chosen == null || !context.mounted) return;
  // Automatic checks send nothing to the hosted model
  if (usesModel && !await askForConsent(context, ref)) return;

  final overview = ref.read(documentProvider(overviewPath(taskId)).notifier);
  final profile = ref.read(documentProvider(profilePath).notifier);
  final sync = ref.read(syncProvider.notifier);
  final store = ref.read(taskStoreProvider);
  final api = ref.read(accountApiProvider);
  await sync.sync();
  await sendOnce(
    store,
    'verify:$taskId',
    (key) => api.send(
      'POST',
      '/tasks/$taskId/verifications',
      body: {'key': key, 'evidenceIds': chosen},
    ),
  );
  await overview.refresh();
  unawaited(profile.refresh());
  unawaited(sync.sync());
}

// Repeats with the same key after a lost answer, so nothing starts twice
Future<Json> sendOnce(
  TaskStore store,
  String purpose,
  Future<Json> Function(String key) send,
) async {
  final key = await store.requestKey(purpose);
  try {
    final answer = await send(key);
    await store.forgetRequestKey(purpose);
    return answer;
  } on ApiFailure catch (failure) {
    if (failure.kind == ApiFailureKind.rejected) {
      await store.forgetRequestKey(purpose);
    }
    rethrow;
  }
}

// Every item is included; unticking one leaves it out of this check
class _ChooseEvidence extends StatefulWidget {
  const _ChooseEvidence({
    required this.evidence,
    required this.criteriaCount,
    required this.left,
  });

  final List<Json> evidence;
  final int? criteriaCount;
  final int? left;

  @override
  State<_ChooseEvidence> createState() => _ChooseEvidenceState();
}

class _ChooseEvidenceState extends State<_ChooseEvidence> {
  late final _chosen = {
    for (final item in widget.evidence) item['id'] as String,
  };

  @override
  Widget build(BuildContext context) {
    final facts = [
      if (widget.criteriaCount case final count?)
        'Checked against ${plural(count, 'criterion', 'criteria')}',
      if (widget.left case final left?)
        '${plural(left, 'verification')} left today',
    ];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Spacing.page,
          0,
          Spacing.page,
          Spacing.md,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Verify this task', style: context.text.headlineSmall),
            const SizedBox(height: Spacing.xs),
            const Muted(
              'All evidence is included. The result usually arrives within '
              'a minute, and you can leave this screen.',
            ),
            const SizedBox(height: Spacing.md),
            Text(
              'Evidence to check',
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final item in widget.evidence)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _chosen.contains(item['id']),
                      title: Text(evidenceTitle(item)),
                      subtitle: Text(evidenceTypeLabels[item['type']] ?? ''),
                      onChanged: (value) => setState(
                        () => value ?? false
                            ? _chosen.add(item['id'] as String)
                            : _chosen.remove(item['id']),
                      ),
                    ),
                ],
              ),
            ),
            if (facts.isNotEmpty) ...[
              const SizedBox(height: Spacing.sm),
              Muted(facts.join(' · ')),
            ],
            const SizedBox(height: Spacing.md),
            FilledButton(
              onPressed: _chosen.isEmpty
                  ? null
                  : () => Navigator.pop(context, _chosen.toList()),
              child: const Text('Start verification'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: context.colors.onSurfaceVariant,
              ),
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }
}

class CriterionRow extends StatelessWidget {
  const CriterionRow({
    super.key,
    required this.criterion,
    this.verdict,
    this.compact = false,
  });

  final Json criterion;
  final String? verdict;
  // Without the details, as in the Next up box
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final (icon, label) = switch (verdict) {
      'passed' => (Icons.check, 'Met'),
      'failed' => (Icons.close, 'Not met'),
      'uncertain' => (Icons.question_mark, 'Not settled'),
      _ => (Icons.remove, 'Not checked yet'),
    };
    final color = verdict == null
        ? context.faint
        : outcomeColor(context, verdict!);
    final failed = verdict == 'failed';
    final optional = criterion['mandatory'] != true;
    final automatic = criterion['check'] != null;
    return MergeSemantics(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: context.rule)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(icon, size: 18, color: color, semanticLabel: label),
            ),
            const SizedBox(width: Spacing.md - 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    criterion['description'] as String,
                    style: context.text.bodyLarge?.copyWith(
                      color: failed ? context.verdicts.rejected : null,
                      height: 1.35,
                    ),
                  ),
                  if (!compact && optional)
                    Text(
                      'Optional',
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: Spacing.sm),
            Flexible(
              child: Text(
                verdict == null && automatic && !compact
                    ? 'Automatic check'
                    : label,
                textAlign: TextAlign.end,
                style: context.text.bodySmall?.copyWith(
                  color: failed
                      ? context.verdicts.rejected
                      : context.colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AttemptTile extends StatelessWidget {
  const AttemptTile({super.key, required this.attempt, this.showTask = false});

  final Json attempt;
  final bool showTask;

  @override
  Widget build(BuildContext context) {
    final outcome = attempt['outcome'] as String;
    final time = readTime(attempt['finishedAt']);
    final kind = attempt['kind'] == 'appeal' ? 'Appeal' : 'Verification';
    final label = outcomeLabels[outcome] ?? outcome;
    return InkWell(
      onTap: () => context.push('/report/${attempt['id']}'),
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(vertical: Spacing.sm + 2),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.rule)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    showTask ? attempt['taskTitle'] as String : label,
                    style: context.text.titleMedium?.copyWith(
                      color: showTask ? null : outcomeColor(context, outcome),
                    ),
                  ),
                  const SizedBox(height: 2),
                  MetaLine([
                    if (showTask)
                      Text(
                        label,
                        style: context.text.bodyMedium?.copyWith(
                          color: outcomeColor(context, outcome),
                        ),
                      ),
                    Muted('$kind ${attempt['number']}'),
                    if (time != null) Muted(formatMoment(time)),
                  ]),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              color: context.colors.onSurfaceVariant,
              semanticLabel: 'Open the report',
            ),
          ],
        ),
      ),
    );
  }
}

const _activityLabels = {
  'created': 'Task created',
  'edited': 'Task edited',
  'status_changed': 'Status changed',
  'criteria_generated': 'Criteria suggested',
  'criteria_confirmed': 'Criteria saved',
  'verification_requested': 'Verification requested',
  'verification_finished': 'Verification finished',
  'verification_cancelled': 'Verification cancelled',
  'challenge_completed': 'Challenge answered',
  'challenge_skipped': 'Challenge skipped',
  'appealed': 'Appeal sent',
  'submitted': 'Evidence added',
  'deleted': 'Evidence deleted',
};

String activityLabel(String action) =>
    _activityLabels[action] ??
    '${action[0].toUpperCase()}${action.substring(1).replaceAll('_', ' ')}';

class _Activity extends ConsumerStatefulWidget {
  const _Activity({required this.taskId});

  final String taskId;

  @override
  ConsumerState<_Activity> createState() => _ActivityState();
}

class _ActivityState extends ConsumerState<_Activity> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Spacing.md),
    child: ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text('Activity', style: context.text.titleLarge),
      onExpansionChanged: (open) => setState(() => _open = open),
      children: [
        if (_open)
          Consumer(
            builder: (context, ref, _) {
              final document = ref.watch(
                documentProvider('/tasks/${widget.taskId}/audit'),
              );
              final entries = (document.data?['entries'] as List?)
                  ?.cast<Json>();
              if (entries == null) {
                return document.failure == null
                    ? const LoadingNotice()
                    : Muted(document.failure!.message);
              }
              return Column(
                children: [
                  for (final entry in entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(activityLabel(entry['action'] as String)),
                      trailing: Text(
                        formatMoment(readTime(entry['createdAt'])!),
                        style: context.text.labelMedium?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
      ],
    ),
  );
}

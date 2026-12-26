import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_models.dart';
import '../../core/data/task_store.dart';
import '../../core/data/update_notice.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../tasks/task_detail_screen.dart';
import '../tasks/task_tile.dart';

typedef TodayGroups = ({
  Task? focus,
  List<Task> due,
  List<Task> act,
  List<Task> review,
  List<Task> next,
  List<Task> finished,
});

const _needsAction = {
  TaskStatus.awaitingEvidence,
  TaskStatus.partiallyCompleted,
  TaskStatus.uncertain,
  TaskStatus.rejected,
  TaskStatus.challengePending,
};

// Splits tasks by what they need next. Each task appears once. The most
// pressing task that needs proof is shown on its own as "Next up"
TodayGroups groupForToday(List<Task> tasks, DateTime now) {
  int byDue(Task a, Task b) {
    final far = DateTime(9999);
    final order = (a.dueAt ?? far).compareTo(b.dueAt ?? far);
    return order != 0 ? order : b.priority.index.compareTo(a.priority.index);
  }

  final open = tasks.where((task) => task.status.isOpen).toList()..sort(byDue);
  bool dueNow(Task task) =>
      task.dueAt != null && daysBetween(now, task.dueAt!) <= 0;
  final focus = open
      .where(
        (task) =>
            task.requiresProof &&
            task.parentTaskId == null &&
            !task.status.isBeingVerified &&
            (dueNow(task) || _needsAction.contains(task.status)),
      )
      .firstOrNull;
  final rest = open.where((task) => task != focus).toList();
  final review = rest.where((task) => task.status.isBeingVerified).toList();
  final due = rest
      .where((task) => !task.status.isBeingVerified && dueNow(task))
      .toList();
  final act = rest
      .where((task) => _needsAction.contains(task.status) && !dueNow(task))
      .toList();
  final next = rest
      .where(
        (task) =>
            !task.status.isBeingVerified &&
            !_needsAction.contains(task.status) &&
            !dueNow(task),
      )
      .take(5)
      .toList();
  final finished =
      tasks
          .where(
            (task) =>
                task.status.isFinished &&
                task.finishedAt != null &&
                daysBetween(now, task.finishedAt!) == 0,
          )
          .toList()
        ..sort((a, b) => b.finishedAt!.compareTo(a.finishedAt!));
  return (
    focus: focus,
    due: due,
    act: act,
    review: review,
    next: next,
    finished: finished,
  );
}

class TodayScreen extends ConsumerWidget {
  const TodayScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(tasksProvider).value;
    final sync = ref.watch(syncProvider);
    final expanded = ref.watch(expandedTasksProvider);
    if (tasks == null) return const LoadingNotice();

    final now = DateTime.now();
    final groups = groupForToday(tasks, now);
    final proven = groups.finished
        .where((task) => task.status == TaskStatus.completed)
        .length;
    final done = groups.finished.length - proven;
    final toDo =
        groups.due.length +
        groups.review.length +
        (groups.focus == null ? 0 : 1);
    final name = ref.watch(profileProvider)?['displayName'] as String?;
    final today = [...groups.due, ...groups.review];
    final nothingOpen =
        groups.focus == null &&
        today.isEmpty &&
        groups.act.isEmpty &&
        groups.next.isEmpty;

    return PageBody(
      onRefresh: ref.read(syncProvider.notifier).sync,
      children: [
        const UpdateNotice(),
        if (tasks.isEmpty)
          sync.lastSync == null && sync.problem == null
              ? const LoadingNotice(label: 'Loading your tasks')
              : StateNotice(
                  title: name == null ? 'A clear start.' : 'Welcome, $name.',
                  text:
                      'Add a task when something comes up. Switch on proof '
                      'for the ones that matter.',
                  action: 'New task',
                  onAction: () => context.push('/new-task'),
                )
        else ...[
          _Count(proven: proven, done: done, toDo: toDo),
          if (groups.focus case final focus?) ...[
            const SectionTitle('Next up', note: 'Needs proof'),
            const SizedBox(height: Spacing.sm),
            _Focus(task: focus),
          ],
          if (today.isNotEmpty || groups.finished.isNotEmpty) ...[
            SectionTitle(
              'Today',
              note: plural(today.length + groups.finished.length, 'task'),
            ),
            for (final row in taskRows(today, expanded)) TaskTile.row(row),
            for (final task in groups.finished) TaskTile(task),
          ],
          if (groups.act.isNotEmpty) ...[
            const SectionTitle('Waiting for you'),
            for (final row in taskRows(groups.act, expanded)) TaskTile.row(row),
          ],
          if (groups.next.isNotEmpty) ...[
            SectionTitle(
              'Up next',
              action: 'All tasks',
              onAction: () => context.go('/tasks'),
            ),
            for (final row in taskRows(groups.next, expanded))
              TaskTile.row(row),
          ],
          if (nothingOpen)
            const StateNotice(
              title: 'A clear day.',
              text:
                  'Nothing is open. Add a task when something comes up, and '
                  'switch on proof for the ones that matter.',
            ),
          // Room for the button that floats over the list
          const SizedBox(height: 72),
        ],
      ],
    );
  }
}

// The count of the day: proven tasks large, ticked-off tasks beside them,
// and one short line per task on a ledger
class _Count extends StatelessWidget {
  const _Count({required this.proven, required this.done, required this.toDo});

  final int proven;
  final int done;
  final int toDo;

  @override
  Widget build(BuildContext context) {
    final muted = context.colors.onSurfaceVariant;
    final total = proven + done + toDo;
    return Semantics(
      container: true,
      label:
          '$proven proven today, $done done, '
          '${plural(toDo, 'task')} still to do',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(top: Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('$proven', style: context.text.displaySmall),
                const SizedBox(width: Spacing.md),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'proven today',
                          style: context.text.titleLarge?.copyWith(
                            fontStyle: FontStyle.italic,
                            fontSize: 24,
                          ),
                        ),
                        Text.rich(
                          TextSpan(
                            children: [
                              const TextSpan(text: 'and '),
                              TextSpan(
                                text: '$done done',
                                style: TextStyle(
                                  color: context.ink,
                                  fontVariations: const [
                                    FontVariation.weight(600),
                                  ],
                                ),
                              ),
                              TextSpan(text: ' · $toDo still to do'),
                            ],
                          ),
                          style: context.text.bodyMedium?.copyWith(
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Spacing.md),
            if (total > 0)
              Row(
                children: [
                  for (var i = 0; i < total.clamp(0, 14); i++) ...[
                    if (i > 0) const SizedBox(width: 3),
                    Expanded(
                      child: Container(
                        height: 3,
                        color: i < proven
                            ? context.verdicts.verified
                            : i < proven + done
                            ? muted.withValues(alpha: 0.55)
                            : context.rule,
                      ),
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }
}

// The task that needs proof most, with its criteria and what to do next
class _Focus extends ConsumerWidget {
  const _Focus({required this.task});

  final Task task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(documentProvider(overviewPath(task.id))).data;
    final criteria = ((overview?['criteria'] as Json?)?['criteria'] as List?)
        ?.cast<Json>();
    final verdicts = overview?['verdicts'] as Json? ?? const {};
    final attempts = (overview?['attempts'] as List? ?? const []).cast<Json>();
    final evidence = (overview?['evidence'] as List? ?? const [])
        .cast<Json>()
        .where((item) => item['deleted'] != true)
        .toList();
    final now = DateTime.now();
    final due = task.dueAt;
    final late = task.isOverdue(now);
    final kicker = late
        ? 'Overdue since ${formatDay(due!)}'
        : due != null
        ? 'Due ${formatShort(due, now)}'
        : task.status.label;
    final latest = attempts.firstOrNull;
    final needsCriteria = !task.hasCriteria;
    final canVerify =
        !needsCriteria &&
        evidence.isNotEmpty &&
        !const {
          TaskStatus.rejected,
          TaskStatus.partiallyCompleted,
        }.contains(task.status);
    return Panel(
      onTap: () => context.push('/task/${task.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.schedule,
                size: 15,
                color: late ? context.colors.error : context.faint,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  kicker,
                  style: context.text.bodyMedium?.copyWith(
                    color: late
                        ? context.colors.error
                        : context.colors.onSurfaceVariant,
                    fontVariations: const [FontVariation.weight(600)],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            task.title,
            style: context.text.titleMedium?.copyWith(fontSize: 19),
          ),
          if (criteria != null && criteria.isNotEmpty) ...[
            const SizedBox(height: Spacing.sm),
            for (final item in criteria.take(4))
              CriterionRow(
                criterion: item,
                verdict: verdicts[item['id']] as String?,
                compact: true,
              ),
          ],
          const SizedBox(height: Spacing.md),
          Wrap(
            spacing: Spacing.md,
            runSpacing: Spacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: () => context.push(
                  needsCriteria
                      ? '/task/${task.id}/criteria'
                      : canVerify
                      ? '/task/${task.id}'
                      : '/task/${task.id}/evidence',
                ),
                icon: Icon(
                  needsCriteria
                      ? Icons.edit_note
                      : canVerify
                      ? Icons.verified_user_outlined
                      : Icons.photo_camera_outlined,
                  size: 19,
                ),
                label: Text(
                  needsCriteria
                      ? 'Set criteria'
                      : canVerify
                      ? 'Verify'
                      : 'Add evidence',
                ),
              ),
              if (latest != null)
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: context.ink),
                  onPressed: () => context.push('/report/${latest['id']}'),
                  child: const Text(
                    'Read report',
                    style: TextStyle(decoration: TextDecoration.underline),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

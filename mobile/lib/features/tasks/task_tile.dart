import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/sync_controller.dart';
import '../../core/data/task_models.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';

Color parseColor(String hex) =>
    Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));

// Parents whose subtasks are shown. Collapsed unless opened; kept while the
// app runs so list updates don't close them
final expandedTasksProvider = NotifierProvider<ExpandedTasks, Set<String>>(
  ExpandedTasks.new,
);

class ExpandedTasks extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void toggle(String id) =>
      state = state.contains(id) ? ({...state}..remove(id)) : {...state, id};
}

// A subtask that needs attention stays in sight under a collapsed parent
bool needsAttention(Task task, DateTime now) =>
    task.status.isOpen &&
    task.dueAt != null &&
    daysBetween(now, task.dueAt!) <= 0;

typedef TaskRow = ({Task task, int depth, int nested, bool expanded});

// Places each subtask below its parent when both are shown, without changing
// which tasks are listed or their order. Under a collapsed parent only the
// subtasks that need attention, or all of them when [showAll], stay visible
List<TaskRow> taskRows(
  List<Task> shown,
  Set<String> expanded, {
  bool showAll = false,
  DateTime? now,
}) {
  final at = now ?? DateTime.now();
  final ids = {for (final task in shown) task.id};
  final children = <String, List<Task>>{};
  final roots = <Task>[];
  for (final task in shown) {
    final parent = task.parentTaskId;
    if (parent != null && parent != task.id && ids.contains(parent)) {
      (children[parent] ??= []).add(task);
    } else {
      roots.add(task);
    }
  }
  final pinned = <String, bool>{};
  bool keep(Task task, Set<String> path) => pinned[task.id] ??=
      showAll ||
      needsAttention(task, at) ||
      (children[task.id] ?? const <Task>[]).any(
        (child) => path.add(child.id) && keep(child, path),
      );

  final result = <TaskRow>[];
  final reached = <String>{};
  void place(Task task, int depth, {required bool visible}) {
    if (!reached.add(task.id)) return;
    final nested = children[task.id] ?? const <Task>[];
    final open = expanded.contains(task.id);
    if (visible) {
      result.add((
        task: task,
        depth: depth,
        nested: nested.length,
        expanded: open,
      ));
    }
    for (final child in nested) {
      place(
        child,
        depth + 1,
        visible: visible && (open || keep(child, {child.id})),
      );
    }
  }

  for (final task in roots) {
    place(task, 0, visible: true);
  }
  // Only reachable with a loop in the data, which the database refuses
  for (final task in shown) {
    place(task, 0, visible: true);
  }
  return result;
}

// What a task needs next, as a short label for its row
String? nextAction(Task task) {
  if (!task.requiresProof || !task.status.isOpen) return null;
  if (task.status.isBeingVerified) return null;
  if (!task.hasCriteria) return 'Set criteria';
  return 'Add evidence';
}

String proofLabel(Task task) => switch (task.status) {
  TaskStatus.pending ||
  TaskStatus.inProgress => task.hasCriteria ? 'Needs proof' : 'Needs criteria',
  final status => status.label,
};

// Reopens a done task and clears the message that offered the same
Future<void> reopen(BuildContext context, WidgetRef ref, Task task) {
  ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
  return ref.read(taskStoreProvider).setStatus(task.id, 'reopened');
}

Future<void> markDone(BuildContext context, WidgetRef ref, Task task) async {
  final store = ref.read(taskStoreProvider);
  // Taken before saving: a ticked task often moves to another section, which
  // replaces this row before the save returns
  final messenger = ScaffoldMessenger.maybeOf(context);
  await store.setStatus(task.id, 'done');
  if (messenger == null || !messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text('${task.title} is done.'),
        duration: const Duration(seconds: 4),
        persist: false,
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => store.setStatus(task.id, 'reopened'),
        ),
      ),
    );
}

// The mark in front of a task: a box to tick for everyday tasks, a shield for
// tasks that are finished with proof
class TaskMark extends ConsumerWidget {
  const TaskMark(this.task, {super.key});

  final Task task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = task.status;
    if (task.requiresProof || status == TaskStatus.completed) {
      final proven = status == TaskStatus.completed;
      return SizedBox.square(
        dimension: 48,
        child: Center(
          child: Icon(
            proven ? Icons.verified_user : Icons.shield_outlined,
            size: 22,
            color: proven
                ? context.verdicts.verified
                : status == TaskStatus.rejected
                ? context.verdicts.rejected
                : context.colors.primary,
            semanticLabel: proven ? 'Proven' : 'Needs proof',
          ),
        ),
      );
    }
    final done = status == TaskStatus.done;
    final archived = status == TaskStatus.archived;
    return SizedBox.square(
      dimension: 48,
      child: Checkbox(
        value: done,
        semanticLabel: done ? 'Done, ${task.title}' : 'Mark ${task.title} done',
        onChanged: archived
            ? null
            : (_) => done
                  ? ref.read(taskStoreProvider).setStatus(task.id, 'reopened')
                  : markDone(context, ref, task),
      ),
    );
  }
}

class TaskTile extends ConsumerWidget {
  const TaskTile(
    this.task, {
    super.key,
    this.depth = 0,
    this.nested = 0,
    this.expanded = false,
    this.showParent = true,
  });

  TaskTile.row(TaskRow row, {Key? key})
    : this(
        row.task,
        key: key,
        depth: row.depth,
        nested: row.nested,
        expanded: row.expanded,
      );

  final Task task;

  // Greater than 0 when shown below its parent
  final int depth;

  // Steps listed below this row, which the chevron shows or hides
  final int nested;
  final bool expanded;

  // Off where the steps are listed under their parent's own title
  final bool showParent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(categoriesProvider).value ?? const [];
    final category = categories
        .where((item) => item.id == task.categoryId)
        .firstOrNull;
    final now = DateTime.now();
    final overdue = task.isOverdue(now);
    final due = task.dueAt;
    final all = ref.watch(tasksProvider).value ?? const <Task>[];
    final parent = task.parentTaskId == null
        ? null
        : all.where((item) => item.id == task.parentTaskId).firstOrNull;
    final steps = all
        .where(
          (item) =>
              item.parentTaskId == task.id &&
              item.status != TaskStatus.archived,
        )
        .toList();
    final finished = steps.where((item) => item.status.isFinished).length;
    void toggle() => ref.read(expandedTasksProvider.notifier).toggle(task.id);
    final muted = context.colors.onSurfaceVariant;
    final small = context.text.bodyMedium?.copyWith(color: muted);
    final done = task.status == TaskStatus.done;
    final finishedAt = task.finishedAt;
    final action = nextAction(task);
    final stepCount = Text(
      'Steps $finished of ${steps.length}',
      style: small?.copyWith(color: context.ink),
    );

    final meta = <Widget>[
      if (task.status.isFinished && finishedAt != null)
        Text(
          '${task.status.label} ${formatShort(finishedAt, now)}',
          style: small?.copyWith(
            color: task.status == TaskStatus.completed
                ? context.verdicts.verified
                : muted,
          ),
        )
      else if (due != null)
        Text(
          overdue ? 'Overdue since ${formatDay(due)}' : formatShort(due, now),
          // Every date in a row uses the same face; only the colour differs
          style: small?.copyWith(color: overdue ? context.colors.error : muted),
        ),
      if (steps.isNotEmpty)
        if (nested > 0)
          Semantics(
            button: true,
            excludeSemantics: true,
            label: expanded
                ? 'Hide steps, $finished of ${steps.length} done'
                : 'Show steps, $finished of ${steps.length} done',
            child: InkWell(onTap: toggle, child: stepCount),
          )
        else
          stepCount,
      if (task.requiresProof && task.status.isOpen)
        Text(
          proofLabel(task),
          style: task.status == TaskStatus.rejected
              ? small?.copyWith(color: context.verdicts.rejected)
              : small,
        ),
      if (task.status == TaskStatus.archived) Text('Archived', style: small),
      if (task.priority.index > TaskPriority.medium.index)
        Text(task.priority.label, style: small?.copyWith(color: context.ink)),
      if (category != null)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: parseColor(category.color),
                shape: BoxShape.circle,
              ),
              child: const SizedBox.square(dimension: 8),
            ),
            const SizedBox(width: 6),
            Flexible(child: Text(category.name, style: small)),
          ],
        ),
    ];

    final row = InkWell(
      onTap: () => context.push('/task/${task.id}'),
      child: Container(
        constraints: const BoxConstraints(minHeight: 60),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.rule)),
        ),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Transform.translate(
                offset: const Offset(-12, 0),
                child: TaskMark(task),
              ),
            ),
            Expanded(
              child: Transform.translate(
                offset: const Offset(-10, 0),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.title,
                        style: context.text.titleMedium?.copyWith(
                          color: done ? muted : null,
                          fontSize: depth > 0 ? 15 : null,
                          fontVariations: done || depth > 0
                              ? const [FontVariation.weight(500)]
                              : null,
                        ),
                      ),
                      if (parent != null && depth == 0 && showParent)
                        _PartOf(parent),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        MetaLine(meta),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (done)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 110),
                child: TextButton(
                  style: TextButton.styleFrom(foregroundColor: muted),
                  onPressed: () => reopen(context, ref, task),
                  child: const Text('Undo'),
                ),
              )
            else if (action != null && depth == 0)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 130),
                child: TextButton(
                  onPressed: () => context.push(
                    action == 'Set criteria'
                        ? '/task/${task.id}/criteria'
                        : '/task/${task.id}/evidence',
                  ),
                  child: Text(action, textAlign: TextAlign.end),
                ),
              ),
            if (nested > 0)
              Semantics(
                expanded: expanded,
                child: IconButton(
                  tooltip: expanded ? 'Hide steps' : 'Show steps',
                  onPressed: toggle,
                  icon: AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(Icons.expand_more, color: muted),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (depth == 0) return row;
    return Semantics(
      label: parent == null ? 'Step' : 'Step of ${parent.title}',
      child: Padding(
        padding: EdgeInsets.only(left: 34.0 * (depth > 2 ? 2 : depth)),
        child: row,
      ),
    );
  }
}

// Opens the main task of a step that is shown on its own
class _PartOf extends StatelessWidget {
  const _PartOf(this.parent);

  final Task parent;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      onTap: () => context.push('/task/${parent.id}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          'Part of ${parent.title}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text.bodyMedium?.copyWith(
            color: context.colors.onSurfaceVariant,
            decoration: TextDecoration.underline,
            decorationColor: context.rule,
          ),
        ),
      ),
    ),
  );
}

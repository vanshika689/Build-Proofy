import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/sync_controller.dart';
import '../../core/data/task_models.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import 'task_tile.dart';

enum TaskFilter {
  open('Open'),
  needsYou('Waiting for you'),
  review('In review'),
  verified('Proven'),
  done('Done'),
  archived('Archived');

  const TaskFilter(this.label);

  final String label;

  bool accepts(Task task) => switch (this) {
    open => task.status.isOpen,
    needsYou =>
      task.status.isOpen &&
          !task.status.isBeingVerified &&
          task.status != TaskStatus.pending &&
          task.status != TaskStatus.inProgress,
    review => task.status.isBeingVerified,
    verified => task.status == TaskStatus.completed,
    done => task.status == TaskStatus.done,
    archived => task.status == TaskStatus.archived,
  };
}

enum TaskOrder {
  due('Due date'),
  priority('Priority'),
  newest('Newest first'),
  title('Title');

  const TaskOrder(this.label);

  final String label;

  int compare(Task a, Task b) {
    final far = DateTime(9999);
    final result = switch (this) {
      due => (a.dueAt ?? far).compareTo(b.dueAt ?? far),
      priority => b.priority.index.compareTo(a.priority.index),
      // Tasks that are not sent yet have no date and are the newest
      newest => (b.createdAt ?? far).compareTo(a.createdAt ?? far),
      title => 0,
    };
    return result != 0
        ? result
        : a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }
}

class TaskListScreen extends ConsumerStatefulWidget {
  const TaskListScreen({super.key});

  @override
  ConsumerState<TaskListScreen> createState() => _TaskListScreenState();
}

class _TaskListScreenState extends ConsumerState<TaskListScreen> {
  final _search = TextEditingController();
  TaskFilter _filter = TaskFilter.open;
  TaskOrder _order = TaskOrder.due;
  String? _category;
  String? _tag;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _chooseOptions() => showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => Consumer(
      builder: (context, ref, _) => StatefulBuilder(
        builder: (context, setSheet) {
          final categories = ref.watch(categoriesProvider).value ?? const [];
          final tags = ref.watch(tagsProvider).value ?? const [];
          void change(VoidCallback update) {
            setState(update);
            setSheet(() {});
          }

          Widget chips<T>(
            String title,
            List<(T, String)> options,
            T selected,
            void Function(T) onSelected,
          ) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionTitle(title),
              Wrap(
                spacing: Spacing.sm,
                children: [
                  for (final (value, label) in options)
                    ChoiceChip(
                      label: Text(label),
                      selected: value == selected,
                      onSelected: (_) => change(() => onSelected(value)),
                    ),
                ],
              ),
            ],
          );

          return SingleChildScrollView(
            padding: const EdgeInsets.all(Spacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                chips(
                  'Sort by',
                  [for (final order in TaskOrder.values) (order, order.label)],
                  _order,
                  (value) => _order = value,
                ),
                if (categories.isNotEmpty)
                  chips<String?>(
                    'Category',
                    [
                      (null, 'All'),
                      for (final item in categories) (item.id, item.name),
                    ],
                    _category,
                    (value) => _category = value,
                  ),
                if (tags.isNotEmpty)
                  chips<String?>(
                    'Tag',
                    [
                      (null, 'All'),
                      for (final item in tags) (item.id, item.name),
                    ],
                    _tag,
                    (value) => _tag = value,
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tasks = ref.watch(tasksProvider).value;
    if (tasks == null) return const LoadingNotice();
    final words = _search.text.trim().toLowerCase();
    final shown =
        tasks
            .where(
              (task) =>
                  _filter.accepts(task) &&
                  (_category == null || task.categoryId == _category) &&
                  (_tag == null || task.tagIds.contains(_tag)) &&
                  (words.isEmpty ||
                      task.title.toLowerCase().contains(words) ||
                      task.description.toLowerCase().contains(words)),
            )
            .toList()
          ..sort(_order.compare);
    final narrowed = words.isNotEmpty || _category != null || _tag != null;
    final rows = taskRows(
      shown,
      ref.watch(expandedTasksProvider),
      showAll: narrowed,
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Spacing.md,
            Spacing.sm,
            Spacing.sm,
            0,
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    labelText: 'Search tasks',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: words.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(_search.clear),
                          ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Sort and filter',
                isSelected: _category != null || _tag != null,
                icon: const Icon(Icons.tune),
                onPressed: _chooseOptions,
              ),
            ],
          ),
        ),
        SizedBox(
          width: double.infinity,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: Spacing.md,
              vertical: Spacing.sm,
            ),
            child: Row(
              children: [
                for (final filter in TaskFilter.values)
                  Padding(
                    padding: const EdgeInsets.only(right: Spacing.sm),
                    child: ChoiceChip(
                      label: Text(filter.label),
                      selected: filter == _filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: ref.read(syncProvider.notifier).sync,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(
                Spacing.md,
                Spacing.xs,
                Spacing.md,
                96,
              ),
              itemCount: rows.isEmpty ? 1 : rows.length,
              itemBuilder: (context, index) => Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: rows.isEmpty
                      ? _Empty(
                          narrowed: narrowed,
                          filter: _filter,
                          onReset: () => setState(() {
                            _search.clear();
                            _category = _tag = null;
                          }),
                        )
                      : TaskTile.row(
                          rows[index],
                          key: ValueKey(rows[index].task.id),
                        ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({
    required this.narrowed,
    required this.filter,
    required this.onReset,
  });

  final bool narrowed;
  final TaskFilter filter;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) => narrowed
      ? StateNotice(
          title: 'No matches',
          text: 'No task fits this search.',
          action: 'Clear search',
          onAction: onReset,
        )
      : StateNotice(
          title: 'No tasks',
          text: switch (filter) {
            TaskFilter.open => 'You have no open tasks.',
            TaskFilter.needsYou => 'Nothing is waiting for you.',
            TaskFilter.review => 'Nothing is being verified.',
            TaskFilter.verified => 'Tasks finished with proof appear here.',
            TaskFilter.done => 'Tasks you tick off appear here.',
            TaskFilter.archived => 'Archived tasks appear here.',
          },
          action: filter == TaskFilter.open ? 'Create a task' : null,
          onAction: () => context.push('/new-task'),
        );
}

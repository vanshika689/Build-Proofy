import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/sync_controller.dart';
import '../../core/data/task_models.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../tasks/task_tile.dart';

// All days of a month, with empty places before the first one
List<DateTime?> monthCells(DateTime month, int firstWeekday) {
  final first = DateTime(month.year, month.month);
  final count = DateTime(month.year, month.month + 1, 0).day;
  final lead = (first.weekday % 7 - firstWeekday + 7) % 7;
  return [
    for (var i = 0; i < lead; i++) null,
    for (var day = 1; day <= count; day++)
      DateTime(month.year, month.month, day),
  ];
}

class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  DateTime _selected = dayOf(DateTime.now());
  late DateTime _month = DateTime(_selected.year, _selected.month);

  void _move(int months) => setState(() {
    _month = DateTime(_month.year, _month.month + months);
    final today = dayOf(DateTime.now());
    _selected = today.year == _month.year && today.month == _month.month
        ? today
        : _month;
  });

  @override
  Widget build(BuildContext context) {
    final tasks = ref.watch(tasksProvider).value;
    if (tasks == null) return const LoadingNotice();
    final byDay = <DateTime, List<Task>>{};
    for (final task in tasks) {
      if (task.dueAt == null || task.status == TaskStatus.archived) continue;
      (byDay[dayOf(task.dueAt!)] ??= []).add(task);
    }
    final shown = [...?byDay[_selected]]
      ..sort((a, b) => a.dueAt!.compareTo(b.dueAt!));
    final local = MaterialLocalizations.of(context);
    final start = local.firstDayOfWeekIndex;
    final today = dayOf(DateTime.now());

    return PageBody(
      onRefresh: ref.read(syncProvider.notifier).sync,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Previous month',
              icon: const Icon(Icons.chevron_left),
              onPressed: () => _move(-1),
            ),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  DateFormat.yMMMM().format(_month),
                  textAlign: TextAlign.center,
                  style: context.text.titleMedium,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Next month',
              icon: const Icon(Icons.chevron_right),
              onPressed: () => _move(1),
            ),
          ],
        ),
        ExcludeSemantics(
          child: Row(
            children: [
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Center(
                    child: Muted(local.narrowWeekdays[(start + i) % 7]),
                  ),
                ),
            ],
          ),
        ),
        GridView(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisExtent: 52,
          ),
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (final day in monthCells(_month, start))
              if (day == null)
                const SizedBox.shrink()
              else
                _DayCell(
                  day: day,
                  selected: day == _selected,
                  today: day == today,
                  tasks: byDay[day] ?? const [],
                  onTap: () => setState(() => _selected = day),
                ),
          ],
        ),
        SectionTitle(
          formatDay(_selected),
          action: 'Add task',
          onAction: () => context.push(
            '/new-task?day=${DateFormat('yyyy-MM-dd').format(_selected)}',
          ),
        ),
        if (shown.isEmpty) const Muted('Nothing is due on this day.'),
        for (final task in shown) TaskTile(task),
      ],
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.selected,
    required this.today,
    required this.tasks,
    required this.onTap,
  });

  final DateTime day;
  final bool selected;
  final bool today;
  final List<Task> tasks;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label:
          '${DateFormat.yMMMMd().format(day)}'
          '${tasks.isEmpty ? '' : ', ${plural(tasks.length, 'task')} due'}',
      excludeSemantics: true,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Material(
          color: selected ? colors.primary : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: today && !selected
                ? BorderSide(color: colors.primary)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${day.day}',
                    style: context.text.bodyLarge?.copyWith(
                      color: selected ? colors.onPrimary : null,
                    ),
                  ),
                  SizedBox(
                    height: 8,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final task in tasks.take(3))
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 1),
                            child: Icon(
                              Icons.circle,
                              size: 6,
                              color: selected
                                  ? colors.onPrimary
                                  : statusColor(context, task.status),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:math';

import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../tasks/task_detail_screen.dart';

class InsightsScreen extends StatelessWidget {
  const InsightsScreen({super.key});

  @override
  Widget build(BuildContext context) => DocumentView(
    path: '/analytics',
    builder: (context, data) {
      final totals = data['totals'] as Json;
      final week = data['week'] as Json;
      final month = data['month'] as Json;
      final outcomes = data['outcomes'] as Json;
      final categories = (data['categories'] as List).cast<Json>();
      final recent = (data['recent'] as List).cast<Json>();
      final tried = outcomes.values.fold(0, (sum, n) => sum + (n as int));

      if (totals['total'] == 0 && recent.isEmpty) {
        return const [
          StateNotice(
            title: 'Nothing to show yet',
            text: 'Your progress appears here after your first task.',
          ),
        ];
      }
      return [
        _Figures([
          ('Proven', totals['completed'] as int),
          ('Done', totals['done'] as int? ?? 0),
          (
            'Open',
            (totals['total'] as int) -
                (totals['completed'] as int) -
                (totals['done'] as int? ?? 0),
          ),
          ('Overdue', totals['overdue'] as int),
        ]),
        const SectionTitle('Proven per day'),
        DailyChart(days: (data['days'] as List).cast<Json>()),
        const SectionTitle('Compared with before'),
        _Comparison(label: 'This week', before: 'last week', period: week),
        _Comparison(label: 'This month', before: 'last month', period: month),
        if (tried > 0) ...[
          SectionTitle(
            'Results',
            action: 'History',
            onAction: () => context.push('/history'),
          ),
          for (final MapEntry(key: outcome, value: label)
              in outcomeLabels.entries)
            if (outcomes[outcome] case final int count)
              _Share(
                label: label,
                value: '$count',
                share: count / tried,
                color: outcomeColor(context, outcome),
              ),
        ],
        if (categories.isNotEmpty) ...[
          const SectionTitle('By category'),
          const Muted('Average progress toward proof'),
          const SizedBox(height: Spacing.sm),
          for (final item in categories)
            _Share(
              label: item['name'] as String,
              value:
                  '${item['progress'] ?? 0}%, '
                  '${item['completed']} of ${item['total']} proven'
                  '${(item['done'] as int? ?? 0) > 0 ? ', ${item['done']} done' : ''}',
              share: (item['progress'] as num? ?? 0) / 100,
              color: context.colors.primary,
            ),
        ],
        if (recent.isNotEmpty) ...[
          const SectionTitle('Recent activity'),
          for (final item in recent)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(item['taskTitle'] as String),
              subtitle: Text(
                '${activityLabel(item['action'] as String)}, '
                '${formatMoment(readTime(item['createdAt'])!)}',
              ),
              onTap: () => context.push('/task/${item['taskId']}'),
            ),
        ],
      ];
    },
  );
}

class _Figures extends StatelessWidget {
  const _Figures(this.figures);

  final List<(String, int)> figures;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: Spacing.xl,
    runSpacing: Spacing.md,
    children: [
      for (final (label, value) in figures)
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$value', style: context.text.displaySmall),
              Muted(label),
            ],
          ),
        ),
    ],
  );
}

class _Comparison extends StatelessWidget {
  const _Comparison({
    required this.label,
    required this.before,
    required this.period,
  });

  final String label;
  final String before;
  final Json period;

  @override
  Widget build(BuildContext context) {
    final tried = period['verifications'] as int;
    return Padding(
      padding: const EdgeInsets.only(bottom: Spacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label: ${plural(period['completed'] as int, 'task')} proven'
            '${(period['done'] as int? ?? 0) > 0 ? ', ${period['done']} done' : ''}',
            style: context.text.bodyLarge,
          ),
          Muted(
            '${period['completedBefore']} $before. '
            '${tried == 0 ? 'No verifications yet.' : '${period['accepted']} of $tried verifications succeeded.'}',
          ),
        ],
      ),
    );
  }
}

class _Share extends StatelessWidget {
  const _Share({
    required this.label,
    required this.value,
    required this.share,
    required this.color,
  });

  final String label;
  final String value;
  final double share;
  final Color color;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Padding(
      padding: const EdgeInsets.only(bottom: Spacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LabeledValue(label, value),
          const SizedBox(height: Spacing.xs),
          ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: share.clamp(0, 1),
                minHeight: 8,
                color: color,
                backgroundColor: context.colors.outlineVariant,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

// One bar per day. Touching the chart reads the value of a day
class DailyChart extends StatefulWidget {
  const DailyChart({super.key, required this.days});

  final List<Json> days;

  @override
  State<DailyChart> createState() => _DailyChartState();
}

class _DailyChartState extends State<DailyChart> {
  int? _selected;

  static String _day(Json item) =>
      DateFormat('d MMM').format(DateTime.parse(item['date'] as String));

  @override
  Widget build(BuildContext context) {
    final days = widget.days;
    if (days.isEmpty) return const SizedBox.shrink();
    final values = [for (final item in days) item['completed'] as int];
    final total = values.fold(0, (sum, value) => sum + value);
    final highest = values.reduce(max);
    final selected = _selected;
    final chosen = selected != null && selected < days.length
        ? '${_day(days[selected])}: ${values[selected]} proven'
        : '$total in the last ${days.length} days';
    // An empty chart is a blank box, so a quiet line stands in for it
    if (total == 0) {
      return Padding(
        padding: const EdgeInsets.only(bottom: Spacing.sm),
        child: Muted(
          'Nothing proven in the last ${days.length} days. '
          'Tasks you finish with proof appear here by day.',
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(chosen, style: context.text.bodyLarge),
        const SizedBox(height: Spacing.sm),
        Semantics(
          label:
              'Bar chart of the last ${days.length} days. '
              '${[for (final (i, value) in values.indexed)
                if (value > 0) '${_day(days[i])}: $value'].join(', ')}',
          excludeSemantics: true,
          child: LayoutBuilder(
            builder: (context, constraints) {
              void select(Offset position) => setState(
                () => _selected =
                    (position.dx / constraints.maxWidth * days.length)
                        .floor()
                        .clamp(0, days.length - 1),
              );
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (details) => select(details.localPosition),
                onHorizontalDragUpdate: (details) =>
                    select(details.localPosition),
                child: CustomPaint(
                  size: Size(constraints.maxWidth, 132),
                  painter: _BarPainter(
                    values: values,
                    highest: max(highest, 1),
                    selected: selected,
                    color: context.colors.primary,
                    line: context.colors.outlineVariant,
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: Spacing.xs),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: Spacing.md,
          children: [
            Text(
              '${_day(days.first)} to ${_day(days.last)}',
              style: context.text.labelMedium,
            ),
            Text('Most in a day: $highest', style: context.text.labelMedium),
          ],
        ),
      ],
    );
  }
}

class _BarPainter extends CustomPainter {
  const _BarPainter({
    required this.values,
    required this.highest,
    required this.selected,
    required this.color,
    required this.line,
  });

  final List<int> values;
  final int highest;
  final int? selected;
  final Color color;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    final step = size.width / values.length;
    final base = size.height - 1;
    canvas.drawLine(
      Offset(0, base),
      Offset(size.width, base),
      Paint()..color = line,
    );
    for (final (index, value) in values.indexed) {
      if (value == 0) continue;
      final dimmed = selected != null && selected != index;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTRB(
            index * step + 1,
            base - value / highest * (base - 4),
            (index + 1) * step - 1,
            base,
          ),
          topLeft: const Radius.circular(4),
          topRight: const Radius.circular(4),
        ),
        Paint()..color = dimmed ? color.withValues(alpha: 0.4) : color,
      );
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.values != values ||
      old.selected != selected ||
      old.color != color ||
      old.line != line;
}

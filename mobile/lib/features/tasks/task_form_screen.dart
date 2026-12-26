import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_models.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/notifications/reminders.dart';
import '../settings/labels_screen.dart';

// New tasks open as a sheet from the bottom; editing opens as a page.
// Only the title is needed. Everything else waits under More options
class TaskFormScreen extends ConsumerStatefulWidget {
  const TaskFormScreen({
    super.key,
    this.taskId,
    this.parentId,
    this.day,
    this.asSheet = false,
  });

  final String? taskId;
  final String? parentId;
  final DateTime? day;
  final bool asSheet;

  @override
  ConsumerState<TaskFormScreen> createState() => _TaskFormScreenState();
}

class _TaskFormScreenState extends ConsumerState<TaskFormScreen> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _description = TextEditingController();
  final _step = TextEditingController();
  // The task as it was when editing started, so a change that arrives in the
  // meantime is detected as a conflict instead of being overwritten
  Task? _original;
  TaskPriority _priority = TaskPriority.medium;
  TaskRecurrence? _recurrence;
  DateTime? _due;
  DateTime? _remind;
  String? _category;
  Set<String> _tags = {};
  bool _requiresProof = false;
  final _steps = <String>[];
  bool _more = false;
  bool _edited = false;

  bool get _isStep =>
      widget.parentId != null || _original?.parentTaskId != null;

  @override
  void initState() {
    super.initState();
    final day = widget.day;
    if (day != null) _due = DateTime(day.year, day.month, day.day, 18);
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _step.dispose();
    super.dispose();
  }

  void _load(Task task) {
    _original = task;
    _title.text = task.title;
    _description.text = task.description;
    _priority = task.priority;
    _recurrence = task.recurrence;
    _due = task.dueAt;
    _remind = task.remindAt;
    _category = task.categoryId;
    _tags = task.tagIds.toSet();
    _requiresProof = task.requiresProof;
  }

  // A tap on a chip, picker or switch closes the keyboard, so it can't hide
  // the button or come back after a menu closes
  static void _closeKeyboard([Object? _]) =>
      FocusManager.instance.primaryFocus?.unfocus();

  void _change(VoidCallback update) => setState(() {
    _edited = true;
    update();
  });

  Future<DateTime?> _pickDay(DateTime? current) async {
    final now = DateTime.now();
    final start = current ?? DateTime(now.year, now.month, now.day, 18);
    final day = await showDatePicker(
      context: context,
      initialDate: start,
      firstDate: DateTime(start.year < now.year ? start.year : now.year - 1),
      lastDate: DateTime(now.year + 10),
    );
    if (day == null) return null;
    return DateTime(day.year, day.month, day.day, start.hour, start.minute);
  }

  Future<DateTime?> _pickTime(DateTime start) async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(start),
    );
    if (time == null) return null;
    return DateTime(start.year, start.month, start.day, time.hour, time.minute);
  }

  void _setDue(DateTime? picked) {
    final preferences = ref.read(profileProvider)?['preferences'] as Json?;
    final lead = preferences?['reminderLeadMinutes'] as int? ?? 60;
    _change(() {
      final before = _due;
      _due = picked;
      if (picked == null) {
        _recurrence = null;
        _remind = null;
        return;
      }
      // Keeps the distance of an existing reminder, or suggests one
      _remind = before != null && _remind != null
          ? picked.subtract(before.difference(_remind!))
          : _original == null
          ? picked.subtract(Duration(minutes: lead))
          : _remind;
    });
  }

  DateTime _onDay(int offset) {
    final now = DateTime.now();
    final time = _due ?? DateTime(now.year, now.month, now.day, 18);
    final day = now.add(Duration(days: offset));
    return DateTime(day.year, day.month, day.day, time.hour, time.minute);
  }

  void _addStep() {
    final title = _step.text.trim();
    if (title.isEmpty) return;
    _change(() => _steps.add(title));
    _step.clear();
  }

  Future<void> _save() async {
    _addStep();
    final invalid = _form.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      await Scrollable.ensureVisible(invalid.first.context, alignment: 0.2);
      return;
    }
    if (_recurrence != null && _due == null) {
      showMessage(context, 'A repeating task needs a due date.');
      return;
    }
    final store = ref.read(taskStoreProvider);
    final values = {
      'title': _title.text.trim(),
      'description': _description.text.trim(),
      'priority': _priority.name,
      'dueAt': _due?.toUtc().toIso8601String(),
      'remindAt': _remind?.toUtc().toIso8601String(),
      'recurrence': _recurrence?.name,
      'categoryId': _category,
      'tagIds': _tags.toList(),
      'requiresProof': _requiresProof,
    };
    final original = _original;
    if (original != null) {
      await store.updateTask(original, values);
    }
    final id =
        original?.id ??
        await store.createTask({...values, 'parentTaskId': widget.parentId});
    if (original == null) {
      for (final step in _steps) {
        await store.createTask({'title': step, 'parentTaskId': id});
      }
    }
    if (_remind?.isAfter(DateTime.now()) ?? false) {
      final reminders = ref.read(reminderServiceProvider);
      if (!await reminders.isAllowed()) await reminders.requestPermission();
    }
    if (!mounted) return;
    setState(() => _edited = false);
    if (original == null && _requiresProof) {
      // The next thing a proof task needs is its criteria
      context.pushReplacement('/task/$id');
    } else {
      context.canPop() ? context.pop() : context.go('/today');
    }
  }

  @override
  Widget build(BuildContext context) {
    final taskId = widget.taskId;
    if (taskId != null && _original == null) {
      final task = ref.watch(taskProvider(taskId));
      if (task.value == null) {
        return Scaffold(
          appBar: AppBar(),
          body: task.isLoading
              ? const LoadingNotice()
              : const PageBody(
                  children: [
                    StateNotice(
                      title: 'Task not found.',
                      text: 'It may have been deleted.',
                    ),
                  ],
                ),
        );
      }
      _load(task.value!);
    }

    final fields = _fields(context);
    final guarded = PopScope(
      canPop: !_edited,
      onPopInvokedWithResult: (popped, _) async {
        if (popped) return;
        final leave = await confirm(
          context,
          title: 'Discard changes?',
          text: 'Your changes to this task are not saved.',
          action: 'Discard',
          destructive: true,
        );
        if (!leave || !context.mounted) return;
        setState(() => _edited = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          // Opened from the app icon, the sheet can be the only page
          context.canPop() ? context.pop() : context.go('/today');
        });
      },
      child: Form(key: _form, child: fields),
    );
    if (widget.asSheet) return guarded;
    return Scaffold(
      appBar: AppBar(title: Text(taskId != null ? 'Edit task' : 'New task')),
      body: guarded,
    );
  }

  Widget _fields(BuildContext context) {
    final categories = ref.watch(categoriesProvider).value ?? const [];
    final tags = ref.watch(tagsProvider).value ?? const [];
    final creating = _original == null;
    final due = _due;
    final now = DateTime.now();
    final dueDay = due == null ? null : daysBetween(now, due);
    final label = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final proofSwitch = _ProofSwitch(
      value: _requiresProof,
      onChanged: (value) => _change(() => _requiresProof = value),
    );
    final moreSummary = [
      if (_description.text.trim().isNotEmpty) 'notes',
      if (_remind != null) 'reminder',
      if (_recurrence != null) _recurrence!.label.toLowerCase(),
      if (_priority != TaskPriority.medium)
        '${_priority.label.toLowerCase()} priority',
      if (_category != null)
        categories.where((c) => c.id == _category).firstOrNull?.name ?? '',
      if (_tags.isNotEmpty) plural(_tags.length, 'tag'),
    ].where((part) => part.isNotEmpty).toList();

    final button = FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: context.colors.secondary,
        foregroundColor: context.colors.onSecondary,
      ),
      onPressed: _save,
      child: Text(
        !creating
            ? 'Save'
            : _isStep
            ? 'Add step'
            : 'Create task',
      ),
    );
    // A page already shrinks above the keyboard; a sheet doesn't
    final keyboard = widget.asSheet
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final scroll = SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        Spacing.page,
        widget.asSheet ? 0 : Spacing.sm,
        Spacing.page,
        Spacing.md,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.asSheet && _isStep) Text('New step', style: label),
              TextFormField(
                controller: _title,
                autofocus: creating,
                maxLength: 160,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                onTapOutside: _closeKeyboard,
                style: context.text.headlineSmall?.copyWith(fontSize: 26),
                decoration: InputDecoration(
                  hintText: _isStep ? 'Name the step' : 'What needs doing?',
                  hintStyle: context.text.headlineSmall?.copyWith(
                    fontSize: 26,
                    color: context.faint,
                  ),
                  counterText: '',
                  semanticCounterText: '',
                  labelText: widget.asSheet ? null : 'Title',
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: context.ink),
                  ),
                ),
                onChanged: (_) => _change(() {}),
                validator: (value) =>
                    (value ?? '').trim().isEmpty ? 'Enter a title.' : null,
              ),
              const SizedBox(height: Spacing.md),
              Text('Due', style: label),
              const SizedBox(height: Spacing.sm),
              Wrap(
                spacing: Spacing.sm,
                runSpacing: Spacing.sm,
                children: [
                  ChoiceChip(
                    label: const Text('No date'),
                    selected: due == null,
                    onSelected: (_) => _setDue(null),
                  ),
                  ChoiceChip(
                    label: const Text('Today'),
                    selected: dueDay == 0,
                    onSelected: (_) => _setDue(_onDay(0)),
                  ),
                  ChoiceChip(
                    label: const Text('Tomorrow'),
                    selected: dueDay == 1,
                    onSelected: (_) => _setDue(_onDay(1)),
                  ),
                  ChoiceChip(
                    avatar: Icon(
                      Icons.calendar_today_outlined,
                      size: 16,
                      color: due != null && dueDay != 0 && dueDay != 1
                          ? context.colors.surface
                          : context.ink,
                    ),
                    label: Text(
                      due != null && dueDay != 0 && dueDay != 1
                          ? formatDay(due)
                          : 'Pick a date',
                    ),
                    selected: due != null && dueDay != 0 && dueDay != 1,
                    onSelected: (_) async {
                      final picked = await _pickDay(due);
                      if (picked != null) _setDue(picked);
                    },
                  ),
                  if (due != null)
                    ActionChip(
                      avatar: Icon(
                        Icons.schedule,
                        size: 16,
                        color: context.ink,
                      ),
                      label: Text(formatTime(due)),
                      tooltip: 'Change the time',
                      onPressed: () async {
                        final picked = await _pickTime(due);
                        if (picked != null) _setDue(picked);
                      },
                    ),
                ],
              ),
              if (creating && !_isStep) ...[
                const SizedBox(height: Spacing.md + 4),
                Text('Steps', style: label),
                for (final (index, step) in _steps.indexed)
                  Container(
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: context.rule)),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.check_box_outline_blank,
                          size: 20,
                          color: context.faint,
                        ),
                        const SizedBox(width: Spacing.md - 4),
                        Expanded(
                          child: Text(step, style: context.text.bodyLarge),
                        ),
                        IconButton(
                          tooltip: 'Remove $step',
                          icon: Icon(
                            Icons.close,
                            size: 18,
                            color: context.colors.onSurfaceVariant,
                          ),
                          onPressed: () =>
                              _change(() => _steps.removeAt(index)),
                        ),
                      ],
                    ),
                  ),
                TextField(
                  controller: _step,
                  maxLength: 160,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.next,
                  onTapOutside: _closeKeyboard,
                  decoration: InputDecoration(
                    hintText: 'Add a step',
                    hintStyle: context.text.bodyLarge?.copyWith(
                      color: context.colors.primary,
                      fontVariations: const [FontVariation.weight(600)],
                    ),
                    prefixIcon: Icon(Icons.add, color: context.colors.primary),
                    prefixIconConstraints: const BoxConstraints(minWidth: 32),
                    counterText: '',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                  ),
                  onSubmitted: (_) => _addStep(),
                ),
              ],
              if (!_isStep) ...[
                const SizedBox(height: Spacing.sm),
                proofSwitch,
              ],
              _MoreOptions(
                open: _more,
                summary: moreSummary,
                onToggle: () => setState(() => _more = !_more),
                children: [
                  if (_isStep) proofSwitch,
                  TextFormField(
                    controller: _description,
                    minLines: 2,
                    maxLines: 8,
                    maxLength: 5000,
                    textCapitalization: TextCapitalization.sentences,
                    onTapOutside: _closeKeyboard,
                    decoration: const InputDecoration(
                      labelText: 'Notes',
                      helperText: 'Details here also make better criteria',
                      alignLabelWithHint: true,
                    ),
                    onChanged: (_) => _change(() {}),
                  ),
                  _TimeRow(
                    label: 'Reminder',
                    value: _remind,
                    none: 'No reminder',
                    onPick: () async {
                      final day = await _pickDay(_remind ?? _due);
                      if (day == null) return;
                      final picked = await _pickTime(day);
                      if (picked != null) _change(() => _remind = picked);
                    },
                    onClear: () => _change(() => _remind = null),
                  ),
                  const SizedBox(height: Spacing.sm),
                  DropdownButtonFormField<TaskRecurrence?>(
                    key: ValueKey(_recurrence),
                    initialValue: _recurrence,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Repeat',
                      helperText:
                          'The next one appears when this one is finished',
                    ),
                    items: [
                      const DropdownMenuItem(child: Text('Never')),
                      for (final value in TaskRecurrence.values)
                        DropdownMenuItem(
                          value: value,
                          child: Text(value.label),
                        ),
                    ],
                    onTap: _closeKeyboard,
                    onChanged: (value) => _change(() => _recurrence = value),
                  ),
                  const SizedBox(height: Spacing.md),
                  Text('Priority', style: label),
                  const SizedBox(height: Spacing.sm),
                  Wrap(
                    spacing: Spacing.sm,
                    runSpacing: Spacing.sm,
                    children: [
                      for (final value in TaskPriority.values)
                        ChoiceChip(
                          label: Text(value.label),
                          selected: value == _priority,
                          onSelected: (_) => _change(() => _priority = value),
                        ),
                    ],
                  ),
                  const SizedBox(height: Spacing.md),
                  _LabelHeading(
                    text: 'Category',
                    action: 'New category',
                    onAction: () async {
                      final id = await editCategory(context, ref);
                      if (id != null) _change(() => _category = id);
                    },
                  ),
                  Wrap(
                    spacing: Spacing.sm,
                    runSpacing: Spacing.sm,
                    children: [
                      ChoiceChip(
                        label: const Text('None'),
                        selected: _category == null,
                        onSelected: (_) => _change(() => _category = null),
                      ),
                      for (final item in categories)
                        ChoiceChip(
                          label: Text(item.name),
                          selected: item.id == _category,
                          onSelected: (_) => _change(() => _category = item.id),
                        ),
                    ],
                  ),
                  const SizedBox(height: Spacing.md),
                  _LabelHeading(
                    text: 'Tags',
                    action: 'New tag',
                    onAction: () async {
                      final id = await createTag(context, ref);
                      if (id != null) _change(() => _tags = {..._tags, id});
                    },
                  ),
                  if (tags.isEmpty)
                    const Muted('Tags help you find related tasks.')
                  else
                    Wrap(
                      spacing: Spacing.sm,
                      runSpacing: Spacing.sm,
                      children: [
                        for (final item in tags)
                          FilterChip(
                            label: Text(item.name),
                            selected: _tags.contains(item.id),
                            onSelected: (selected) => _change(
                              () => _tags = {
                                for (final id in _tags)
                                  if (id != item.id) id,
                                if (selected) item.id,
                              },
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    // The button stays in sight just above the keyboard
    return Column(
      mainAxisSize: widget.asSheet ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          fit: widget.asSheet ? FlexFit.loose : FlexFit.tight,
          child: scroll,
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: context.rule)),
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              Spacing.page,
              Spacing.sm,
              Spacing.page,
              Spacing.sm +
                  (keyboard > 0
                      ? keyboard
                      : MediaQuery.paddingOf(context).bottom),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: SizedBox(width: double.infinity, child: button),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ProofSwitch extends StatelessWidget {
  const _ProofSwitch({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      border: Border(
        top: BorderSide(color: context.rule),
        bottom: BorderSide(color: context.rule),
      ),
    ),
    child: SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: value,
      onChanged: onChanged,
      title: Text('Require proof', style: context.text.titleMedium),
      subtitle: const Text(
        "You'll finish it by adding evidence, not by ticking it off. "
        'You can change this later.',
      ),
    ),
  );
}

// Holds the settings most tasks never need. Closed until opened
class _MoreOptions extends StatelessWidget {
  const _MoreOptions({
    required this.open,
    required this.summary,
    required this.onToggle,
    required this.children,
  });

  final bool open;
  final List<String> summary;
  final VoidCallback onToggle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        button: true,
        expanded: open,
        child: InkWell(
          onTap: onToggle,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('More options', style: context.text.bodyLarge),
                        Text(
                          summary.isEmpty
                              ? 'Notes, reminder, repeat, priority, category, tags'
                              : 'Set: ${summary.join(', ')}',
                          style: context.text.bodySmall?.copyWith(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(
                      Icons.expand_more,
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      if (open)
        Padding(
          padding: const EdgeInsets.only(bottom: Spacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
    ],
  );
}

class _LabelHeading extends StatelessWidget {
  const _LabelHeading({
    required this.text,
    required this.action,
    required this.onAction,
  });

  final String text;
  final String action;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          text,
          style: context.text.bodySmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ),
      TextButton(onPressed: onAction, child: Text(action)),
    ],
  );
}

class _TimeRow extends StatelessWidget {
  const _TimeRow({
    required this.label,
    required this.value,
    required this.none,
    required this.onPick,
    required this.onClear,
  });

  final String label;
  final DateTime? value;
  final String none;
  final VoidCallback onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: Text(value == null ? none : formatMoment(value!)),
    onTap: onPick,
    trailing: value == null
        ? const Icon(Icons.chevron_right)
        : IconButton(
            tooltip: 'Remove ${label.toLowerCase()}',
            icon: const Icon(Icons.close),
            onPressed: onClear,
          ),
  );
}

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/local_database.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/design/proof_seal.dart';
import '../../core/format.dart';

const _fieldLabels = {
  'title': 'Title',
  'description': 'Description',
  'priority': 'Priority',
  'dueAt': 'Due date',
  'remindAt': 'Reminder',
  'recurrence': 'Repeat',
  'categoryId': 'Category',
  'parentTaskId': 'Main task',
  'tagIds': 'Tags',
};

// Changes that were refused, or that were also made on another phone
class ChangesScreen extends ConsumerWidget {
  const ChangesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = (ref.watch(operationsProvider).value ?? const [])
        .where((item) => item.state != OperationState.waiting)
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Your decision')),
      body: PageBody(
        children: [
          if (items.isEmpty)
            const StateNotice(
              title: 'Nothing to decide',
              text: 'All your changes are saved.',
              mark: SealMark.check,
            ),
          for (final item in items)
            item.state == OperationState.conflict
                ? _Conflict(item)
                : _Refused(item),
        ],
      ),
    );
  }
}

class _Conflict extends ConsumerWidget {
  const _Conflict(this.operation);

  final Operation operation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = {
      for (final item in ref.watch(categoriesProvider).value ?? const [])
        item.id: item.name,
    };
    final tags = {
      for (final item in ref.watch(tagsProvider).value ?? const [])
        item.id: item.name,
    };
    String show(String field, Object? value) => switch (value) {
      null || '' => 'Empty',
      List() when value.isEmpty => 'None',
      List() => value.map((id) => tags[id] ?? 'Deleted tag').join(', '),
      _ when field == 'categoryId' => categories[value] ?? 'Deleted category',
      _ when field.endsWith('At') => formatMoment(readTime(value)!),
      _ => '$value',
    };

    final store = ref.read(taskStoreProvider);
    final changes = (jsonDecode(operation.payload) as Json)['changes'] as Json;
    final fields = ((jsonDecode(operation.problem!) as Json)['fields'] as List)
        .cast<String>();
    return FutureBuilder(
      future: store.serverTask(operation.entityId),
      builder: (context, snapshot) {
        final server = snapshot.data;
        return Panel(
          color: context.verdicts.uncertain,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                server?['title'] as String? ?? 'Task',
                style: context.text.titleMedium,
              ),
              const Muted('This was also changed on another phone.'),
              for (final field in fields) ...[
                const SizedBox(height: Spacing.md),
                Text(
                  _fieldLabels[field] ?? field,
                  style: context.text.titleMedium,
                ),
                Text(
                  'This phone: ${show(field, (changes[field] as Json)['to'])}',
                ),
                Text('Server: ${show(field, server?[field])}'),
              ],
              const SizedBox(height: Spacing.md),
              ActionButton(
                label: 'Keep mine',
                onPressed: () =>
                    store.resolveConflict(operation, keepMine: true),
              ),
              const SizedBox(height: Spacing.sm),
              ActionButton(
                label: 'Use the server version',
                outlined: true,
                onPressed: () =>
                    store.resolveConflict(operation, keepMine: false),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Refused extends ConsumerWidget {
  const _Refused(this.operation);

  final Operation operation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final payload = jsonDecode(operation.payload) as Json;
    final problem = jsonDecode(operation.problem!) as Json;
    final data = payload['data'] as Json?;
    final name = data?['title'] ?? data?['name'];
    final [kind, action] = operation.type.split('.');
    final store = ref.read(taskStoreProvider);
    final description = data?['description'] as String? ?? '';
    return Panel(
      color: context.colors.error,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            name == null ? 'A change to a $kind was refused' : '$name',
            style: context.text.titleMedium,
          ),
          if (description.isNotEmpty) SelectableText(description),
          Text(problem['message'] as String? ?? 'It is not allowed.'),
          const SizedBox(height: Spacing.md),
          if (action == 'create') ...[
            ActionButton(
              label: 'Try again',
              onPressed: () => store.retry(operation),
            ),
            const SizedBox(height: Spacing.sm),
          ],
          ActionButton(
            label: action == 'create' ? 'Discard' : 'OK',
            outlined: true,
            onPressed: () => store.dismiss(operation),
          ),
        ],
      ),
    );
  }
}

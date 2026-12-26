import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/sync_controller.dart';
import '../../core/data/task_models.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../tasks/task_tile.dart';

const _colors = {
  '#2349C5': 'Blue',
  '#0B7A53': 'Green',
  '#8A5800': 'Ochre',
  '#B3261E': 'Red',
  '#6B3FA0': 'Purple',
  '#0E7490': 'Teal',
  '#BE3A7A': 'Pink',
  '#566073': 'Grey',
};

Future<String?> editCategory(
  BuildContext context,
  WidgetRef ref, [
  TaskCategory? category,
]) async {
  final result = await showDialog<(String, String)>(
    context: context,
    builder: (_) => _LabelDialog(
      title: category == null ? 'New category' : 'Edit category',
      maxLength: 40,
      name: category?.name ?? '',
      color: category?.color ?? _colors.keys.first,
      taken: [
        for (final item in ref.read(categoriesProvider).value ?? const [])
          if (item.id != category?.id) item.name,
      ],
    ),
  );
  if (result == null) return null;
  final (name, color) = result;
  final store = ref.read(taskStoreProvider);
  if (category == null) return store.createCategory(name, color);
  await store.updateCategory(TaskCategory(category.id, name, color));
  return category.id;
}

Future<String?> createTag(BuildContext context, WidgetRef ref) async {
  final result = await showDialog<(String, String)>(
    context: context,
    builder: (_) => _LabelDialog(
      title: 'New tag',
      maxLength: 30,
      name: '',
      taken: [
        for (final item in ref.read(tagsProvider).value ?? const []) item.name,
      ],
    ),
  );
  return result == null
      ? null
      : ref.read(taskStoreProvider).createTag(result.$1);
}

class _LabelDialog extends StatefulWidget {
  const _LabelDialog({
    required this.title,
    required this.maxLength,
    required this.name,
    required this.taken,
    this.color,
  });

  final String title;
  final int maxLength;
  final String name;
  final List<String> taken;
  final String? color;

  @override
  State<_LabelDialog> createState() => _LabelDialogState();
}

class _LabelDialogState extends State<_LabelDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.name);
  late String? _color = widget.color;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(context, (_name.text.trim(), _color ?? ''));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    scrollable: true,
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            controller: _name,
            autofocus: true,
            maxLength: widget.maxLength,
            decoration: const InputDecoration(labelText: 'Name'),
            onFieldSubmitted: (_) => _save(),
            validator: (value) {
              final name = (value ?? '').trim().toLowerCase();
              if (name.isEmpty) return 'Enter a name.';
              return widget.taken.any((item) => item.toLowerCase() == name)
                  ? 'This name is already used.'
                  : null;
            },
          ),
          if (_color != null)
            Wrap(
              spacing: Spacing.xs,
              children: [
                for (final MapEntry(key: value, value: label)
                    in _colors.entries)
                  IconButton(
                    tooltip: label,
                    isSelected: value == _color,
                    onPressed: () => setState(() => _color = value),
                    icon: Icon(
                      value == _color ? Icons.check_circle : Icons.circle,
                      size: 32,
                      color: parseColor(value),
                    ),
                  ),
              ],
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}

class LabelsScreen extends ConsumerWidget {
  const LabelsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(categoriesProvider).value ?? const [];
    final tags = ref.watch(tagsProvider).value ?? const [];
    Future<bool> askDelete(String name) => confirm(
      context,
      title: 'Delete "$name"?',
      text: 'Tasks that use it are kept.',
      action: 'Delete',
      destructive: true,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Categories and tags')),
      body: PageBody(
        children: [
          SectionTitle(
            'Categories',
            action: 'Add',
            onAction: () => editCategory(context, ref),
          ),
          if (categories.isEmpty)
            const Muted('Group tasks by area, for example study or work.'),
          for (final item in categories)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.circle, color: parseColor(item.color)),
              title: Text(item.name),
              onTap: () => editCategory(context, ref, item),
              trailing: IconButton(
                tooltip: 'Delete ${item.name}',
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  if (await askDelete(item.name)) {
                    await ref.read(taskStoreProvider).deleteCategory(item.id);
                  }
                },
              ),
            ),
          SectionTitle(
            'Tags',
            action: 'Add',
            onAction: () => createTag(context, ref),
          ),
          if (tags.isEmpty) const Muted('Tags help you find related tasks.'),
          for (final item in tags)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.sell_outlined),
              title: Text(item.name),
              trailing: IconButton(
                tooltip: 'Delete ${item.name}',
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  if (await askDelete(item.name)) {
                    await ref.read(taskStoreProvider).deleteTag(item.id);
                  }
                },
              ),
            ),
        ],
      ),
    );
  }
}

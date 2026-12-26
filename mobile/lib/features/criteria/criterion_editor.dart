import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';

class _Field {
  const _Field(
    this.name,
    this.label, {
    this.optional = false,
    this.number = false,
    this.max = 80,
  });

  final String name;
  final String label;
  final bool optional;
  final bool number;
  // Longest text, or the largest number
  final int max;
}

class _CheckKind {
  const _CheckKind(
    this.label,
    this.evidence, {
    this.fields = const [],
    this.note,
  });

  final String label;
  final List<String> evidence;
  final List<_Field> fields;
  final String? note;
}

const _testingNote =
    'Runs in a browser on the server, only for websites you may test.';

// The fixed checks the server knows. There are no scripts
const _kinds = {
  'text_length': _CheckKind(
    'Enough words',
    ['text', 'document'],
    fields: [_Field('words', 'Minimum word count', number: true, max: 5000)],
  ),
  'website_reachable': _CheckKind('The website opens', ['website']),
  'website_text': _CheckKind(
    'The website shows a text',
    ['website'],
    fields: [_Field('text', 'Text on the page', max: 200)],
  ),
  'website_element': _CheckKind(
    'The website has an element',
    ['website'],
    fields: [_Field('text', 'Text in it', optional: true)],
  ),
  'counter': _CheckKind(
    'A counter works',
    ['website'],
    fields: [
      _Field('increment', 'Button that counts up', optional: true),
      _Field('decrement', 'Button that counts down', optional: true),
      _Field('reset', 'Button that resets', optional: true),
    ],
    note: _testingNote,
  ),
  'form': _CheckKind(
    'A form works',
    ['website'],
    fields: [
      _Field('submit', 'Button that sends it'),
      _Field('expect', 'Text shown afterwards', max: 200),
    ],
    note: _testingNote,
  ),
  'navigation': _CheckKind(
    'A link works',
    ['website'],
    fields: [
      _Field('link', 'Text of the link'),
      _Field('expect', 'Text shown afterwards', max: 200),
    ],
    note: _testingNote,
  ),
  'input': _CheckKind(
    'A text field reacts',
    ['website'],
    fields: [_Field('button', 'Button to press', optional: true)],
    note: _testingNote,
  ),
  'responsive': _CheckKind('The page fits a phone screen', [
    'website',
  ], note: _testingNote),
  'github_commit': _CheckKind(
    'A commit exists',
    ['github_commit'],
    fields: [_Field('path', 'Changed file contains', optional: true)],
  ),
  'github_activity': _CheckKind(
    'Enough commits',
    ['github_repository'],
    fields: [_Field('commits', 'Minimum commit count', number: true, max: 100)],
  ),
};

const _elements = {
  'heading': 'Heading',
  'form': 'Form',
  'input': 'Text field',
  'button': 'Button',
  'link': 'Link',
  'image': 'Image',
  'navigation': 'Navigation',
  'table': 'Table',
};

String describeCheck(Json check) {
  final kind = _kinds[check['kind']];
  if (kind == null) return 'Other';
  final values = [
    if (check['element'] != null) _elements[check['element']],
    for (final field in kind.fields)
      if (check[field.name] != null) '${check[field.name]}',
  ];
  return values.isEmpty ? kind.label : '${kind.label} (${values.join(', ')})';
}

class CriterionEditor extends StatefulWidget {
  const CriterionEditor({super.key, this.criterion});

  final Json? criterion;

  @override
  State<CriterionEditor> createState() => _CriterionEditorState();
}

class _CriterionEditorState extends State<CriterionEditor> {
  final _form = GlobalKey<FormState>();
  late final Json? _start = widget.criterion;
  late final _description = TextEditingController(
    text: _start?['description'] as String? ?? '',
  );
  late final _hint = TextEditingController(
    text: _start?['evidenceHint'] as String? ?? '',
  );
  late bool _mandatory = _start?['mandatory'] as bool? ?? true;
  // Without a choice every kind is accepted; the server orders them
  late final bool _typesGiven = _start?['evidenceTypes'] != null;
  late bool _typesTouched = false;
  late final Set<String> _types = {
    ...(_start?['evidenceTypes'] as List? ?? evidenceTypeLabels.keys.toList())
        .cast<String>(),
  };
  late final Json? _check = _start?['check'] as Json?;
  late String? _kind = _check?['kind'] as String?;
  late bool _onlyCheck = _start?['method'] == 'deterministic';
  late String _element = _check?['element'] as String? ?? 'heading';
  late bool _linkedAuthor = _check?['linkedAuthor'] as bool? ?? false;
  final _values = <String, TextEditingController>{};
  String? _problem;

  TextEditingController _value(String field) => _values.putIfAbsent(
    '$_kind.$field',
    () => TextEditingController(
      text: _check?['kind'] == _kind ? '${_check?[field] ?? ''}' : '',
    ),
  );

  @override
  void dispose() {
    _description.dispose();
    _hint.dispose();
    for (final value in _values.values) {
      value.dispose();
    }
    super.dispose();
  }

  Json? _buildCheck() {
    final kind = _kinds[_kind];
    if (kind == null) return null;
    final github = _kind!.startsWith('github');
    return {
      'kind': _kind,
      if (_kind == 'website_element') 'element': _element,
      if (github) 'linkedAuthor': _linkedAuthor,
      for (final field in kind.fields)
        if (_value(field.name).text.trim() case final text when text.isNotEmpty)
          field.name: field.number ? int.parse(text) : text,
    };
  }

  void _save() {
    final check = _buildCheck;
    setState(() => _problem = null);
    if (!_form.currentState!.validate()) return;
    final needed = _kinds[_kind]?.evidence;
    // The evidence a check works on must be allowed
    if (needed != null && !needed.any(_types.contains)) {
      _types.add(needed.first);
    }
    final value = check();
    final problem = _types.isEmpty
        ? 'Choose at least one kind of evidence.'
        : _kind == 'counter' &&
              value!['increment'] == null &&
              value['decrement'] == null
        ? 'Name at least one button that counts.'
        : null;
    if (problem != null) {
      setState(() => _problem = problem);
      return;
    }
    final keepOpen =
        !_typesGiven &&
        !_typesTouched &&
        _types.length == evidenceTypeLabels.length;
    Navigator.pop(context, <String, dynamic>{
      'description': _description.text.trim(),
      'weight': _start?['weight'] ?? 1,
      'mandatory': _mandatory,
      if (!keepOpen) 'evidenceTypes': _types.toList(),
      'evidenceHint': _hint.text.trim(),
      'method': value != null && _onlyCheck ? 'deterministic' : 'hybrid',
      'check': value,
    });
  }

  @override
  Widget build(BuildContext context) {
    final kind = _kinds[_kind];
    return Form(
      key: _form,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          Spacing.lg,
          Spacing.lg,
          Spacing.lg,
          Spacing.lg + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              controller: _description,
              minLines: 2,
              maxLines: 5,
              maxLength: 500,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'What must be true?',
                helperText: 'One thing that can be seen in the evidence',
              ),
              validator: (value) => (value ?? '').trim().length < 3
                  ? 'Describe this point.'
                  : null,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Required'),
              value: _mandatory,
              onChanged: (value) => setState(() => _mandatory = value),
            ),
            const SectionTitle('Accepted evidence'),
            const Padding(
              padding: EdgeInsets.only(bottom: Spacing.sm),
              child: Muted(
                'Evidence of a kind left out here is not used for this point.',
              ),
            ),
            Wrap(
              spacing: Spacing.sm,
              children: [
                for (final MapEntry(key: type, value: label)
                    in evidenceTypeLabels.entries)
                  FilterChip(
                    label: Text(label),
                    selected: _types.contains(type),
                    onSelected: (selected) => setState(() {
                      _typesTouched = true;
                      selected ? _types.add(type) : _types.remove(type);
                    }),
                  ),
              ],
            ),
            const SizedBox(height: Spacing.md),
            TextFormField(
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              controller: _hint,
              maxLength: 300,
              decoration: const InputDecoration(
                labelText: 'Hint for the evidence (optional)',
              ),
            ),
            DropdownButtonFormField<String?>(
              initialValue: _kind,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Automatic check (optional)',
              ),
              items: [
                const DropdownMenuItem(child: Text('None')),
                for (final MapEntry(:key, :value) in _kinds.entries)
                  DropdownMenuItem(value: key, child: Text(value.label)),
              ],
              onChanged: (value) => setState(() => _kind = value),
            ),
            if (kind != null) ...[
              if (kind.note != null)
                Padding(
                  padding: const EdgeInsets.only(top: Spacing.sm),
                  child: Muted(kind.note!),
                ),
              if (_kind == 'website_element')
                DropdownButtonFormField<String>(
                  initialValue: _element,
                  decoration: const InputDecoration(labelText: 'Element'),
                  items: [
                    for (final MapEntry(:key, :value) in _elements.entries)
                      DropdownMenuItem(value: key, child: Text(value)),
                  ],
                  onChanged: (value) => setState(() => _element = value!),
                ),
              for (final field in kind.fields)
                TextFormField(
                  onTapOutside: (_) =>
                      FocusManager.instance.primaryFocus?.unfocus(),
                  key: ValueKey('$_kind.${field.name}'),
                  controller: _value(field.name),
                  maxLength: field.number ? 4 : field.max,
                  keyboardType: field.number ? TextInputType.number : null,
                  inputFormatters: [
                    if (field.number) FilteringTextInputFormatter.digitsOnly,
                  ],
                  decoration: InputDecoration(
                    labelText:
                        '${field.label}${field.optional ? ' (optional)' : ''}',
                  ),
                  validator: (value) {
                    final text = (value ?? '').trim();
                    if (text.isEmpty) {
                      return field.optional ? null : 'This is needed.';
                    }
                    final number = int.tryParse(text) ?? 0;
                    return field.number && (number < 1 || number > field.max)
                        ? 'Enter a number from 1 to ${field.max}.'
                        : null;
                  },
                ),
              if (_kind!.startsWith('github'))
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Must be by my linked GitHub account'),
                  value: _linkedAuthor,
                  onChanged: (value) => setState(() => _linkedAuthor = value),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('This check decides alone'),
                subtitle: const Text('Nothing is sent to the hosted model'),
                value: _onlyCheck,
                onChanged: (value) => setState(() => _onlyCheck = value),
              ),
            ],
            if (_problem != null)
              Text(_problem!, style: TextStyle(color: context.colors.error)),
            const SizedBox(height: Spacing.md),
            FilledButton(onPressed: _save, child: const Text('Save point')),
          ],
        ),
      ),
    );
  }
}

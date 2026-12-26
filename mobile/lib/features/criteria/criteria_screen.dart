import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/network/api_client.dart';
import '../../core/session/session_controller.dart';
import '../settings/privacy.dart';
import 'criterion_editor.dart';

// Scales weights to exactly 100 and keeps every weight at least 1
List<int> balanceWeights(List<int> weights) {
  if (weights.isEmpty) return const [];
  final total = weights.fold(0, (sum, weight) => sum + weight);
  final scaled = [
    for (final weight in weights)
      (total == 0 ? 100 ~/ weights.length : weight * 100 ~/ total).clamp(
        1,
        100,
      ),
  ];
  var rest = 100 - scaled.fold<int>(0, (sum, weight) => sum + weight);
  for (var i = 0; rest != 0; i = (i + 1) % scaled.length) {
    if (scaled[i] + rest.sign < 1) continue;
    scaled[i] += rest.sign;
    rest -= rest.sign;
  }
  return scaled;
}

class CriteriaScreen extends ConsumerStatefulWidget {
  const CriteriaScreen({super.key, required this.taskId});

  final String taskId;

  @override
  ConsumerState<CriteriaScreen> createState() => _CriteriaScreenState();
}

// Weights that differ by at most one point count as equal
bool equalWeights(List<Json> items) {
  if (items.isEmpty) return true;
  final weights = [for (final item in items) item['weight'] as int? ?? 0];
  final low = weights.reduce((a, b) => a < b ? a : b);
  final high = weights.reduce((a, b) => a > b ? a : b);
  return high - low <= 1;
}

class _CriteriaScreenState extends ConsumerState<CriteriaScreen> {
  List<Json>? _items;
  Json _suggestion = const {};
  final _addedSteps = <String>{};
  final _open = <int>{};
  final _controllers = <TextEditingController>[];
  // Set when the person changed a weight; otherwise all points count equally
  bool _customWeights = false;
  String? _problem;

  String get _draftPath => 'unsaved-criteria:${widget.taskId}';

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  // Edits are kept on the phone until the server has them
  Future<void> _load(Json overview) async {
    final store = ref.read(taskStoreProvider);
    final unsaved = await store.readDocument(_draftPath);
    if (!mounted || _items != null) return;
    final draft = overview['draft'] as Json?;
    final source = draft ?? overview['criteria'] as Json?;
    final items =
        ((unsaved?.data['criteria'] ?? source?['criteria'] ?? const []) as List)
            .cast<Json>()
            .map(_editable)
            .toList();
    setState(() {
      _suggestion = draft ?? const {};
      _setItems(items.isEmpty ? [_blank()] : items);
      _customWeights =
          unsaved?.data['customWeights'] as bool? ?? !equalWeights(items);
    });
  }

  static Json _blank() => {'description': '', 'mandatory': true};

  static Json _editable(Json item) => {
    for (final field in const [
      'description',
      'weight',
      'mandatory',
      'evidenceTypes',
      'evidenceHint',
      'method',
      'check',
    ])
      if (item[field] != null) field: item[field],
  };

  void _setItems(List<Json> items) {
    for (final controller in _controllers) {
      controller.dispose();
    }
    _controllers
      ..clear()
      ..addAll([
        for (final item in items)
          TextEditingController(text: item['description'] as String? ?? ''),
      ]);
    _items = items;
  }

  void _save(List<Json> items) {
    unawaited(
      ref.read(taskStoreProvider).saveDocument(_draftPath, {
        'criteria': items,
        'customWeights': _customWeights,
      }, DateTime.now()),
    );
  }

  void _change(List<Json> items) {
    setState(() {
      _items = items;
      _problem = null;
    });
    _save(items);
  }

  void _add() {
    final items = [..._items!, _blank()];
    _controllers.add(TextEditingController());
    _change(_customWeights ? _balanced(items) : items);
  }

  void _remove(int index) {
    final items = [..._items!]..removeAt(index);
    _controllers.removeAt(index).dispose();
    _open.clear();
    _change(_customWeights ? _balanced(items) : items);
  }

  Future<void> _details(int index) async {
    final items = _items!;
    final current = {
      ...items[index],
      'description': _controllers[index].text.trim(),
    };
    final result = await showModalBottomSheet<Json>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => CriterionEditor(criterion: current),
    );
    if (result == null) return;
    _controllers[index].text = result['description'] as String;
    _change([...items]..[index] = {...result, 'weight': current['weight']});
  }

  void _weight(int index, int step) {
    final items = _items!;
    final start = _customWeights
        ? items
        : _withWeights(items, balanceWeights([for (final _ in items) 1]));
    final weight = ((start[index]['weight'] as int) + step).clamp(1, 100);
    _customWeights = true;
    _change([...start]..[index] = {...start[index], 'weight': weight});
  }

  static List<Json> _withWeights(List<Json> items, List<int> weights) => [
    for (final (index, item) in items.indexed)
      {...item, 'weight': weights[index]},
  ];

  List<Json> _balanced(List<Json> items) => _withWeights(
    items,
    balanceWeights([for (final item in items) item['weight'] as int? ?? 1]),
  );

  Future<void> _suggest() async {
    if (_texts().any((item) => item.isNotEmpty)) {
      final sure = await confirm(
        context,
        title: 'Replace these criteria?',
        text: 'The suggestion takes the place of what is here now.',
        action: 'Replace',
      );
      if (!sure || !mounted) return;
    }
    if (!await askForConsent(context, ref) || !mounted) return;
    final overview = ref.read(
      documentProvider(overviewPath(widget.taskId)).notifier,
    );
    final profile = ref.read(documentProvider(profilePath).notifier);
    final store = ref.read(taskStoreProvider);
    // The suggestion is based on the title and description on the server
    await ref.read(syncProvider.notifier).sync();
    final draft = await ref
        .read(accountApiProvider)
        .send('POST', '/tasks/${widget.taskId}/criteria/generate');
    await store.removeDocument(_draftPath);
    if (!mounted) return;
    setState(() {
      _suggestion = draft;
      final items = (draft['criteria'] as List)
          .cast<Json>()
          .map(_editable)
          .toList();
      _setItems(items);
      _customWeights = !equalWeights(items);
      _open.clear();
    });
    await overview.refresh();
    await profile.refresh();
  }

  List<String> _texts() => [
    for (final controller in _controllers) controller.text.trim(),
  ];

  // Empty lines are left out. Weights are sent only when chosen by hand
  List<Json> _toSend() {
    final texts = _texts();
    final items = [
      for (final (index, item) in _items!.indexed)
        if (texts[index].isNotEmpty) {...item, 'description': texts[index]},
    ];
    if (!_customWeights) {
      return [
        for (final item in items) {...item}..remove('weight'),
      ];
    }
    return _balanced(items);
  }

  Future<void> _confirm() async {
    final items = _toSend();
    final problem = items.isEmpty
        ? 'Write at least one point.'
        : items.any((item) => (item['description'] as String).length < 3)
        ? 'Each point needs a few words.'
        : !items.any((item) => item['mandatory'] != false)
        ? 'At least one point must be required.'
        : null;
    if (problem != null) {
      setState(() => _problem = problem);
      return;
    }
    final overview = ref.read(
      documentProvider(overviewPath(widget.taskId)).notifier,
    );
    final api = ref.read(accountApiProvider);
    final store = ref.read(taskStoreProvider);
    final sync = ref.read(syncProvider.notifier);
    await sync.sync();
    await api.send(
      'PUT',
      '/tasks/${widget.taskId}/criteria',
      body: {'criteria': items},
    );
    await store.removeDocument(_draftPath);
    await overview.refresh();
    unawaited(sync.sync());
    if (mounted) context.pop();
  }

  Future<void> _useDescription(String text) async {
    final task = ref.read(taskProvider(widget.taskId)).value;
    if (task == null) return;
    await ref.read(taskStoreProvider).updateTask(task, {'description': text});
    if (mounted) showMessage(context, 'The description was replaced.');
  }

  @override
  Widget build(BuildContext context) {
    final document = ref.watch(documentProvider(overviewPath(widget.taskId)));
    final task = ref.watch(taskProvider(widget.taskId)).value;
    final profile = ref.watch(profileProvider);
    final overview = document.data;
    if (overview != null && _items == null) unawaited(_load(overview));
    final items = _items;
    final usage = profile?['usage'] as Json?;
    final analysis =
        (profile?['features'] as Json?)?['evidenceAnalysis'] != false;
    final left = usage == null
        ? null
        : (usage['generationsPerDay'] as int) -
              (usage['generationsToday'] as int);
    final suggest = analysis && left != 0;
    final appBar = AppBar(
      title: Text(
        task?.title ?? 'Criteria',
        style: context.text.bodyLarge,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        if (items != null)
          Padding(
            padding: const EdgeInsets.only(right: Spacing.sm),
            child: _SuggestButton(enabled: suggest, onPressed: _suggest),
          ),
      ],
    );
    if (items == null) {
      return Scaffold(
        appBar: appBar,
        body: document.failure == null
            ? const LoadingNotice()
            : PageBody(
                children: [
                  StateNotice(
                    title: "Couldn't load the criteria.",
                    text: document.failure!.message,
                    action: 'Try again',
                    onAction: () => ref
                        .read(
                          documentProvider(overviewPath(widget.taskId))
                              .notifier,
                        )
                        .refresh(),
                  ),
                ],
              ),
      );
    }

    final questions = (_suggestion['clarifyingQuestions'] as List? ?? const [])
        .cast<String>();
    final steps = (_suggestion['suggestedSubtasks'] as List? ?? const [])
        .cast<String>();
    final rewrite = _suggestion['suggestedRewrite'] as String?;
    final equalShare = items.isEmpty ? 100 : 100 ~/ items.length;

    return Scaffold(
      appBar: appBar,
      body: PageBody(
        isForm: true,
        children: [
          Text('What does done look like?', style: context.text.headlineSmall),
          const SizedBox(height: Spacing.sm),
          const Muted(
            'Write each point as a sentence. Evidence is checked against '
            'every point, and all points count equally unless you change it.',
          ),
          Padding(
            padding: const EdgeInsets.only(top: Spacing.xs),
            child: Muted(
              !analysis
                  ? 'Suggestions are not available on this server.'
                  : left == null
                  ? ''
                  : '${plural(left, 'suggestion')} left today',
            ),
          ),
          if (questions.isNotEmpty) ...[
            const SectionTitle('Worth clarifying'),
            for (final text in questions)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
                child: Text(text, style: context.text.bodyLarge),
              ),
          ],
          if (rewrite != null && rewrite.isNotEmpty) ...[
            const SectionTitle('Clearer description'),
            const SizedBox(height: Spacing.xs),
            Text(rewrite, style: context.text.bodyLarge),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => _useDescription(rewrite),
                child: const Text('Use this description'),
              ),
            ),
          ],
          const SizedBox(height: Spacing.md),
          Divider(color: context.ink, height: 1),
          for (final (index, item) in items.indexed)
            _Point(
              key: ObjectKey(_controllers[index]),
              number: index + 1,
              controller: _controllers[index],
              item: item,
              open: _open.contains(index),
              weight: _customWeights
                  ? item['weight'] as int? ?? equalShare
                  : equalShare,
              equal: !_customWeights,
              onText: (_) => _save([
                for (final (i, it) in items.indexed)
                  {...it, 'description': _controllers[i].text},
              ]),
              onToggle: () => setState(
                () => _open.contains(index)
                    ? _open.remove(index)
                    : _open.add(index),
              ),
              onDetails: () => _details(index),
              onWeight: (step) => _weight(index, step),
              onRequired: (value) =>
                  _change([...items]..[index] = {...item, 'mandatory': value}),
              onDelete: items.length > 1 ? () => _remove(index) : null,
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 52),
              ),
              onPressed: items.length < 12 ? _add : null,
              icon: const Icon(Icons.add, size: 20),
              label: const Text('Add a point'),
            ),
          ),
          if (_customWeights)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  foregroundColor: context.colors.onSurfaceVariant,
                ),
                onPressed: () {
                  _customWeights = false;
                  _change([...items]);
                },
                child: const Text('Count all points equally again'),
              ),
            ),
          if (steps.isNotEmpty) ...[
            const SectionTitle('Possible steps'),
            for (final title in steps)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(title),
                trailing: _addedSteps.contains(title)
                    ? const Icon(Icons.check, semanticLabel: 'Added')
                    : IconButton(
                        tooltip: 'Add as step',
                        icon: const Icon(Icons.add),
                        onPressed: () async {
                          await ref.read(taskStoreProvider).createTask({
                            'title': title,
                            'parentTaskId': widget.taskId,
                          });
                          if (mounted) setState(() => _addedSteps.add(title));
                        },
                      ),
              ),
          ],
          const SizedBox(height: Spacing.md),
          const Muted(
            "Saving makes these the task's criteria. Earlier versions stay in "
            'the history, and results already given keep the version they '
            'were checked against.',
          ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(top: Spacing.sm),
              child: Text(
                _problem!,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.error,
                ),
              ),
            ),
          const SizedBox(height: Spacing.md),
          ActionButton(label: 'Save criteria', onPressed: _confirm),
        ],
      ),
    );
  }
}

class _SuggestButton extends StatefulWidget {
  const _SuggestButton({required this.enabled, required this.onPressed});

  final bool enabled;
  final Future<void> Function() onPressed;

  @override
  State<_SuggestButton> createState() => _SuggestButtonState();
}

class _SuggestButtonState extends State<_SuggestButton> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: !widget.enabled || _busy
        ? null
        : () async {
            setState(() => _busy = true);
            try {
              await widget.onPressed();
            } on ApiFailure catch (failure) {
              if (context.mounted) showMessage(context, failure.message);
            } finally {
              if (mounted) setState(() => _busy = false);
            }
          },
    child: Text(_busy ? 'Suggesting' : 'Suggest'),
  );
}

// One point: a sentence, and its details folded away under Advanced
class _Point extends StatelessWidget {
  const _Point({
    super.key,
    required this.number,
    required this.controller,
    required this.item,
    required this.open,
    required this.weight,
    required this.equal,
    required this.onText,
    required this.onToggle,
    required this.onDetails,
    required this.onWeight,
    required this.onRequired,
    required this.onDelete,
  });

  final int number;
  final TextEditingController controller;
  final Json item;
  final bool open;
  final int weight;
  final bool equal;
  final ValueChanged<String> onText;
  final VoidCallback onToggle;
  final VoidCallback onDetails;
  final ValueChanged<int> onWeight;
  final ValueChanged<bool> onRequired;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final types = (item['evidenceTypes'] as List?)?.cast<String>();
    final check = item['check'] as Json?;
    final required = item['mandatory'] != false;
    final muted = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    Widget fact(String label, String value, {VoidCallback? onTap}) => InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.rule)),
        ),
        child: Row(
          children: [
            Expanded(child: Text(label, style: context.text.bodyMedium)),
            Flexible(
              child: Text(value, style: muted, textAlign: TextAlign.end),
            ),
            if (onTap != null)
              Icon(Icons.chevron_right, size: 18, color: context.faint),
          ],
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.rule)),
      ),
      padding: const EdgeInsets.only(bottom: Spacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      onTapOutside: (_) =>
                          FocusManager.instance.primaryFocus?.unfocus(),
                      controller: controller,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: 500,
                      textCapitalization: TextCapitalization.sentences,
                      style: context.text.bodyLarge,
                      decoration: InputDecoration(
                        hintText: number == 1
                            ? 'For example: At least 1,500 words'
                            : 'Another point',
                        counterText: '',
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        semanticCounterText: '',
                        labelText: null,
                      ),
                      onChanged: onText,
                    ),
                    if (!required || check != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: Spacing.xs),
                        child: Text(
                          !required ? 'Optional' : 'Automatic check',
                          style: muted,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: Spacing.sm),
              Semantics(
                button: true,
                expanded: open,
                label: 'Advanced settings for point $number',
                excludeSemantics: true,
                child: InkWell(
                  onTap: onToggle,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 40),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('Advanced', style: muted),
                        Icon(
                          open ? Icons.expand_less : Icons.expand_more,
                          size: 18,
                          color: context.colors.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.only(bottom: Spacing.sm),
              child: Material(
                color: context.colors.surfaceContainer,
                shape: RoundedRectangleBorder(
                  side: BorderSide(color: context.rule),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Spacing.md),
                  child: Column(
                    children: [
                      fact(
                        'Accepted evidence',
                        types == null ||
                                types.length == evidenceTypeLabels.length
                            ? 'Any kind'
                            : types
                                  .map((t) => evidenceTypeLabels[t])
                                  .join(', '),
                        onTap: onDetails,
                      ),
                      fact(
                        'Automatic check',
                        check == null ? 'None' : describeCheck(check),
                        onTap: onDetails,
                      ),
                      Container(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: context.rule),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                'Weight',
                                style: context.text.bodyMedium,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Less weight',
                              icon: const Icon(Icons.remove, size: 18),
                              onPressed: weight <= 1
                                  ? null
                                  : () => onWeight(-5),
                            ),
                            Flexible(
                              flex: 3,
                              child: Semantics(
                                label: 'Weight $weight percent',
                                excludeSemantics: true,
                                child: Text(
                                  textAlign: TextAlign.center,
                                  equal ? 'Equal ($weight%)' : '$weight%',
                                  style: muted,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'More weight',
                              icon: const Icon(Icons.add, size: 18),
                              onPressed: weight >= 100
                                  ? null
                                  : () => onWeight(5),
                            ),
                          ],
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text('Required', style: context.text.bodyMedium),
                        value: required,
                        onChanged: onRequired,
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: TextButton(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                              ),
                              onPressed: onDetails,
                              child: const Text('Evidence, hint and check'),
                            ),
                          ),

                          if (onDelete != null)
                            Flexible(
                              child: TextButton(
                                style: TextButton.styleFrom(
                                  foregroundColor: context.colors.error,
                                ),
                                onPressed: onDelete,
                                child: const Text(
                                  'Remove point',
                                  textAlign: TextAlign.end,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/task_store.dart';
import '../../core/design/components.dart';
import '../../core/network/api_client.dart';
import '../../core/session/session_controller.dart';
import '../tasks/task_detail_screen.dart';

const _pageSize = 50;

class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Verification history')),
    body: DocumentView(
      path: '/attempts',
      builder: (context, data) {
        final attempts = (data['attempts'] as List).cast<Json>();
        if (attempts.isEmpty) {
          return const [
            StateNotice(
              title: 'No results yet',
              text: 'Every verification is listed here.',
            ),
          ];
        }
        return [
          for (final item in attempts)
            AttemptTile(attempt: item, showTask: true),
          if (attempts.length == _pageSize)
            OlderItems(
              key: ValueKey(attempts.last['id']),
              path: '/attempts',
              list: 'attempts',
              before: attempts.last['finishedAt'] as String,
              timeField: 'finishedAt',
              builder: (item) => AttemptTile(attempt: item, showTask: true),
            ),
        ];
      },
    ),
  );
}

// Loads further pages below a list
class OlderItems extends ConsumerStatefulWidget {
  const OlderItems({
    super.key,
    required this.path,
    required this.list,
    required this.before,
    required this.timeField,
    required this.builder,
  });

  final String path;
  final String list;
  final String before;
  final String timeField;
  final Widget Function(Json item) builder;

  @override
  ConsumerState<OlderItems> createState() => _OlderItemsState();
}

class _OlderItemsState extends ConsumerState<OlderItems> {
  final _items = <Json>[];
  late String _before = widget.before;
  bool _finished = false;

  Future<void> _load() async {
    final page = await ref
        .read(accountApiProvider)
        .send('GET', widget.path, query: {'before': _before});
    final items = page[widget.list];
    if (items is! List) throw const ApiFailure(ApiFailureKind.serverError);
    if (!mounted) return;
    setState(() {
      _items.addAll(items.cast<Json>());
      _finished = items.length < _pageSize;
      if (_items.isNotEmpty) _before = _items.last[widget.timeField] as String;
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final item in _items) widget.builder(item),
      if (!_finished)
        ActionButton(label: 'Show older', outlined: true, onPressed: _load),
    ],
  );
}

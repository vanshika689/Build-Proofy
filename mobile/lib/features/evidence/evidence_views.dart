import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/evidence_queue.dart';
import '../../core/data/local_database.dart';
import '../../core/data/task_store.dart';
import '../../core/data/update_notice.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/network/api_client.dart';
import '../../core/providers.dart';
import '../../core/session/session_controller.dart';

const evidenceIcons = {
  'screenshot': Icons.screenshot_outlined,
  'photo': Icons.photo_outlined,
  'text': Icons.notes,
  'website': Icons.language,
  'github_commit': Icons.commit,
  'github_repository': Icons.source_outlined,
  'document': Icons.description_outlined,
};

String evidenceTitle(Json item) {
  if (item['deleted'] == true) return 'Deleted evidence';
  final title =
      item['filename'] as String? ??
      item['url'] as String? ??
      item['text'] as String? ??
      evidenceTypeLabels[item['type']] ??
      'Evidence';
  return title.length <= 60 ? title : '${title.substring(0, 60).trim()}…';
}

class EvidenceTile extends ConsumerWidget {
  const EvidenceTile({
    super.key,
    required this.item,
    required this.taskId,
    this.canDelete = true,
  });

  final Json item;
  final String taskId;
  final bool canDelete;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final text = item['text'] as String?;
    final url = item['url'] as String?;
    if (text != null) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => SingleChildScrollView(
          padding: const EdgeInsets.all(Spacing.lg),
          child: SelectableText(text),
        ),
      );
      return;
    }
    if (url != null) {
      await ref.read(openLinkProvider)(Uri.parse(url));
      return;
    }
    try {
      final link = await ref
          .read(accountApiProvider)
          .send('GET', '/evidence/${item['id']}/link');
      final base = ref.read(appConfigProvider).authBaseUrl;
      final address = base.resolve(link['path'] as String);
      if (!context.mounted) return;
      if ((item['mimeType'] as String? ?? '').startsWith('image/')) {
        await showDialog<void>(
          context: context,
          builder: (_) => _ImageDialog(address: address),
        );
      } else {
        await ref.read(openLinkProvider)(address);
      }
    } on ApiFailure catch (failure) {
      if (context.mounted) showMessage(context, failure.message);
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final sure = await confirm(
      context,
      title: 'Delete this evidence?',
      text:
          'It is erased from the server. Progress that depends on it has to '
          'be proven again.',
      action: 'Delete',
      destructive: true,
    );
    if (!sure || !context.mounted) return;
    final overview = ref.read(documentProvider(overviewPath(taskId)).notifier);
    try {
      await ref
          .read(accountApiProvider)
          .send('DELETE', '/evidence/${item['id']}');
      await overview.refresh();
    } on ApiFailure catch (failure) {
      if (context.mounted) showMessage(context, failure.message);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final size = item['sizeBytes'] as int?;
    final time = readTime(item['submittedAt']);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(evidenceIcons[item['type']]),
      title: Text(
        evidenceTitle(item),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          evidenceTypeLabels[item['type']] ?? '',
          if (size != null) formatBytes(size),
          if (time != null) formatMoment(time),
        ].join(', '),
      ),
      onTap: () => _open(context, ref),
      trailing: canDelete
          ? IconButton(
              tooltip: 'Delete evidence',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _delete(context, ref),
            )
          : null,
    );
  }
}

class _ImageDialog extends StatelessWidget {
  const _ImageDialog({required this.address});

  final Uri address;

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    child: Scaffold(
      appBar: AppBar(leading: const CloseButton()),
      body: InteractiveViewer(
        maxScale: 6,
        child: Center(
          child: Image.network(
            '$address',
            semanticLabel: 'Submitted image',
            loadingBuilder: (_, child, progress) =>
                progress == null ? child : const LoadingNotice(),
            errorBuilder: (_, _, _) => const StateNotice(
              title: 'Image not available',
              text: 'Close this and try again.',
            ),
          ),
        ),
      ),
    ),
  );
}

// Evidence that is still on the phone
class DraftTile extends ConsumerWidget {
  const DraftTile(this.draft, {super.key});

  final Draft draft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(
      evidenceQueueProvider.select((uploads) => uploads[draft.id]),
    );
    final queue = ref.read(evidenceQueueProvider.notifier);
    final problem = draft.problem;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(evidenceIcons[draft.type]),
      title: Text(
        draft.name ?? draft.content,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: problem != null
          ? Text(problem, style: TextStyle(color: context.colors.error))
          : progress == null
          ? const Text('Saved on this phone, waiting for the server')
          : Padding(
              padding: const EdgeInsets.only(top: Spacing.sm),
              child: LinearProgressIndicator(
                value: progress == 0 ? null : progress,
                semanticsLabel: 'Uploading',
              ),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (progress == null)
            IconButton(
              tooltip: 'Upload again',
              icon: const Icon(Icons.refresh),
              onPressed: () => queue.retry(draft),
            ),
          if (progress == null)
            IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.close),
              onPressed: () => queue.discard(draft),
            ),
        ],
      ),
    );
  }
}

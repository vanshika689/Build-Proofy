import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/shell.dart';
import '../../core/data/documents.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/session/session_controller.dart';
import '../verification/history_screen.dart';

class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});

  Future<void> _markRead(WidgetRef ref, [List<String>? ids]) async {
    final list = ref.read(documentProvider(notificationsPath).notifier);
    await ref
        .read(accountApiProvider)
        .send('POST', '/notifications/read', body: {'ids': ?ids});
    await list.refresh();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: const Text('Notifications')),
    body: DocumentView(
      path: notificationsPath,
      builder: (context, data) {
        final items = (data['notifications'] as List).cast<Json>();
        if (items.isEmpty) {
          return const [
            StateNotice(
              title: 'No notifications',
              text: 'Results and missed deadlines appear here.',
            ),
          ];
        }
        return [
          if ((data['unread'] as int) > 0)
            ActionButton(
              label: 'Mark all as read',
              outlined: true,
              onPressed: () => _markRead(ref),
            ),
          const SizedBox(height: Spacing.sm),
          for (final item in items)
            _NotificationTile(
              item: item,
              onOpen: () {
                if (item['read'] != true) {
                  _markRead(ref, [item['id'] as String]).ignore();
                }
              },
            ),
          if (items.length == 50)
            OlderItems(
              key: ValueKey(items.last['id']),
              path: notificationsPath,
              list: 'notifications',
              before: items.last['createdAt'] as String,
              timeField: 'createdAt',
              builder: (item) => _NotificationTile(item: item, onOpen: () {}),
            ),
        ];
      },
    ),
  );
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({required this.item, required this.onOpen});

  final Json item;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final taskId = item['taskId'] as String?;
    final unread = item['read'] != true;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        switch (item['kind']) {
          'deadline' => Icons.schedule,
          'appeal_resolved' => Icons.balance,
          'challenge_ready' => Icons.lightbulb_outline,
          'evidence_needed' => Icons.add_photo_alternate_outlined,
          _ => Icons.verified_outlined,
        },
        color: unread ? context.colors.primary : null,
        semanticLabel: unread ? 'Unread' : null,
      ),
      title: Text(
        item['title'] as String,
        style: unread ? context.text.titleMedium : context.text.bodyLarge,
      ),
      subtitle: Text(
        '${item['body']}\n${formatMoment(readTime(item['createdAt'])!)}',
      ),
      onTap: () {
        onOpen();
        if (taskId != null) context.push('/task/$taskId');
      },
    );
  }
}

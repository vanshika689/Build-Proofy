import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../core/data/documents.dart';
import '../core/data/local_database.dart';
import '../core/data/sync_controller.dart';
import '../core/design/app_theme.dart';
import '../core/format.dart';
import '../core/network/api_client.dart';
import '../features/server_status/server_status.dart';
import '../features/server_status/server_status_controller.dart';

const notificationsPath = '/notifications';

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  static const _titles = ['Today', 'Tasks', 'Calendar', 'Insights'];
  static const _icons = [
    (Icons.today_outlined, Icons.today),
    (Icons.checklist_outlined, Icons.checklist),
    (Icons.calendar_month_outlined, Icons.calendar_month),
    (Icons.insights_outlined, Icons.insights),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread =
        ref.watch(
          documentProvider(notificationsPath)
              .select((document) => document.data?['unread']),
        ) as int? ??
        0;
    void select(int index) =>
        shell.goBranch(index, initialLocation: index == shell.currentIndex);

    final wide = MediaQuery.sizeOf(context).width >= 720;
    return Scaffold(
      appBar: AppBar(
        title: shell.currentIndex == 0
            ? Text(
                DateFormat('EEEE, d MMMM').format(DateTime.now()),
                style: context.text.bodyLarge?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              )
            : Text(
                _titles[shell.currentIndex],
                style: context.text.headlineSmall?.copyWith(fontSize: 28),
              ),
        actions: [
          IconButton(
            tooltip: unread == 0
                ? 'Notifications'
                : 'Notifications, $unread unread',
            onPressed: () => context.push('/notifications'),
            icon: Badge(
              isLabelVisible: unread > 0,
              label: Text('$unread'),
              child: const Icon(Icons.notifications_outlined),
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: () => context.push('/settings'),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              selectedIndex: shell.currentIndex,
              onDestinationSelected: select,
              labelType: NavigationRailLabelType.all,
              destinations: [
                for (final (index, title) in _titles.indexed)
                  NavigationRailDestination(
                    icon: Icon(_icons[index].$1),
                    selectedIcon: Icon(_icons[index].$2),
                    label: Text(title),
                  ),
              ],
            ),
          Expanded(
            child: Column(
              children: [
                const ConnectionBar(),
                Expanded(child: shell),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: shell.currentIndex == 3
          ? null
          : FloatingActionButton.extended(
              onPressed: () => context.push('/new-task'),
              icon: const Icon(Icons.add),
              label: const Text('New task'),
            ),
      bottomNavigationBar: wide
          ? null
          : DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: context.rule)),
              ),
              child: NavigationBar(
                selectedIndex: shell.currentIndex,
                onDestinationSelected: select,
                destinations: [
                  for (final (index, title) in _titles.indexed)
                    NavigationDestination(
                      icon: Icon(_icons[index].$1),
                      selectedIcon: Icon(_icons[index].$2),
                      label: title,
                    ),
                ],
              ),
            ),
    );
  }
}

// Says what does not work at the moment, and which changes need a decision
class ConnectionBar extends ConsumerWidget {
  const ConnectionBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(serverStatusProvider);
    final problem = ref.watch(syncProvider.select((sync) => sync.problem));
    final operations = ref.watch(operationsProvider).value ?? const [];
    final undecided = operations
        .where((item) => item.state != OperationState.waiting)
        .length;
    final waiting = operations.length - undecided;
    final saved = waiting == 0
        ? 'You can keep working.'
        : '${plural(waiting, 'change')} saved on this phone.';
    final (text, path) = switch (status) {
      _ when undecided > 0 => (
        '${plural(undecided, 'change')} '
            '${undecided == 1 ? 'needs' : 'need'} your decision.',
        '/changes',
      ),
      Waking() => ('The server is starting. $saved', '/server'),
      Disconnected(problem: ConnectionProblem.noInternet) => (
        'Offline. $saved',
        '/server',
      ),
      Disconnected() => ('The service is not available. $saved', '/server'),
      // The connection can be lost after the last status check
      _ when problem == ApiFailureKind.noInternet => (
        'Offline. $saved',
        '/server',
      ),
      _ when problem != null && problem != ApiFailureKind.rejected => (
        'The server is not answering. $saved',
        '/server',
      ),
      _ => (null, null),
    };
    if (text == null) return const SizedBox.shrink();
    return Semantics(
      liveRegion: true,
      child: Material(
        color: context.colors.secondaryContainer,
        child: InkWell(
          onTap: () => context.push(path!),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Spacing.md,
                vertical: Spacing.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      text,
                      style: context.text.bodyMedium?.copyWith(
                        color: context.colors.onSecondaryContainer,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    color: context.colors.onSecondaryContainer,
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

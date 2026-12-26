import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/data/documents.dart';
import '../core/data/task_store.dart';
import '../core/session/session_controller.dart';
import '../features/auth/auth_screens.dart';
import '../features/auth/setup_screen.dart';
import '../features/calendar/calendar_screen.dart';
import '../features/criteria/criteria_screen.dart';
import '../features/evidence/evidence_screen.dart';
import '../features/insights/insights_screen.dart';
import '../features/notifications/notifications_screen.dart';
import '../features/server_status/server_status.dart';
import '../features/server_status/server_status_controller.dart';
import '../features/server_status/server_status_screen.dart';
import '../features/settings/changes_screen.dart';
import '../features/settings/github_screen.dart';
import '../features/settings/labels_screen.dart';
import '../features/settings/privacy.dart';
import '../features/settings/profile_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/tasks/task_detail_screen.dart';
import '../features/tasks/task_form_screen.dart';
import '../features/tasks/task_list_screen.dart';
import '../features/today/today_screen.dart';
import '../features/verification/history_screen.dart';
import '../features/verification/report_screen.dart';
import 'shell.dart';

// Pages that make sense without an account
const _signedOutPages = {
  '/welcome',
  '/sign-in',
  '/register',
  '/confirm',
  '/reset',
};
const _openPages = {'/privacy', '/server'};

final routerProvider = Provider<GoRouter>((ref) {
  final changes = ValueNotifier(0);
  void changed(Object? _, Object? _) => changes.value++;
  ref
    ..listen(sessionProvider, changed)
    ..listen<Json?>(profileProvider, changed)
    ..listen(
      serverStatusProvider.select((status) => status is UpdateRequired),
      changed,
    );

  final router = GoRouter(
    initialLocation: '/',
    refreshListenable: changes,
    redirect: (context, state) {
      final page = state.uri.path;
      if (ref.read(serverStatusProvider) is UpdateRequired) return '/server';
      if (_openPages.contains(page)) return null;
      final session = ref.read(sessionProvider);
      if (session.isLoading) return page == '/splash' ? null : '/splash';
      if (session.value == null) {
        return _signedOutPages.contains(page) ? null : '/welcome';
      }
      final profile = ref.read(profileProvider);
      if (profile != null && profile['onboardingCompleted'] == false) {
        return page == '/setup' ? null : '/setup';
      }
      final outside = _signedOutPages.contains(page);
      return outside || const {'/', '/splash', '/setup'}.contains(page)
          ? '/today'
          : null;
    },
    routes: [
      GoRoute(path: '/', redirect: (_, _) => '/today'),
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
      GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
      GoRoute(path: '/sign-in', builder: (_, _) => const SignInScreen()),
      GoRoute(path: '/register', builder: (_, _) => const RegisterScreen()),
      GoRoute(
        path: '/confirm',
        redirect: (_, state) => state.extra is String ? null : '/sign-in',
        builder: (_, state) =>
            ConfirmEmailScreen(email: state.extra! as String),
      ),
      GoRoute(
        path: '/reset',
        builder: (_, state) =>
            ResetPasswordScreen(email: state.extra as String? ?? ''),
      ),
      GoRoute(path: '/setup', builder: (_, _) => const SetupScreen()),
      GoRoute(path: '/privacy', builder: (_, _) => const PrivacyScreen()),
      GoRoute(path: '/server', builder: (_, _) => const ServerStatusScreen()),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => AppShell(shell: shell),
        branches: [
          for (final (path, screen) in const [
            ('/today', TodayScreen()),
            ('/tasks', TaskListScreen()),
            ('/calendar', CalendarScreen()),
            ('/insights', InsightsScreen()),
          ])
            StatefulShellBranch(
              routes: [GoRoute(path: path, builder: (_, _) => screen)],
            ),
        ],
      ),
      GoRoute(
        path: '/new-task',
        pageBuilder: (_, state) => SheetPage(
          key: state.pageKey,
          child: TaskFormScreen(
            asSheet: true,
            parentId: state.uri.queryParameters['parent'],
            day: DateTime.tryParse(state.uri.queryParameters['day'] ?? ''),
          ),
        ),
      ),
      GoRoute(
        path: '/task/:id',
        builder: (_, state) =>
            TaskDetailScreen(id: state.pathParameters['id']!),
        routes: [
          GoRoute(
            path: 'edit',
            builder: (_, state) =>
                TaskFormScreen(taskId: state.pathParameters['id']),
          ),
          GoRoute(
            path: 'criteria',
            builder: (_, state) =>
                CriteriaScreen(taskId: state.pathParameters['id']!),
          ),
          GoRoute(
            path: 'evidence',
            builder: (_, state) =>
                EvidenceScreen(taskId: state.pathParameters['id']!),
          ),
        ],
      ),
      GoRoute(
        path: '/report/:id',
        builder: (_, state) => ReportScreen(id: state.pathParameters['id']!),
      ),
      GoRoute(path: '/history', builder: (_, _) => const HistoryScreen()),
      GoRoute(
        path: '/notifications',
        builder: (_, _) => const NotificationsScreen(),
      ),
      GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
      GoRoute(path: '/profile', builder: (_, _) => const ProfileScreen()),
      GoRoute(path: '/labels', builder: (_, _) => const LabelsScreen()),
      GoRoute(path: '/changes', builder: (_, _) => const ChangesScreen()),
      // GitHub opens this address with a code after the user agreed
      GoRoute(
        path: '/github',
        builder: (_, state) => GithubScreen(
          code: state.uri.queryParameters['code'],
          state: state.uri.queryParameters['state'],
          cancelled: state.uri.queryParameters.containsKey('cancelled'),
        ),
      ),
    ],
    // Unknown links open the start screen instead of an error page
    onException: (context, state, router) => router.go('/'),
  );
  ref.onDispose(() {
    router.dispose();
    changes.dispose();
  });
  return router;
});

// A route shown as a sheet from the bottom that grows with its content and
// the keyboard, up to the full height of the screen
class SheetPage<T> extends Page<T> {
  const SheetPage({required this.child, super.key});

  final Widget child;

  @override
  Route<T> createRoute(BuildContext context) => ModalBottomSheetRoute<T>(
    settings: this,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => child,
  );
}

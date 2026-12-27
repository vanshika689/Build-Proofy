import 'dart:async';

import 'package:build_proof/features/today/today_screen.dart';
import 'package:build_proof/core/notifications/reminders.dart';
import 'package:build_proof/app/early_links.dart';
import 'package:build_proof/app/router.dart';
import 'package:build_proof/core/data/documents.dart';
import 'package:build_proof/core/data/sync_controller.dart';
import 'package:build_proof/core/session/session_controller.dart';
import 'package:build_proof/features/settings/timezone_picker.dart';
import 'package:build_proof/features/tasks/task_tile.dart';
import 'package:build_proof/core/data/task_models.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../fake_backend.dart';
import '../helpers.dart';

const overviewName = 'GET /v1/tasks/$taskId/overview';

FakeBackend withTask(Body overview, {Body? me}) => FakeBackend({
  'GET /v1/changes': changes([serverTask()]),
  overviewName: overview,
  'GET /v1/me': ?me,
});

final signedInAnswer = replyJson(200, {
  'access_token': 'a',
  'refresh_token': 'r',
  'expires_in': 3600,
  'user': {'id': 'user', 'email': 'asha@example.com'},
});
final wrongPassword = replyJson(400, {'error_code': 'invalid_credentials'});

bool enabled(WidgetTester tester, String label) => tester
    .widget<FilledButton>(find.widgetWithText(FilledButton, label))
    .enabled;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('account', () {
    Future<void> fillIn(WidgetTester tester) async {
      await tester.enterText(
        find.byType(TextFormField).first,
        'asha@example.com',
      );
      await tester.enterText(find.byType(TextFormField).last, 'secret-pass-1');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await settle(tester);
    }

    testWidgets('signs in and shows the tasks of the account', (tester) async {
      final app = await openApp(
        tester,
        signedIn: false,
        backend: withTask(overview()),
        auth: ScriptedServer([signedInAnswer]),
      );
      expect(find.text('Done means proven'), findsOneWidget);
      await tapText(tester, 'Sign in');
      await fillIn(tester);
      expect(find.text('Build the login page'), findsOneWidget);
      expect(app.sessions.value, isNotNull);
    });

    testWidgets('a wrong password is explained', (tester) async {
      await openApp(
        tester,
        signedIn: false,
        path: '/sign-in',
        auth: ScriptedServer([wrongPassword]),
      );
      await fillIn(tester);
      expect(
        find.text('The email address or password is not correct.'),
        findsOneWidget,
      );
    });

    testWidgets('setup saves the time zone and the choices', (tester) async {
      final backend = FakeBackend({
        'GET /v1/me': profile(ready: false, consent: false),
        'PATCH /v1/me': profile(consent: false),
      });
      await openApp(tester, backend: backend);
      expect(find.text('Two choices'), findsOneWidget);
      await tapText(tester, 'Continue');
      expect(backend.bodiesOf('PATCH /v1/me').single, {
        'timezone': 'Europe/Berlin',
        'notifyReminders': true,
        'onboardingCompleted': true,
      });
      expect(backend.bodiesOf('POST /v1/me/consent'), isEmpty);
      expect(find.text('Welcome, Asha.'), findsOneWidget);
    });

    group('time zone selector', () {
      test('finds zones by city, region and offset', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final all = container.read(timezoneChoicesProvider);
        expect(all.length, greaterThan(300));
        expect(
          all.map((zone) => zone.name),
          containsAll(['UTC', 'Asia/Kolkata']),
        );
        expect(all.any((zone) => zone.name.startsWith('Etc/')), isFalse);

        List<String> names(String query) =>
            filterTimezones(all, query).map((zone) => zone.name).toList();
        expect(names('kolkata'), ['Asia/Kolkata']);
        expect(names('new york'), ['America/New_York']);
        expect(names('UTC+05:30'), contains('Asia/Kolkata'));
        expect(names('no such place'), isEmpty);
        expect(names(''), hasLength(all.length));
      });

      testWidgets('saves a chosen zone and keeps it', (tester) async {
        final backend = FakeBackend({
          'PATCH /v1/me': profile(more: {'timezone': 'Europe/Berlin'}),
        });
        final app = await openApp(tester, path: '/profile', backend: backend);
        await tapText(tester, 'Asia/Kolkata');
        expect(find.text('Search time zones'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'berlin');
        await settle(tester);
        expect(find.text('Europe/Berlin'), findsOneWidget);
        await tapText(tester, 'Europe/Berlin');

        expect(backend.bodiesOf('PATCH /v1/me'), [
          {'timezone': 'Europe/Berlin'},
        ]);
        expect(
          find.text('Time zone changed to Europe/Berlin.'),
          findsOneWidget,
        );
        expect(find.text('Search time zones'), findsNothing);
        expect(find.text('Europe/Berlin'), findsOneWidget);

        app.container.read(routerProvider).go('/settings');
        await settle(tester);
        app.container.read(routerProvider).go('/profile');
        await settle(tester);
        expect(find.text('Europe/Berlin'), findsOneWidget);
      });

      testWidgets('changes nothing for the current zone or when closed', (
        tester,
      ) async {
        final backend = FakeBackend();
        await openApp(tester, path: '/profile', backend: backend);
        await tapText(tester, 'Asia/Kolkata');
        await tester.enterText(find.byType(TextField), 'kolkata');
        await settle(tester);
        expect(find.byIcon(Icons.check), findsOneWidget);
        await tester.tap(find.text('Asia/Kolkata').last);
        await settle(tester);
        expect(
          find.text('Your time zone is already Asia/Kolkata.'),
          findsOneWidget,
        );

        await tapText(tester, 'Asia/Kolkata');
        await tester.tapAt(const Offset(200, 20));
        await settle(tester);
        expect(find.text('Search time zones'), findsNothing);
        expect(backend.bodiesOf('PATCH /v1/me'), isEmpty);
      });

      testWidgets('keeps the old zone when saving fails', (tester) async {
        final backend = FakeBackend({
          'PATCH /v1/me': const Refusal(503, 'unavailable', 'Try again soon.'),
        });
        await openApp(tester, path: '/profile', backend: backend);
        await tapText(tester, 'Asia/Kolkata');
        await tester.enterText(find.byType(TextField), 'berlin');
        await settle(tester);
        await tapText(tester, 'Europe/Berlin');
        expect(find.text('Try again soon.'), findsOneWidget);
        expect(find.text('Asia/Kolkata'), findsOneWidget);
      });
    });

    group('time zone of this phone', () {
      const button = 'Use the time zone of this phone';

      testWidgets('switches to it, says so and keeps it', (tester) async {
        final backend = FakeBackend({
          'PATCH /v1/me': profile(more: {'timezone': 'Europe/Berlin'}),
        });
        final app = await openApp(tester, path: '/profile', backend: backend);
        expect(find.text('Asia/Kolkata'), findsOneWidget);
        await tapText(tester, button);
        expect(backend.bodiesOf('PATCH /v1/me'), [
          {'timezone': 'Europe/Berlin'},
        ]);
        expect(
          find.text('Time zone changed to Europe/Berlin.'),
          findsOneWidget,
        );
        expect(find.text('Europe/Berlin'), findsOneWidget);

        app.container.read(routerProvider).go('/settings');
        await settle(tester);
        app.container.read(routerProvider).go('/profile');
        await settle(tester);
        expect(find.text('Europe/Berlin'), findsOneWidget);
      });

      testWidgets('says when it is already in use', (tester) async {
        final backend = FakeBackend();
        await openApp(
          tester,
          path: '/profile',
          backend: backend,
          phoneTimezone: () async => 'Asia/Kolkata',
        );
        await tapText(tester, button);
        expect(
          find.text(
            'Already set to Asia/Kolkata, the time zone of this phone.',
          ),
          findsOneWidget,
        );
        expect(backend.bodiesOf('PATCH /v1/me'), isEmpty);
      });

      testWidgets('explains when the phone does not tell its zone', (
        tester,
      ) async {
        final backend = FakeBackend();
        await openApp(
          tester,
          path: '/profile',
          backend: backend,
          phoneTimezone: () async => null,
        );
        await tapText(tester, button);
        expect(
          find.textContaining(
            'could not be read. Your time zone was not changed.',
          ),
          findsOneWidget,
        );
        expect(find.text('Asia/Kolkata'), findsOneWidget);
        expect(backend.bodiesOf('PATCH /v1/me'), isEmpty);
      });

      testWidgets('keeps the old zone when saving fails', (tester) async {
        final backend = FakeBackend({
          'PATCH /v1/me': const Refusal(503, 'unavailable', 'Try again soon.'),
        });
        await openApp(tester, path: '/profile', backend: backend);
        await tapText(tester, button);
        expect(find.text('Try again soon.'), findsOneWidget);
        expect(find.text('Asia/Kolkata'), findsOneWidget);
        expect(find.textContaining('Time zone changed'), findsNothing);
      });
    });

    testWidgets('signing out warns about unsent changes', (tester) async {
      final backend = FakeBackend({
        'POST /v1/operations': const Refusal(503, 'unavailable', 'Later.'),
      });
      final app = await openApp(tester, backend: backend);
      await app.container.read(taskStoreProvider).createTask({
        'title': 'Offline task',
      });
      app.container.read(routerProvider).go('/profile');
      await settle(tester);
      await tapText(tester, 'Sign out');
      expect(find.textContaining('1 change on this phone'), findsOneWidget);
      await tapText(tester, 'Sign out');
      expect(find.text('Done means proven'), findsOneWidget);
      expect(app.sessions.value, isNull);
    });

    testWidgets('deleting the account needs the password', (tester) async {
      final backend = FakeBackend({
        'POST /v1/me/delete': {'deleted': true},
      });
      final app = await openApp(
        tester,
        path: '/profile',
        backend: backend,
        auth: ScriptedServer([wrongPassword, signedInAnswer]),
      );
      await tapText(tester, 'Delete account');
      await tapText(tester, 'Continue');
      await tester.enterText(find.byType(TextField), 'wrong');
      await settle(tester, 1);
      await tapText(tester, 'Delete account');
      expect(find.text('The password is not correct.'), findsOneWidget);
      expect(backend.bodiesOf('POST /v1/me/delete'), isEmpty);
      await tester.enterText(find.byType(TextField), 'right');
      await settle(tester, 1);
      await tapText(tester, 'Delete account');
      expect(backend.bodiesOf('POST /v1/me/delete'), [
        {'confirm': 'DELETE'},
      ]);
      expect(app.sessions.value, isNull);
      expect(find.text('Done means proven'), findsOneWidget);
    });
  });

  group('tasks', () {
    testWidgets('creates a task and sends it', (tester) async {
      final app = await openApp(tester, path: '/new-task');
      await scrollTo(tester, find.text('Create task'));
      await tapText(tester, 'Create task');
      expect(find.text('Enter a title.'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, 'Write report');
      await scrollTo(tester, find.text('Create task'));
      await tapText(tester, 'Create task');
      expect(find.text('Write report'), findsWidgets);
      final body = app.backend.bodiesOf('POST /v1/operations').first! as Body;
      final operation = (body['operations'] as List).single as Body;
      expect(operation['type'], 'task.create');
    });

    testWidgets('a task made offline is sent later', (tester) async {
      final backend = FakeBackend()..online = false;
      final app = await openApp(tester, path: '/new-task', backend: backend);
      await tester.enterText(find.byType(TextFormField).first, 'Write report');
      await scrollTo(tester, find.text('Create task'));
      await tapText(tester, 'Create task');
      expect(find.text('Write report'), findsWidgets);
      expect(await app.container.read(taskStoreProvider).countUnsent(), 1);
      backend.online = true;
      await settle(tester, 60);
      expect(backend.bodiesOf('POST /v1/operations'), isNotEmpty);
    });

    testWidgets('a new task needs only a title and keeps the rest folded', (
      tester,
    ) async {
      final app = await openApp(tester, path: '/new-task');
      final noDate = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'No date'),
      );
      expect(noDate.selected, isTrue);
      expect(find.widgetWithText(TextFormField, 'Notes'), findsNothing);
      expect(find.text('More options'), findsOneWidget);
      final proof = tester.widget<SwitchListTile>(
        find.ancestor(
          of: find.text('Require proof'),
          matching: find.byType(SwitchListTile),
        ),
      );
      expect(proof.value, isFalse);
      await tester.enterText(find.byType(TextFormField).first, 'Water plants');
      await scrollTo(tester, find.text('Create task'));
      await tapText(tester, 'Create task');
      final body = app.backend.bodiesOf('POST /v1/operations').first! as Body;
      final operation = (body['operations'] as List).single as Body;
      final data = operation['data'] as Body;
      expect(data['title'], 'Water plants');
      expect(data['requiresProof'], isFalse);
      expect(data['dueAt'], isNull);
    });

    testWidgets('an everyday task is ticked off and can be undone', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final backend = FakeBackend({
        'GET /v1/changes': changes([
          serverTask(title: 'Water plants', more: {'requiresProof': false}),
        ]),
      });
      final app = await openApp(tester, backend: backend);
      backend.online = false;
      await tester.tap(find.bySemanticsLabel('Mark Water plants done'));
      await settle(tester, 1);
      expect(find.text('Water plants is done.'), findsOneWidget);
      expect(find.bySemanticsLabel('Mark Water plants done'), findsNothing);
      await tester.tap(find.widgetWithText(SnackBarAction, 'Undo'));
      await settle(tester, 1);
      expect(find.bySemanticsLabel('Mark Water plants done'), findsOneWidget);
      backend.online = true;
      unawaited(app.container.read(syncProvider.notifier).sync());
      await settle(tester, 5);
      final sent = [
        for (final body in backend.bodiesOf('POST /v1/operations'))
          for (final item
              in ((body! as Body)['operations'] as List).cast<Body>())
            if (item['type'] == 'task.status') item,
      ];
      expect(sent.toString(), allOf(contains('done'), contains('reopened')));
      semantics.dispose();
    });

    testWidgets('the done filter lists ticked-off tasks only', (tester) async {
      final app = await openApp(
        tester,
        backend: FakeBackend({
          'GET /v1/changes': changes([
            serverTask(
              title: 'Water plants',
              status: 'done',
              more: {
                'requiresProof': false,
                'doneAt': '2026-12-01T09:00:00.000Z',
              },
            ),
            serverTask(
              id: 'b0000000-0000-4000-8000-000000000009',
              title: 'Essay',
              status: 'completed',
              more: {'completedAt': '2026-12-01T09:00:00.000Z'},
            ),
          ]),
        }),
      );
      app.container.read(routerProvider).go('/tasks');
      await settle(tester);
      expect(find.text('Water plants'), findsNothing);
      for (final (filter, shown, hidden) in [
        ('Done', 'Water plants', 'Essay'),
        ('Proven', 'Essay', 'Water plants'),
      ]) {
        final chip = find.widgetWithText(ChoiceChip, filter);
        await tester.ensureVisible(chip);
        await settle(tester);
        await tester.tap(chip);
        await settle(tester);
        expect(find.text(shown), findsOneWidget);
        expect(find.text(hidden), findsNothing);
      }
    });

    testWidgets('insights count done apart from proven', (tester) async {
      await openApp(
        tester,
        path: '/insights',
        backend: FakeBackend({'GET /v1/analytics': analytics()}),
      );
      expect(find.text('This week: 1 task proven, 2 done'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(find.text('Proven'), findsOneWidget);
    });

    testWidgets('says when the connection is lost', (tester) async {
      final app = await openApp(tester, backend: withTask(overview()));
      expect(find.textContaining('Offline.'), findsNothing);
      app.backend.online = false;
      await app.container.read(taskStoreProvider).createTask({
        'title': 'Offline task',
      });
      await settle(tester, 3);
      expect(
        find.text('Offline. 1 change saved on this phone.'),
        findsOneWidget,
      );
    });

    testWidgets('a page loads by itself after the connection returns', (
      tester,
    ) async {
      final app = await openApp(
        tester,
        backend: FakeBackend({'GET /v1/attempts/a1': report()}),
      );
      app.backend.online = false;
      app.container.read(routerProvider).go('/report/a1');
      await settle(tester);
      expect(find.text('Not available'), findsOneWidget);
      app.backend.online = true;
      await settle(tester, 15);
      expect(find.textContaining('No email field is visible.'), findsOneWidget);
    });

    testWidgets('a new task opened from the app icon closes to Today', (
      tester,
    ) async {
      await openApp(tester, path: '/new-task');
      await tester.enterText(find.byType(TextFormField).first, 'Quick one');
      await settle(tester, 1);
      await tester.binding.handlePopRoute();
      await settle(tester, 1);
      await tapText(tester, 'Discard');
      expect(find.text('Quick one'), findsNothing);
      expect(find.byType(TodayScreen), findsOneWidget);
    });

    testWidgets('editing asks before changes are lost', (tester) async {
      await openApp(
        tester,
        path: '/task/$taskId/edit',
        backend: withTask(overview()),
      );
      await tester.enterText(find.byType(TextFormField).first, 'Other title');
      await settle(tester, 1);
      await tester.binding.handlePopRoute();
      await settle(tester, 1);
      expect(find.text('Discard changes?'), findsOneWidget);
      await tapText(tester, 'Cancel');
      expect(find.text('Other title'), findsOneWidget);
    });
  });

  group('steps', () {
    final parentId = taskId;
    const childId = 'b0000000-0000-4000-8000-000000000002';
    const doneId = 'b0000000-0000-4000-8000-000000000003';
    const otherId = 'b0000000-0000-4000-8000-000000000004';
    const otherChildId = 'b0000000-0000-4000-8000-000000000005';
    const plainId = 'b0000000-0000-4000-8000-000000000006';
    String inDays(int days) => DateTime.now()
        .add(Duration(days: days, minutes: 30))
        .toUtc()
        .toIso8601String();

    Body parent({Body more = const {}}) => serverTask(
      title: 'Read chapter 1 and 2',
      more: {'requiresProof': false, ...more},
    );
    Body child({Body more = const {}}) => serverTask(
      id: childId,
      title: 'The earth core',
      more: {'parentTaskId': parentId, 'requiresProof': false, ...more},
    );
    Body done() => serverTask(
      id: doneId,
      title: 'Plate notes',
      status: 'completed',
      more: {'parentTaskId': parentId},
    );
    Body other() => serverTask(
      id: otherId,
      title: 'Write report',
      more: {'requiresProof': false},
    );
    Body otherChild() => serverTask(
      id: otherChildId,
      title: 'Outline',
      more: {'parentTaskId': otherId, 'requiresProof': false},
    );
    Body plain() => serverTask(
      id: plainId,
      title: 'Buy notebook',
      more: {'requiresProof': false},
    );
    FakeBackend backendWith(
      List<Body> tasks, {
      List<Body> categories = const [],
    }) => FakeBackend({
      'GET /v1/changes': {...changes(tasks), 'categories': categories},
    });
    Finder chevron(String tooltip) => find.byTooltip(tooltip);
    String announced(WidgetTester tester, String title) =>
        tester.getSemantics(find.text(title)).label;
    const nested = 'Step of Read chapter 1 and 2';

    Task task(String id, {String? parent, String? due}) => Task({
      'id': id,
      'title': id,
      'status': 'pending',
      'parentTaskId': parent,
      'dueAt': due,
    });
    List<String> rowsOf(List<TaskRow> rows) => [
      for (final row in rows) '${row.task.id}${row.depth}',
    ];

    test('rows are collapsed by default and keep tasks needing attention', () {
      final now = DateTime(2026, 12, 18, 9);
      final list = [
        task('C', parent: 'P'),
        task('X'),
        task('P'),
        task('G', parent: 'C', due: '2026-12-17T09:00:00Z'),
        task('D', parent: 'P'),
        task('O', parent: 'missing'),
      ];
      expect(rowsOf(taskRows(list, {}, now: now)), [
        'X0',
        'P0',
        'C1',
        'G2',
        'O0',
      ]);
      expect(rowsOf(taskRows(list, {'P'}, now: now)), [
        'X0',
        'P0',
        'C1',
        'G2',
        'D1',
        'O0',
      ]);
      expect(rowsOf(taskRows(list, {}, showAll: true, now: now)).length, 6);
      final collapsed = taskRows([task('P'), task('D', parent: 'P')], {});
      expect(rowsOf(collapsed), ['P0']);
      expect(collapsed.single.nested, 1);
      expect(collapsed.single.expanded, isFalse);
    });

    test('a loop in the data still lists every task once', () {
      final rows = taskRows(
        [task('A', parent: 'B'), task('B', parent: 'A')],
        {'A', 'B'},
      );
      expect(rowsOf(rows), ['A0', 'B1']);
    });

    testWidgets('Today collapses steps and shows progress', (tester) async {
      final semantics = tester.ensureSemantics();
      await openApp(
        tester,
        backend: backendWith([child(), parent(), done(), plain()]),
      );
      expect(find.text('Steps 1 of 2'), findsOneWidget);
      expect(find.text('The earth core'), findsNothing);
      expect(find.text('Plate notes'), findsNothing);
      expect(chevron('Show steps'), findsOneWidget);
      await tester.tap(chevron('Show steps'));
      await settle(tester);
      expect(find.text('The earth core'), findsOneWidget);
      expect(announced(tester, 'The earth core'), startsWith(nested));
      expect(find.text('Steps'), findsNothing);
      final parentTop = tester.getTopLeft(find.text('Read chapter 1 and 2'));
      final childTop = tester.getTopLeft(find.text('The earth core'));
      expect(childTop.dy, greaterThan(parentTop.dy));
      expect(childTop.dx, greaterThan(parentTop.dx));
      await tester.tap(chevron('Hide steps'));
      await settle(tester);
      expect(find.text('The earth core'), findsNothing);
      await tester.tap(find.text('Steps 1 of 2'));
      await settle(tester);
      expect(find.text('The earth core'), findsOneWidget);
      expect(find.text('Steps'), findsNothing);
      semantics.dispose();
    });

    testWidgets('only tasks with listed subtasks get a chevron', (
      tester,
    ) async {
      await openApp(tester, backend: backendWith([plain(), other()]));
      expect(find.text('Buy notebook'), findsOneWidget);
      expect(chevron('Show steps'), findsNothing);
      expect(find.textContaining('Steps '), findsNothing);
    });

    testWidgets('parents expand on their own and stay open after updates', (
      tester,
    ) async {
      final app = await openApp(
        tester,
        backend: backendWith([parent(), child(), other(), otherChild()]),
      );
      expect(chevron('Show steps'), findsNWidgets(2));
      await tester.tap(chevron('Show steps').first);
      await settle(tester);
      expect(find.text('Hide steps'), findsNothing);
      expect(chevron('Hide steps'), findsOneWidget);
      expect(chevron('Show steps'), findsOneWidget);
      final shown = find.text('The earth core').evaluate().isNotEmpty
          ? 'The earth core'
          : 'Outline';
      final hidden = shown == 'Outline' ? 'The earth core' : 'Outline';
      expect(find.text(hidden), findsNothing);
      unawaited(app.container.read(syncProvider.notifier).sync());
      await settle(tester);
      app.container.read(routerProvider).go('/tasks');
      await settle(tester);
      app.container.read(routerProvider).go('/');
      await settle(tester);
      expect(find.text(shown), findsOneWidget);
      expect(find.text(hidden), findsNothing);
      await tester.tap(chevron('Show steps'));
      await settle(tester);
      expect(find.text('The earth core'), findsOneWidget);
      expect(find.text('Outline'), findsOneWidget);
    });

    testWidgets('a subtask and its parent each open their own details', (
      tester,
    ) async {
      final app = await openApp(
        tester,
        backend: backendWith([parent(), child()]),
      );
      await tester.tap(chevron('Show steps'));
      await settle(tester);
      await tapText(tester, 'The earth core');
      expect(
        app.container.read(routerProvider).state.uri.path,
        '/task/$childId',
      );
      app.container.read(routerProvider).go('/');
      await settle(tester);
      await tapText(tester, 'Read chapter 1 and 2');
      expect(
        app.container.read(routerProvider).state.uri.path,
        '/task/$parentId',
      );
    });

    testWidgets('a subtask due today stays in sight under its parent', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await openApp(
        tester,
        backend: backendWith([
          parent(more: {'dueAt': inDays(0)}),
          child(more: {'dueAt': inDays(0)}),
          done(),
        ]),
      );
      expect(find.textContaining('2 still to do'), findsOneWidget);
      expect(find.text('The earth core'), findsOneWidget);
      expect(announced(tester, 'The earth core'), startsWith(nested));
      expect(chevron('Show steps'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('an overdue subtask of a later parent stands alone', (
      tester,
    ) async {
      await openApp(
        tester,
        backend: backendWith([
          parent(more: {'dueAt': inDays(5)}),
          child(more: {'dueAt': inDays(-1)}),
        ]),
      );
      expect(find.textContaining('1 still to do'), findsOneWidget);
      expect(find.text('The earth core'), findsOneWidget);
      expect(find.textContaining('Overdue'), findsOneWidget);
      expect(find.text('Part of Read chapter 1 and 2'), findsOneWidget);
      expect(chevron('Show steps'), findsNothing);
      expect(find.text('Steps 0 of 1'), findsOneWidget);
      await tapText(tester, 'Part of Read chapter 1 and 2');
      expect(find.text('Steps'), findsWidgets);
    });

    testWidgets('Tasks collapses subtasks and search finds them', (
      tester,
    ) async {
      final app = await openApp(
        tester,
        backend: backendWith([parent(), child()]),
      );
      app.container.read(routerProvider).go('/tasks');
      await settle(tester);
      expect(find.text('The earth core'), findsNothing);
      expect(find.text('Steps 0 of 1'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'earth');
      await settle(tester);
      expect(find.text('Read chapter 1 and 2'), findsNothing);
      expect(find.text('The earth core'), findsOneWidget);
      expect(find.text('Part of Read chapter 1 and 2'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'a');
      await settle(tester);
      expect(find.text('Read chapter 1 and 2'), findsOneWidget);
      expect(find.text('The earth core'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await settle(tester);
      expect(find.text('The earth core'), findsNothing);
    });

    testWidgets('a filter that leaves out the parent names it', (tester) async {
      final app = await openApp(
        tester,
        backend: backendWith(
          [
            parent(),
            child(more: {'categoryId': 'c0000000-0000-4000-8000-000000000001'}),
          ],
          categories: [
            {
              'id': 'c0000000-0000-4000-8000-000000000001',
              'name': 'Geology',
              'color': '#3366CC',
              'revision': 1,
              'updatedAt': '2026-12-01T08:00:00.000Z',
            },
          ],
        ),
      );
      app.container.read(routerProvider).go('/tasks');
      await settle(tester);
      await tester.tap(find.byTooltip('Sort and filter'));
      await settle(tester);
      final chip = find.widgetWithText(ChoiceChip, 'Geology');
      await tester.ensureVisible(chip);
      await settle(tester);
      await tester.tap(chip);
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('Read chapter 1 and 2'), findsNothing);
      expect(find.text('The earth core'), findsOneWidget);
      expect(find.text('Part of Read chapter 1 and 2'), findsOneWidget);
    });

    testWidgets('the calendar names the parent of a subtask', (tester) async {
      final app = await openApp(
        tester,
        backend: backendWith([
          parent(more: {'dueAt': inDays(0)}),
          child(more: {'dueAt': inDays(0)}),
        ]),
      );
      app.container.read(routerProvider).go('/calendar');
      await settle(tester);
      expect(find.text('The earth core'), findsOneWidget);
      expect(find.text('Part of Read chapter 1 and 2'), findsOneWidget);
      expect(chevron('Show steps'), findsNothing);
      expect(find.text('Steps 0 of 1'), findsOneWidget);
    });
  });

  group('task details', () {
    final confirmed = version([criterion()]);
    const verifyName = 'POST /v1/tasks/$taskId/verifications';

    testWidgets('leads from criteria to evidence to verification', (
      tester,
    ) async {
      for (final (state, label) in [
        (overview(), 'Set criteria'),
        (overview(draft: confirmed), 'Review criteria'),
        (overview(criteria: confirmed), 'Add evidence'),
        (
          overview(criteria: confirmed, evidence: [evidenceItem()]),
          'Verify 1 item',
        ),
      ]) {
        final app = await openApp(
          tester,
          path: '/task/$taskId',
          backend: withTask(state),
        );
        expect(
          find.ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate(
              (widget) => widget is FilledButton,
            ),
          ),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox());
        app.container.dispose();
      }
    });

    testWidgets('repeats a lost request with the same key', (tester) async {
      final backend = withTask(
        overview(criteria: confirmed, evidence: [evidenceItem()]),
      );
      backend.answers[verifyName] = const Refusal(500, 'internal', 'Problem.');
      await openApp(tester, path: '/task/$taskId', backend: backend);
      Future<void> verify() async {
        await tapText(tester, 'Verify 1 item');
        await tapText(tester, 'Start verification');
      }

      Set<Object?> keys() => {
        for (final body in backend.bodiesOf(verifyName)) (body! as Body)['key'],
      };

      await verify();
      await verify();
      expect(keys(), hasLength(1));
      backend.answers[verifyName] = {'id': 'j1'};
      await verify();
      await verify();
      expect(keys(), hasLength(2));
    });

    testWidgets('sends nothing for analysis without consent', (tester) async {
      final backend = withTask(
        overview(criteria: confirmed, evidence: [evidenceItem()]),
        me: profile(consent: false),
      );
      await openApp(tester, path: '/task/$taskId', backend: backend);
      await tapText(tester, 'Verify 1 item');
      await tapText(tester, 'Start verification');
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(backend.bodiesOf(verifyName), isEmpty);
      expect(backend.bodiesOf('POST /v1/me/consent'), isEmpty);
    });

    testWidgets('automatic checks need no consent', (tester) async {
      final backend = withTask(
        overview(
          criteria: version([
            {...criterion(), 'method': 'deterministic'},
          ]),
          evidence: [evidenceItem()],
        ),
        me: profile(consent: false),
      );
      backend.answers[verifyName] = {'id': 'j1'};
      await openApp(tester, path: '/task/$taskId', backend: backend);
      await tapText(tester, 'Verify 1 item');
      await tapText(tester, 'Start verification');
      expect(backend.bodiesOf(verifyName), hasLength(1));
    });

    testWidgets('the verify sheet starts with every item chosen', (
      tester,
    ) async {
      final backend = withTask(
        overview(
          criteria: confirmed,
          evidence: [
            evidenceItem(),
            evidenceItem(id: 'e2', type: 'image'),
          ],
        ),
      );
      backend.answers[verifyName] = {'id': 'j1'};
      await openApp(tester, path: '/task/$taskId', backend: backend);
      await tapText(tester, 'Verify 2 items');
      final boxes = tester.widgetList<CheckboxListTile>(
        find.byType(CheckboxListTile),
      );
      expect(boxes, hasLength(2));
      expect(boxes.every((box) => box.value ?? false), isTrue);
      // Verifications have no daily limit, so no count is shown
      expect(find.textContaining('left today'), findsNothing);
      await tapText(tester, 'Start verification');
      final body = backend.bodiesOf(verifyName).single! as Body;
      expect(body['evidenceIds'], unorderedEquals(['e1', 'e2']));
    });

    Body job({String? waiting}) => {
      'id': 'j1',
      'taskId': taskId,
      'kind': 'verification',
      'status': waiting == null ? 'running' : 'waiting',
      'stage': 'semantic',
      'waitingReason': waiting,
      'expectedAfter': waiting == null ? null : '2026-12-18T00:05:00.000Z',
    };

    testWidgets('follows a verification until the result', (tester) async {
      final backend = withTask(overview(criteria: confirmed, job: job()));
      await openApp(tester, path: '/task/$taskId', backend: backend);
      expect(find.text('Checking each criterion'), findsOneWidget);
      expect(find.text('Verify'), findsNothing);

      backend.answers[overviewName] = overview(
        criteria: confirmed,
        attempts: [attempt()],
        verdicts: {'c1': 'passed'},
      );
      await settle(tester, 5);
      expect(find.text('Checking each criterion'), findsNothing);
      expect(find.text('One of two points is met.'), findsOneWidget);
      final calls = backend.bodiesOf(overviewName).length;
      await settle(tester, 30);
      expect(backend.bodiesOf(overviewName).length, calls);
    });

    testWidgets('keeps following through a retry until the result', (
      tester,
    ) async {
      final backend = withTask(
        overview(
          criteria: confirmed,
          job: job(waiting: 'server_busy'),
        ),
      );
      final app = await openApp(
        tester,
        path: '/task/$taskId',
        backend: backend,
      );
      expect(
        find.textContaining('It is tried again by itself'),
        findsOneWidget,
      );

      // A check that fails while another refresh runs must not end the following
      var overlapped = false;
      backend.answers[overviewName] = (_) {
        if (overlapped) return overview(criteria: confirmed, job: job());
        overlapped = true;
        unawaited(
          app.container
              .read(documentProvider(overviewPath(taskId)).notifier)
              .refresh(),
        );
        return const Refusal(503, 'server_busy', 'Busy');
      };
      await settle(tester, 8);
      expect(overlapped, isTrue);
      expect(find.text('Checking each criterion'), findsOneWidget);
      expect(find.textContaining('It is tried again by itself'), findsNothing);

      backend.answers[overviewName] = overview(
        criteria: confirmed,
        attempts: [attempt()],
        verdicts: {'c1': 'passed'},
      );
      await settle(tester, 8);
      expect(find.text('Checking each criterion'), findsNothing);
      expect(find.text('One of two points is met.'), findsOneWidget);
    });

    testWidgets('explains a spent daily allowance', (tester) async {
      await openApp(
        tester,
        path: '/task/$taskId',
        backend: withTask(
          overview(
            criteria: confirmed,
            job: job(waiting: 'quota'),
          ),
        ),
      );
      expect(find.textContaining('free daily allowance'), findsOneWidget);
      expect(find.textContaining('continues by itself'), findsOneWidget);
      expect(find.text('Verified'), findsNothing);
      expect(find.textContaining('Next try'), findsOneWidget);
    });

    testWidgets('a challenge can be answered', (tester) async {
      final backend = withTask(
        overview(
          criteria: confirmed,
          attempts: [attempt()],
          challenge: {
            'id': 'h1',
            'attemptId': 'a1',
            'kind': 'plan',
            'feedback': 'Nearly there.',
            'prompt': 'What is the next small step?',
            'status': 'open',
          },
        ),
      );
      backend.answers['POST /v1/challenges/h1/respond'] = {
        'accepted': false,
        'note': 'Say a little more.',
      };
      await openApp(tester, path: '/task/$taskId', backend: backend);
      await tester.enterText(find.byType(TextField), 'Add a button');
      await settle(tester, 1);
      await tapText(tester, 'Save answer');
      expect(find.text('Say a little more.'), findsOneWidget);
      expect(backend.bodiesOf('POST /v1/challenges/h1/respond'), [
        {'response': 'Add a button'},
      ]);
    });
  });

  group('criteria', () {
    const saveName = 'PUT /v1/tasks/$taskId/criteria';

    Future<void> openAdvanced(WidgetTester tester, [int index = 0]) async {
      final toggle = find.text('Advanced').at(index);
      await tester.ensureVisible(toggle);
      await settle(tester, 1);
      await tester.tap(toggle);
      await settle(tester, 1);
    }

    testWidgets('suggests, edits and saves criteria in one step', (
      tester,
    ) async {
      final draft = version(
        [
          criterion(weight: 60),
          criterion(id: 'c2', description: 'The page has a title', weight: 40),
        ],
        more: {
          'status': 'draft',
          'clarifyingQuestions': ['Which fields are needed?'],
          'suggestedSubtasks': ['Draw the form'],
        },
      );
      final backend = withTask(overview());
      backend.answers.addAll({
        'POST /v1/tasks/$taskId/criteria/generate': draft,
        saveName: draft,
      });
      await openApp(tester, path: '/task/$taskId/criteria', backend: backend);
      expect(find.text('What does done look like?'), findsOneWidget);
      await tapText(tester, 'Suggest');
      expect(find.text('Which fields are needed?'), findsOneWidget);
      expect(find.text('Draw the form'), findsOneWidget);
      await openAdvanced(tester);
      await tester.tap(find.byTooltip('More weight').first);
      await settle(tester, 1);
      await scrollTo(tester, find.text('Save criteria'));
      await tapText(tester, 'Save criteria');
      final body = backend.bodiesOf(saveName).single! as Body;
      final weights = [
        for (final item in body['criteria'] as List) (item as Body)['weight'],
      ];
      expect(weights, [62, 38]);
      expect(
        backend.bodiesOf('POST /v1/tasks/$taskId/criteria/confirm'),
        isEmpty,
      );
    });

    testWidgets('plain sentences are sent without weights or kinds', (
      tester,
    ) async {
      final backend = withTask(overview());
      backend.answers[saveName] = version([criterion()]);
      await openApp(tester, path: '/task/$taskId/criteria', backend: backend);
      await tapText(tester, 'Save criteria');
      expect(find.text('Write at least one point.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'At least 50 words');
      await tapText(tester, 'Add a point');
      await tester.enterText(find.byType(TextField).at(1), 'Cites a source');
      await tapText(tester, 'Add a point');
      await scrollTo(tester, find.text('Save criteria'));
      await tapText(tester, 'Save criteria');
      final body = backend.bodiesOf(saveName).single! as Body;
      expect(body['criteria'], [
        {'description': 'At least 50 words', 'mandatory': true},
        {'description': 'Cites a source', 'mandatory': true},
      ]);
    });

    testWidgets('adds an own point with an automatic check', (tester) async {
      final backend = withTask(overview());
      backend.answers[saveName] = version([criterion()]);
      await openApp(tester, path: '/task/$taskId/criteria', backend: backend);
      await tester.enterText(
        find.byType(TextField).first,
        'The summary has 200 words',
      );
      await openAdvanced(tester);
      await tapText(tester, 'Evidence, hint and check');
      await tapText(tester, 'None');
      await tapText(tester, 'Enough words');
      await tapText(tester, 'Save point');
      expect(find.text('This is needed.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Minimum word count'),
        '200',
      );
      await tapText(tester, 'Save point');
      await scrollTo(tester, find.text('Save criteria'));
      await tapText(tester, 'Save criteria');
      final body = backend.bodiesOf(saveName).single! as Body;
      final item = (body['criteria'] as List).single as Body;
      expect(item['description'], 'The summary has 200 words');
      expect(item['check'], {'kind': 'text_length', 'words': 200});
      expect(item.containsKey('weight'), isFalse);
      // Every kind stays accepted when none was chosen
      expect(item.containsKey('evidenceTypes'), isFalse);
    });

    testWidgets('keeps a saved word count under the minimum label', (
      tester,
    ) async {
      final saved = version([
        {
          ...criterion(description: 'The essay is long enough'),
          'evidenceTypes': ['text'],
          'method': 'deterministic',
          'check': {'kind': 'text_length', 'words': 50},
        },
      ]);
      final backend = withTask(overview(criteria: saved));
      backend.answers[saveName] = saved;
      await openApp(tester, path: '/task/$taskId/criteria', backend: backend);
      await openAdvanced(tester);
      await tapText(tester, 'Evidence, hint and check');
      final field = find.widgetWithText(TextFormField, 'Minimum word count');
      expect(field, findsOneWidget);
      expect(tester.widget<TextFormField>(field).controller!.text, '50');
      expect(find.text('Fewest words'), findsNothing);
      await tapText(tester, 'Save point');
      await scrollTo(tester, find.text('Save criteria'));
      await tapText(tester, 'Save criteria');
      final body = backend.bodiesOf(saveName).single! as Body;
      final item = (body['criteria'] as List).single as Body;
      expect(item['check'], {'kind': 'text_length', 'words': 50});
      expect(item['method'], 'deterministic');
      expect(item['evidenceTypes'], ['text']);
    });

    testWidgets('unsaved edits survive closing the page', (tester) async {
      final backend = withTask(overview(draft: version([criterion()])));
      final app = await openApp(
        tester,
        path: '/task/$taskId/criteria',
        backend: backend,
      );
      await openAdvanced(tester);
      await tester.tap(find.byTooltip('Less weight'));
      await settle(tester, 1);
      app.container.read(routerProvider).go('/today');
      await settle(tester, 1);
      app.container.read(routerProvider).go('/task/$taskId/criteria');
      await settle(tester);
      await openAdvanced(tester);
      expect(find.text('95%'), findsOneWidget);
    });
  });

  group('evidence', () {
    const sendName = 'POST /v1/tasks/$taskId/evidence';
    late FakeBackend backend;

    Future<void> open(WidgetTester tester, Object answer) async {
      backend = withTask(overview(criteria: version([criterion()])));
      backend.answers[sendName] = answer;
      await openApp(tester, path: '/task/$taskId/evidence', backend: backend);
    }

    Future<void> addText(WidgetTester tester) async {
      await tapText(tester, 'Write or paste text');
      await tester.enterText(find.byType(TextFormField), 'My proof');
      await tapText(tester, 'Add');
    }

    testWidgets('checks addresses before sending them', (tester) async {
      await open(tester, evidenceItem());
      expect(find.text('A picture of the form'), findsOneWidget);
      await tapText(tester, 'GitHub commit');
      await tester.enterText(
        find.byType(TextFormField),
        'https://example.com/x',
      );
      await tapText(tester, 'Add');
      expect(find.text('Enter a github.com address.'), findsOneWidget);
      await tester.enterText(
        find.byType(TextFormField),
        'https://github.com/a/b/commit/0123456789abcdef',
      );
      await tapText(tester, 'Add');
      final body = backend.bodiesOf(sendName).single! as Body;
      expect(body['type'], 'github_commit');
      expect(body['testingAuthorized'], isFalse);
    });

    testWidgets('keeps evidence on the phone while offline', (tester) async {
      await open(tester, evidenceItem());
      backend.online = false;
      await addText(tester);
      await scrollTo(tester, find.text('My proof'));
      expect(find.textContaining('Saved on this phone'), findsOneWidget);
      backend.online = true;
      await tester.tap(find.byTooltip('Upload again'));
      await settle(tester);
      expect(backend.bodiesOf(sendName), hasLength(1));
      expect(find.textContaining('Saved on this phone'), findsNothing);
    });

    testWidgets('shows why the server refused evidence', (tester) async {
      const reason = 'This task already has 40 items.';
      await open(tester, const Refusal(409, 'too_many', reason));
      await addText(tester);
      await scrollTo(tester, find.text(reason));
      expect(find.byTooltip('Remove'), findsOneWidget);
    });
  });

  testWidgets('a report explains the result and takes an appeal', (
    tester,
  ) async {
    const reason = 'The field is at the bottom of the picture.';
    final backend = withTask(overview());
    backend.answers.addAll({
      'GET /v1/attempts/a1': report(),
      'POST /v1/attempts/a1/appeal': {'id': 'j2'},
    });
    await openApp(tester, path: '/report/a1', backend: backend);
    expect(find.text('No email field is visible.'), findsOneWidget);
    expect(find.textContaining('confidence 82%'), findsOneWidget);
    await scrollTo(tester, find.text('Appeal this result'));
    await tapText(tester, 'Appeal this result');
    await tester.enterText(find.byType(TextField), 'Short');
    await settle(tester, 1);
    expect(enabled(tester, 'Send appeal'), isFalse);
    await tester.enterText(find.byType(TextField), reason);
    await settle(tester, 1);
    await tapText(tester, 'Send appeal');
    final body = backend.bodiesOf('POST /v1/attempts/a1/appeal').single!;
    expect((body as Body)['reason'], reason);
    expect(find.text('Build the login page'), findsWidgets);
  });

  group('settings', () {
    testWidgets('saves choices and withdraws consent', (tester) async {
      final backend = FakeBackend({
        'PATCH /v1/me': profile(),
        'POST /v1/me/consent': profile(consent: false),
      });
      await openApp(tester, path: '/settings', backend: backend);
      await scrollTo(tester, find.text('Planning questions'));
      await tapText(tester, 'Planning questions');
      expect(backend.bodiesOf('PATCH /v1/me'), [
        {'challengesEnabled': false},
      ]);
      await scrollTo(tester, find.text('Analyse my evidence'));
      await tapText(tester, 'Analyse my evidence');
      expect(backend.bodiesOf('POST /v1/me/consent'), [
        {'granted': false},
      ]);
    });

    testWidgets('turns the daily summary on and keeps its time', (
      tester,
    ) async {
      final app = await openApp(tester, path: '/settings');
      await scrollTo(tester, find.text('Daily summary'));
      expect(find.text('Summary time'), findsNothing);
      await tapText(tester, 'Daily summary');
      expect(app.container.read(dailySummaryProvider).enabled, isTrue);
      await scrollTo(tester, find.text('Summary time'));
      expect(find.text('8:00 AM'), findsOneWidget);
      await tapText(tester, 'Daily summary');
      expect(app.container.read(dailySummaryProvider).enabled, isFalse);
      expect(find.text('Summary time'), findsNothing);
    });

    testWidgets('opens only GitHub for linking', (tester) async {
      const startName = 'POST /v1/github/start';
      final backend = FakeBackend({
        startName: {'url': 'https://github.com/login/oauth'},
      });
      final app = await openApp(tester, path: '/github', backend: backend);
      await tapText(tester, 'Continue on GitHub');
      expect(app.opened.single.host, 'github.com');
      backend.answers[startName] = {'url': 'https://evil.test/'};
      await tapText(tester, 'Continue on GitHub');
      expect(app.opened, hasLength(1));
    });

    testWidgets('finishes linking after GitHub returns', (tester) async {
      final backend = FakeBackend({
        'POST /v1/github/finish': {'login': 'asha', 'includesPrivate': false},
      });
      await openApp(
        tester,
        path: '/github?code=abc&state=xyz',
        backend: backend,
      );
      expect(backend.bodiesOf('POST /v1/github/finish'), [
        {'code': 'abc', 'state': 'xyz'},
      ]);
    });

    testWidgets('going back from a returned link stays in the app', (
      tester,
    ) async {
      await openApp(tester, path: '/github?cancelled=1');
      expect(find.text('Linking was cancelled.'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.widgetWithText(NavigationBar, 'Today'), findsOneWidget);
      expect(find.text('Linking was cancelled.'), findsNothing);
    });

    testWidgets('keeps a link that arrives while the app starts', (
      tester,
    ) async {
      final links = EarlyLinks();
      await tester.binding.handlePushRoute(
        'com.buildproof.app://app/github?cancelled=1',
      );
      final app = await openApp(tester);
      links.handOverTo(app.container.read(routerProvider));
      tester.binding.scheduleFrame();
      await settle(tester);
      expect(find.text('Linking was cancelled.'), findsOneWidget);
    });

    testWidgets('lets the person decide about a conflict', (tester) async {
      final backend = withTask(overview());
      backend.answers['POST /v1/operations'] = (Object? body) => {
        'results': [
          for (final item
              in ((body! as Body)['operations'] as List).cast<Body>())
            {
              'operationId': item['operationId'],
              'status': 'conflict',
              'fields': ['title'],
            },
        ],
      };
      final app = await openApp(tester, backend: backend);
      final store = app.container.read(taskStoreProvider);
      final task = app.container.read(tasksProvider).value!.single;
      await store.updateTask(task, {'title': 'My title'});
      await settle(tester, 3);
      await tapText(tester, '1 change needs your decision.');
      expect(find.text('This phone: My title'), findsOneWidget);
      expect(find.text('Server: Build the login page'), findsOneWidget);
      await tapText(tester, 'Use the server version');
      expect(find.text('Nothing to decide'), findsOneWidget);
    });
  });

  for (final path in [
    '/today',
    '/tasks',
    '/calendar',
    '/insights',
    '/new-task',
    '/task/$taskId',
    '/task/$taskId/edit',
    '/task/$taskId/criteria',
    '/task/$taskId/evidence',
    '/report/a1',
    '/history',
    '/notifications',
    '/settings',
    '/profile',
    '/labels',
    '/changes',
    '/github',
    '/privacy',
    '/server',
  ]) {
    testWidgets('$path fits large text and opens without a connection', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final backend = withTask(
        overview(
          criteria: version([criterion()]),
          evidence: [evidenceItem()],
          attempts: [attempt()],
        ),
      );
      backend.answers.addAll({
        'GET /v1/attempts/a1': report(),
        'GET /v1/attempts': {
          'attempts': [
            attempt(more: {'taskTitle': 'Build the login page'}),
          ],
        },
        'GET /v1/analytics': analytics(),
      });
      final app = await openApp(tester, path: path, backend: backend);
      // Seven days side by side need a little more width for touch
      await settle(tester, 1);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      tester.view.physicalSize = const Size(320, 640);
      await settle(tester, 1);
      // Lists build their rows only when they come into view
      for (var i = 0; i < 12; i++) {
        expect(tester.takeException(), isNull);
        await tester.drag(
          find.byType(Scrollable).hitTestable().first,
          const Offset(0, -400),
        );
        await settle(tester, 1);
      }
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      if (path != '/calendar') {
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      }

      backend.online = false;
      app.container.read(routerProvider).go('/privacy');
      await settle(tester, 1);
      app.container.read(routerProvider).go(path);
      await settle(tester, 1);
      expect(tester.takeException(), isNull);
      expect(app.container.read(sessionProvider).value, isNotNull);
      semantics.dispose();
    });
  }
}

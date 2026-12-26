import 'package:build_proof/app/router.dart';
import 'package:build_proof/core/data/sync_controller.dart';
import 'package:build_proof/core/data/task_store.dart';
import 'package:build_proof/core/design/app_theme.dart';
import 'package:build_proof/core/design/components.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../fake_backend.dart';
import 'flows_test.dart' show withTask;

const stepId = 'b0000000-0000-4000-8000-000000000021';

Widget themed(Widget child, {ThemeData? theme}) => MaterialApp(
  theme: theme ?? AppTheme.light,
  home: Scaffold(body: child),
);

// Saving returns a moment after it is stored, as on a phone where the
// database runs apart from the screen and the lists rebuild first
class SlowStore extends TaskStore {
  SlowStore(super.db);

  @override
  Future<void> setStatus(String taskId, String status) async {
    await super.setStatus(taskId, status);
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

final slowStore = taskStoreProvider.overrideWith((ref) {
  final database = ref.watch(openDatabaseProvider)(ref.watch(userIdProvider)!);
  ref.onDispose(database.close);
  return SlowStore(database);
});

Color? resolve(Color? color, Set<WidgetState> states) =>
    color is WidgetStateColor ? color.resolve(states) : color;

void main() {
  group('section titles', () {
    testWidgets('keep their link at the right edge', (tester) async {
      await tester.pumpWidget(
        themed(SectionTitle('Today', action: 'All tasks', onAction: () {})),
      );
      final row = tester.getRect(find.byType(SectionTitle));
      final link = tester.getRect(find.byType(TextButton));
      expect(row.right - link.right, lessThan(1));
      final title = tester.getRect(find.text('Today'));
      expect(title.left, row.left);
    });

    testWidgets('keep a note at the right edge and wrap it at 2x text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.pumpWidget(
        themed(const SectionTitle('Evidence', note: '6 items waiting')),
      );
      expect(tester.takeException(), isNull);
      final row = tester.getRect(find.byType(SectionTitle));
      final note = tester.getRect(find.text('6 items waiting'));
      expect(row.right - note.right, lessThan(1));
      expect(note.width, lessThanOrEqualTo(row.width * 0.45 + 1));
    });
  });

  group('colours', () {
    for (final (name, theme) in [
      ('light', AppTheme.light),
      ('dark', AppTheme.dark),
    ]) {
      test('$name: a selected chip label differs from its fill', () {
        final chips = theme.chipTheme;
        final selected = resolve(chips.labelStyle!.color, {
          WidgetState.selected,
        });
        expect(selected, isNot(chips.selectedColor));
        expect(selected, theme.colorScheme.surface);
        final plain = resolve(chips.labelStyle!.color, {});
        expect(plain, theme.colorScheme.onSurface);
      });

      test('$name: an off switch shows its knob and outline', () {
        final switches = theme.switchTheme;
        final knob = switches.thumbColor!.resolve({});
        final track = switches.trackColor!.resolve({});
        final outline = switches.trackOutlineColor!.resolve({});
        expect(knob, isNot(track));
        expect(knob, theme.colorScheme.outline);
        expect(outline, theme.colorScheme.outline);
      });

      test('$name: the chosen segment is ink on paper', () {
        final style = theme.segmentedButtonTheme.style!;
        final selected = {WidgetState.selected};
        expect(
          style.backgroundColor!.resolve(selected),
          theme.colorScheme.onSurface,
        );
        expect(
          style.foregroundColor!.resolve(selected),
          theme.colorScheme.surface,
        );
      });
    }

    testWidgets('dark evidence chips in the editor stay readable', (
      tester,
    ) async {
      await tester.pumpWidget(
        themed(
          FilterChip(
            label: const Text('Screenshot'),
            selected: true,
            onSelected: (_) {},
          ),
          theme: AppTheme.dark,
        ),
      );
      final label = tester.widget<RichText>(
        find.descendant(
          of: find.byType(FilterChip),
          matching: find.byType(RichText),
        ),
      );
      expect(label.text.style?.color, AppTheme.dark.colorScheme.surface);
    });
  });

  group('new task sheet', () {
    testWidgets('keeps Create task above the keyboard', (tester) async {
      await openApp(tester, path: '/new-task');
      final ratio = tester.view.devicePixelRatio;
      final screen = tester.view.physicalSize / ratio;
      // A keyboard covering 40% of the screen
      final keyboard = screen.height * 0.4;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard * ratio);
      addTearDown(tester.view.resetViewInsets);
      await settle(tester, 1);
      final button = tester.getRect(find.text('Create task'));
      expect(button.bottom, lessThanOrEqualTo(screen.height - keyboard));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a chip or a menu closes the keyboard', (tester) async {
      await openApp(tester, path: '/new-task');
      bool typing() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<EditableText>() !=
          null;
      expect(typing(), isTrue);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Tomorrow'));
      await settle(tester, 1);
      expect(typing(), isFalse);
      await tester.tap(find.byType(TextFormField).first);
      await settle(tester, 1);
      expect(typing(), isTrue);
      await tester.tap(find.text('More options'));
      await settle(tester, 1);
      expect(typing(), isFalse);
      final repeat = find.text('Repeat');
      await tester.ensureVisible(repeat);
      await settle(tester, 1);
      await tester.tap(repeat);
      await settle(tester, 1);
      await tester.tap(find.text('Every day').last);
      await settle(tester, 1);
      expect(typing(), isFalse);
    });
  });

  group('task page', () {
    testWidgets('names proof switching plainly', (tester) async {
      await openApp(
        tester,
        path: '/task/$taskId',
        backend: withTask(overview(criteria: version([criterion()]))),
      );
      await tester.tap(find.byTooltip('More actions'));
      await settle(tester, 1);
      expect(find.text('Stop requiring proof'), findsOneWidget);
      expect(find.text('Finish without proof'), findsNothing);
      await tapText(tester, 'Stop requiring proof');
      expect(find.text('Stop requiring proof?'), findsOneWidget);
    });

    testWidgets('steps under their own parent leave out Part of', (
      tester,
    ) async {
      final backend = FakeBackend({
        'GET /v1/changes': changes([
          serverTask(title: 'Clean house', more: {'requiresProof': false}),
          serverTask(
            id: stepId,
            title: 'Kitchen',
            more: {'parentTaskId': taskId, 'requiresProof': false},
          ),
        ]),
      });
      await openApp(tester, path: '/task/$taskId', backend: backend);
      expect(find.text('Kitchen'), findsOneWidget);
      expect(find.text('Part of Clean house'), findsNothing);
    });

    testWidgets('proof buttons sit side by side at a slightly larger text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.8;
      tester.platformDispatcher.textScaleFactorTestValue = 1.1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await openApp(
        tester,
        path: '/task/$taskId',
        backend: withTask(
          overview(
            criteria: version([criterion()]),
            evidence: [evidenceItem()],
          ),
        ),
      );
      final verify = find.text('Verify 1 item');
      await tester.ensureVisible(verify);
      await settle(tester, 1);
      final add = find.text('Add evidence');
      expect(
        (tester.getCenter(verify).dy - tester.getCenter(add).dy).abs(),
        lessThan(2),
      );
    });

    testWidgets('a done message closes by itself and with the row Undo', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final backend = FakeBackend({
        'GET /v1/changes': changes([
          serverTask(title: 'Water plants', more: {'requiresProof': false}),
        ]),
      });
      await openApp(tester, backend: backend);
      backend.online = false;
      await tester.tap(find.bySemanticsLabel('Mark Water plants done'));
      await settle(tester, 1);
      expect(find.text('Water plants is done.'), findsOneWidget);
      await settle(tester, 6);
      expect(find.text('Water plants is done.'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Undo'));
      await settle(tester, 1);
      await tester.tap(find.bySemanticsLabel('Mark Water plants done'));
      await settle(tester, 1);
      expect(find.text('Water plants is done.'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Undo').first);
      await settle(tester, 1);
      expect(find.text('Water plants is done.'), findsNothing);
      semantics.dispose();
    });

    testWidgets('a done message shows when the ticked row is replaced', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      String inDays(int days) =>
          DateTime.now().add(Duration(days: days)).toUtc().toIso8601String();
      final backend = FakeBackend({
        'GET /v1/changes': changes([
          serverTask(
            id: 'b0000000-0000-4000-8000-000000000031',
            title: 'Call tutor',
            more: {'requiresProof': false, 'dueAt': inDays(-2)},
          ),
          serverTask(
            id: 'b0000000-0000-4000-8000-000000000032',
            title: 'Pay rent',
            more: {'requiresProof': false, 'dueAt': inDays(3)},
          ),
          serverTask(
            id: 'b0000000-0000-4000-8000-000000000033',
            title: 'Weekly review',
            more: {'requiresProof': false, 'dueAt': inDays(4)},
          ),
        ]),
      });
      await openApp(tester, backend: backend, more: [slowStore]);
      backend.online = false;
      // Ticked, the task moves from Up next to Today and its row is rebuilt
      // before the save returns
      await tester.tap(find.bySemanticsLabel('Mark Pay rent done'));
      await settle(tester, 1);
      expect(find.text('Pay rent is done.'), findsOneWidget);
      semantics.dispose();
    });
  });

  group('rows and pages', () {
    testWidgets('a criterion and its Advanced toggle share a line', (
      tester,
    ) async {
      await openApp(
        tester,
        path: '/task/$taskId/criteria',
        backend: withTask(overview(criteria: version([criterion()]))),
      );
      final point = tester.getRect(find.text('The form has an email field'));
      final toggle = tester.getRect(find.text('Advanced'));
      expect(toggle.top, lessThan(point.bottom));
      expect(toggle.left, greaterThan(point.left));
    });

    testWidgets('upcoming and overdue dates share one typeface', (
      tester,
    ) async {
      String at(int days) => DateTime.now()
          .add(Duration(days: days, minutes: 30))
          .toUtc()
          .toIso8601String();
      final app = await openApp(
        tester,
        backend: FakeBackend({
          'GET /v1/changes': changes([
            serverTask(
              title: 'Late',
              more: {'requiresProof': false, 'dueAt': at(-2)},
            ),
            serverTask(
              id: stepId,
              title: 'Soon',
              more: {'requiresProof': false, 'dueAt': at(3)},
            ),
          ]),
        }),
      );
      app.container.read(routerProvider).go('/tasks');
      await settle(tester);
      String? family(Finder finder) =>
          tester.widget<Text>(finder).style?.fontFamily;
      final late = family(find.textContaining('Overdue since'));
      final soon = find.descendant(
        of: find.ancestor(of: find.text('Soon'), matching: find.byType(Column)),
        matching: find.textContaining(':'),
      );
      expect(late, isNotNull);
      expect(family(soon.first), late);
    });

    testWidgets('insights explain an empty chart instead of a blank box', (
      tester,
    ) async {
      final empty = analytics();
      empty['days'] = [
        for (var i = 1; i <= 30; i++)
          {'date': '2026-11-${'$i'.padLeft(2, '0')}', 'completed': 0},
      ];
      await openApp(
        tester,
        path: '/insights',
        backend: FakeBackend({'GET /v1/analytics': empty}),
      );
      expect(
        find.textContaining('Nothing proven in the last 30 days'),
        findsOneWidget,
      );
      expect(find.textContaining('Most in a day'), findsNothing);
      await scrollTo(tester, find.text('Average progress toward proof'));
      expect(find.text('Average progress toward proof'), findsOneWidget);
    });
  });
}

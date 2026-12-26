import 'package:build_proof/app/app.dart';
import 'package:build_proof/app/router.dart';
import 'package:build_proof/core/providers.dart';
import 'package:build_proof/features/server_status/server_status.dart';
import 'package:build_proof/features/server_status/server_status_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../app_helpers.dart';
import '../helpers.dart';

void main() {
  late ProviderContainer container;

  Future<void> open(
    WidgetTester tester,
    ScriptedServer server, {
    int build = 1,
    Map<String, Object> saved = const {},
    Future<bool> Function()? network,
  }) async {
    container = await createContainer(
      server,
      build: build,
      saved: saved,
      network: network,
    );
    addTearDown(container.dispose);
    container.read(routerProvider).go('/server');
    await tester.pumpWidget(appWith(container));
  }

  // Lets the test clock run second by second, as on a real phone
  Future<void> wait(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  // Follows the order in which Android reports these states
  Future<void> changeLifecycle(
    WidgetTester tester, {
    required bool hidden,
  }) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      if (hidden) AppLifecycleState.paused else AppLifecycleState.inactive,
      if (!hidden) AppLifecycleState.resumed,
    ].skip(hidden ? 0 : 1)) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
  }

  testWidgets('shows ready with version details', (tester) async {
    await open(tester, ScriptedServer([ready]));
    expect(find.text('Connecting'), findsOneWidget);
    await wait(tester, 1);
    expect(find.text('Ready'), findsOneWidget);
    expect(find.text('1.0.0 (1)'), findsOneWidget);
    expect(find.text('0.1.0'), findsOneWidget);
  });

  testWidgets('explains a cold start, then continues by itself', (
    tester,
  ) async {
    final server = ScriptedServer([refused]);
    await open(tester, server);
    await wait(tester, 2);
    expect(find.text('Connecting'), findsOneWidget);
    await wait(tester, 10);
    expect(find.text('Waking the server'), findsOneWidget);
    expect(find.text('12 s'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
      isFalse,
    );

    server.replies = [ready];
    await wait(tester, 9);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('stops after 90 seconds and recovers on retry', (tester) async {
    final server = ScriptedServer([hanging]);
    await open(tester, server);
    await wait(tester, 89);
    expect(find.text('Waking the server'), findsOneWidget);
    await wait(tester, 2);
    expect(find.text('No answer'), findsOneWidget);

    server.replies = [ready];
    await tester.tap(find.text('Try again'));
    await wait(tester, 1);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('reconnects by itself after giving up', (tester) async {
    final server = ScriptedServer([refused]);
    await open(tester, server);
    await wait(tester, 91);
    expect(find.text('No answer'), findsOneWidget);

    final requests = server.requests;
    await wait(tester, 120);
    expect(find.text('No answer'), findsOneWidget);
    expect(server.requests - requests, inInclusiveRange(3, 6));

    server.replies = [ready];
    await wait(tester, 60);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('reconnects when the internet returns', (tester) async {
    final server = ScriptedServer([offline]);
    await open(tester, server);
    await wait(tester, 3);
    expect(find.text('You are offline'), findsOneWidget);
    server.replies = [ready];
    await wait(tester, 6);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('waits for a cold start when the internet returns', (
    tester,
  ) async {
    final server = ScriptedServer([offline]);
    await open(tester, server);
    await wait(tester, 3);
    server.replies = [refused];
    await wait(tester, 10);
    expect(find.text('Waking the server'), findsOneWidget);
    server.replies = [ready];
    await wait(tester, 9);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('recovers by itself from a database outage', (tester) async {
    final server = ScriptedServer([degraded]);
    await open(tester, server);
    await wait(tester, 3);
    expect(find.text('Service unavailable'), findsOneWidget);
    server.replies = [ready];
    await wait(tester, 11);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('sends nothing while ready or in the background', (tester) async {
    final server = ScriptedServer([ready]);
    await open(tester, server);
    await wait(tester, 300);
    expect(server.requests, 1);

    server.replies = [offline];
    await changeLifecycle(tester, hidden: true);
    await changeLifecycle(tester, hidden: false);
    await wait(tester, 1);
    expect(find.text('You are offline'), findsOneWidget);

    await changeLifecycle(tester, hidden: true);
    final requests = server.requests;
    await wait(tester, 300);
    expect(server.requests, requests);

    server.replies = [ready];
    await changeLifecycle(tester, hidden: false);
    await wait(tester, 1);
    expect(find.text('Ready'), findsOneWidget);
  });

  for (final (name, held) in [('refuses', refused), ('holds', hanging)]) {
    testWidgets('does not keep an old ready when the server $name', (
      tester,
    ) async {
      final server = ScriptedServer([ready]);
      await open(tester, server);
      await wait(tester, 1);
      server.replies = [held];
      await changeLifecycle(tester, hidden: true);
      await changeLifecycle(tester, hidden: false);
      await wait(tester, 2);
      expect(find.text('Ready'), findsNothing);
      expect(find.text('Connecting'), findsOneWidget);
      await wait(tester, 2);
      expect(find.text('Waking the server'), findsOneWidget);
      await wait(tester, 90);
      expect(find.text('No answer'), findsOneWidget);
    });
  }

  testWidgets('returning to a working server does not flicker', (tester) async {
    final server = ScriptedServer([ready]);
    await open(tester, server);
    await wait(tester, 1);
    await changeLifecycle(tester, hidden: true);
    await changeLifecycle(tester, hidden: false);
    expect(find.text('Ready'), findsOneWidget);
    await wait(tester, 1);
    expect(find.text('Ready'), findsOneWidget);
    expect(server.requests, 2);
  });

  testWidgets('stops checking when hidden and starts again when shown', (
    tester,
  ) async {
    final server = ScriptedServer([refused]);
    await open(tester, server);
    await wait(tester, 5);
    expect(find.text('Waking the server'), findsOneWidget);

    await changeLifecycle(tester, hidden: true);
    final requests = server.requests;
    await wait(tester, 300);
    expect(server.requests, requests);

    server.replies = [ready];
    await changeLifecycle(tester, hidden: false);
    await wait(tester, 1);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('cancels the open request when hidden', (tester) async {
    final server = ScriptedServer([hanging]);
    await open(tester, server);
    await wait(tester, 1);
    expect(server.cancelled, 0);
    await changeLifecycle(tester, hidden: true);
    expect(server.cancelled, 1);
    await wait(tester, 100);
    expect(server.requests, 1);
    await changeLifecycle(tester, hidden: false);
    await wait(tester, 1);
    expect(server.requests, 2);
  });

  // The test framework fails when a timer outlives the app
  testWidgets('leaves nothing running when closed while waking', (
    tester,
  ) async {
    await open(tester, ScriptedServer([refused]));
    await wait(tester, 10);
    expect(find.text('Waking the server'), findsOneWidget);
  });

  testWidgets('quick switching leaves only one running check', (tester) async {
    final server = ScriptedServer([refused]);
    await open(tester, server);
    await wait(tester, 95);
    for (var i = 0; i < 5; i++) {
      await changeLifecycle(tester, hidden: true);
      await changeLifecycle(tester, hidden: false);
    }
    await wait(tester, 1);
    final requests = server.requests;
    await wait(tester, 120);
    expect(server.requests - requests, inInclusiveRange(2, 7));
  });

  testWidgets('explains an insecure connection and recovers', (tester) async {
    final server = ScriptedServer([insecure]);
    await open(tester, server);
    await wait(tester, 2);
    expect(find.text('Connection not secure'), findsOneWidget);
    expect(server.requests, 1);
    server.replies = [ready];
    await wait(tester, 11);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('checks again a minute after being rate limited', (tester) async {
    final server = ScriptedServer([replyJson(429, {})]);
    await open(tester, server);
    await wait(tester, 1);
    server.replies = [ready];
    await wait(tester, 55);
    expect(find.text('Too many checks'), findsOneWidget);
    await wait(tester, 6);
    expect(find.text('Ready'), findsOneWidget);
  });

  // A local address over USB stays reachable in airplane mode, and without
  // the cable it is refused like a stopped server
  testWidgets('a refused local server without a network means offline', (
    tester,
  ) async {
    var network = false;
    final server = ScriptedServer([refused]);
    await open(tester, server, network: () async => network);
    await wait(tester, 3);
    expect(find.text('You are offline'), findsOneWidget);
    expect(find.text('Waking the server'), findsNothing);

    network = true;
    server.replies = [ready];
    await wait(tester, 6);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('a working connection stays ready without a network', (
    tester,
  ) async {
    await open(tester, ScriptedServer([ready]), network: () async => false);
    await wait(tester, 2);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('a stopped server with a network still means waking', (
    tester,
  ) async {
    await open(tester, ScriptedServer([refused]), network: () async => true);
    await wait(tester, 4);
    expect(find.text('Waking the server'), findsOneWidget);
    await wait(tester, 88);
    expect(find.text('No answer'), findsOneWidget);
  });

  testWidgets('says when the phone is offline', (tester) async {
    await open(tester, ScriptedServer([offline]));
    await wait(tester, 3);
    expect(find.text('You are offline'), findsOneWidget);
  });

  testWidgets('says when the server cannot reach its data', (tester) async {
    final server = ScriptedServer([degraded]);
    await open(tester, server);
    await wait(tester, 3);
    expect(find.text('Service unavailable'), findsOneWidget);
    expect(server.requests, 2);
  });

  testWidgets('keeps waiting when a proxy answers for a sleeping server', (
    tester,
  ) async {
    await open(
      tester,
      ScriptedServer([
        replyJson(502, {}),
        replyJson(503, {}),
        replyJson(503, {}),
        ready,
      ]),
    );
    await wait(tester, 4);
    expect(find.text('Waking the server'), findsOneWidget);
    await wait(tester, 6);
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets('does not repeat requests after being rate limited', (
    tester,
  ) async {
    final server = ScriptedServer([replyJson(429, {})]);
    await open(tester, server);
    await wait(tester, 10);
    expect(find.text('Too many checks'), findsOneWidget);
    expect(server.requests, 1);
  });

  testWidgets('asks for an update when the app is too old', (tester) async {
    final server = ScriptedServer([
      replyJson(200, {'version': '2.0.0', 'minimumAppBuild': 5}),
      replyJson(200, {
        'release': {'url': 'https://github.com/someone/app/releases/tag/v2'},
      }),
    ]);
    await open(tester, server, build: 4);
    await wait(tester, 1);
    expect(find.text('Update needed'), findsOneWidget);
    await wait(tester, 1);
    final link = find.widgetWithText(TextButton, 'Download the latest version');
    expect(tester.widget<TextButton>(link).enabled, isTrue);
  });

  testWidgets('handles an unexpected answer', (tester) async {
    await open(tester, ScriptedServer([replyJson(200, {})]));
    await wait(tester, 1);
    expect(find.text('Service unavailable'), findsOneWidget);
  });

  testWidgets('a newer check replaces the running one', (tester) async {
    final server = ScriptedServer([hanging, ready]);
    await open(tester, server);
    await wait(tester, 5);
    container.read(serverStatusProvider.notifier).connect().ignore();
    await wait(tester, 1);
    expect(container.read(serverStatusProvider), isA<Ready>());
    await wait(tester, 100);
    expect(container.read(serverStatusProvider), isA<Ready>());
  });

  testWidgets('remembers the chosen theme', (tester) async {
    await open(tester, ScriptedServer([ready]), saved: {'theme_mode': 'light'});
    await wait(tester, 1);
    Brightness brightness() =>
        Theme.of(tester.element(find.text('Ready'))).brightness;
    expect(brightness(), Brightness.light);
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);
    expect(container.read(preferencesProvider).getString('theme_mode'), 'dark');
  });

  testWidgets('unknown links open the start screen', (tester) async {
    await open(tester, ScriptedServer([ready]));
    await wait(tester, 1);
    GoRouter.of(tester.element(find.text('Ready'))).go('/missing');
    await tester.pumpAndSettle();
    expect(find.text('Create account'), findsOneWidget);
  });

  testWidgets('fits small phones with very large text', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 480)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await open(tester, ScriptedServer([refused]));
    await wait(tester, 5);
    expect(tester.takeException(), isNull);
    await wait(tester, 90);
    await tester.scrollUntilVisible(
      find.text('Try again'),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a build without a server address explains itself', (
    tester,
  ) async {
    await tester.pumpWidget(
      const InvalidBuildApp(reason: 'This build has no server address.'),
    );
    expect(find.text('This build cannot run'), findsOneWidget);
  });
}

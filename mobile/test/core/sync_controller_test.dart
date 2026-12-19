import 'package:build_proof/core/data/local_database.dart';
import 'package:build_proof/core/data/sync_controller.dart';
import 'package:build_proof/core/network/api_client.dart';
import 'package:build_proof/core/session/auth_client.dart';
import 'package:build_proof/core/session/session.dart';
import 'package:build_proof/core/session/session_controller.dart';
import 'package:build_proof/core/session/session_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers.dart';

class FixedStore implements SessionStore {
  @override
  Future<Session?> read() async => _session('first');
  @override
  Future<void> write(Session session) async {}
  @override
  Future<void> clear() async {}
}

Session _session(String userId) => Session(
  userId: userId,
  email: '$userId@example.com',
  accessToken: 'access',
  refreshToken: 'refresh-$userId',
  expiresAt: DateTime.now().add(const Duration(hours: 1)),
);

final _nothingNew = replyJson(200, {
  'reset': false,
  'cursor': 0,
  'more': false,
  'tasks': <Object>[],
  'categories': <Object>[],
  'tags': <Object>[],
  'deleted': <Object>[],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> opened;
  late ScriptedServer server;
  late ProviderContainer container;

  Future<void> start(List<Reply> replies) async {
    opened = [];
    server = ScriptedServer(replies);
    final auth = ScriptedServer([
      replyJson(200, {
        'access_token': 'access',
        'refresh_token': 'refresh-second',
        'expires_in': 3600,
        'user': {'id': 'second', 'email': 'second@example.com'},
      }),
    ]);
    container = await createContainer(
      server,
      sessions: FixedStore(),
      more: [
        authClientProvider.overrideWithValue(
          AuthClient(
            ApiClient(Uri.parse('https://auth.example.com'), adapter: auth),
          ),
        ),
        openDatabaseProvider.overrideWithValue((userId) {
          opened.add(userId);
          return LocalDatabase(NativeDatabase.memory());
        }),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionProvider.future);
    container.listen(syncProvider, (_, _) {});
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue);
  }

  bool synced() => container.read(syncProvider).lastSync != null;

  test('starts by itself and runs again after a change', () async {
    await start([_nothingNew]);
    await until(synced);
    final before = server.requests;
    await container.read(taskStoreProvider).createTag('home');
    await until(() => server.requests > before);
  });

  test('reports a lost connection and recovers', () async {
    await start([offline, _nothingNew]);
    await until(() => container.read(syncProvider).problem != null);
    expect(container.read(syncProvider).problem, ApiFailureKind.noInternet);
    await container.read(syncProvider.notifier).sync();
    expect(container.read(syncProvider).problem, isNull);
    expect(synced(), isTrue);
  });

  test('an answer that makes no sense is a problem, not a crash', () async {
    await start([
      replyJson(200, {'unexpected': true}),
    ]);
    await until(() => container.read(syncProvider).problem != null);
    expect(container.read(syncProvider).problem, ApiFailureKind.serverError);
  });

  test('each account has its own database', () async {
    await start([_nothingNew]);
    await until(synced);
    await container.read(taskStoreProvider).createTag('private');
    final sessions = container.read(sessionProvider.notifier);
    await sessions.signOut();
    await sessions.signIn('second@example.com', 'secret');
    final tags = await container.read(taskStoreProvider).watchTags().first;
    expect(opened, ['first', 'second']);
    expect(tags, isEmpty);
  });
}

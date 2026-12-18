import 'package:build_proof/core/config/app_config.dart';
import 'package:build_proof/core/network/api_client.dart';
import 'package:build_proof/core/session/auth_client.dart';
import 'package:build_proof/core/session/session.dart';
import 'package:build_proof/core/session/session_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers.dart';

Reply tokens(String name) => replyJson(200, {
  'access_token': 'access-$name',
  'refresh_token': 'refresh-$name',
  'expires_in': 3600,
  'user': {'id': 'user', 'email': 'a@example.com'},
});

Reply authError(int status, String code) =>
    replyJson(status, {'error_code': code, 'msg': 'no'});

Session session({Duration lifetime = const Duration(hours: 1)}) => Session(
  userId: 'user',
  email: 'a@example.com',
  accessToken: 'access-old',
  refreshToken: 'refresh-old',
  expiresAt: DateTime.now().add(lifetime),
);

void main() {
  late MemoryStore store;
  late ScriptedServer auth;
  late ScriptedServer api;

  Future<ProviderContainer> start({
    Session? saved,
    List<Reply>? authReplies,
    List<Reply>? apiReplies,
  }) async {
    store = MemoryStore(saved?.encode());
    auth = ScriptedServer(authReplies ?? [tokens('new')]);
    api = ScriptedServer(
      apiReplies ??
          [
            replyJson(200, {'ok': true}),
          ],
    );
    final container = await createContainer(
      api,
      sessions: store,
      more: [
        authClientProvider.overrideWithValue(
          AuthClient(
            ApiClient(Uri.parse('https://auth.example.com'), adapter: auth),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionProvider.future);
    return container;
  }

  test('signing in saves the session', () async {
    final container = await start();
    await container.read(sessionProvider.notifier).signIn('a@b.c', 'secret');
    expect(container.read(sessionProvider).value?.accessToken, 'access-new');
    expect((await store.read())?.refreshToken, 'refresh-new');
  });

  test('wrong details leave the app signed out', () async {
    final container = await start(
      authReplies: [authError(400, 'invalid_credentials')],
    );
    await expectLater(
      container.read(sessionProvider.notifier).signIn('a@b.c', 'wrong'),
      throwsA(
        isA<ApiFailure>().having((f) => f.code, 'code', 'invalid_credentials'),
      ),
    );
    expect(container.read(sessionProvider).value, isNull);
  });

  test(
    'a password reset sets the new password with the code session',
    () async {
      final container = await start(
        authReplies: [
          tokens('recovery'),
          replyJson(200, {'id': 'user', 'email': 'a@example.com'}),
        ],
      );
      final recovery = await container
          .read(authClientProvider)
          .confirmReset('a@example.com', '123456');
      expect(auth.seen.first.path, '/auth/v1/verify');
      expect(auth.seen.first.data, {
        'type': 'recovery',
        'email': 'a@example.com',
        'token': '123456',
      });

      await container
          .read(sessionProvider.notifier)
          .resetPassword(recovery, 'new-password');
      final change = auth.seen.last;
      expect(change.method, 'PUT');
      expect(change.path, '/auth/v1/user');
      expect(change.headers['authorization'], 'Bearer access-recovery');
      expect(change.data, {'password': 'new-password'});
      expect(
        container.read(sessionProvider).value?.accessToken,
        'access-recovery',
      );
    },
  );

  test('a refused password reset leaves the app signed out', () async {
    final container = await start(
      authReplies: [tokens('recovery'), authError(401, 'bad_jwt')],
    );
    final recovery = await container
        .read(authClientProvider)
        .confirmReset('a@example.com', '123456');
    await expectLater(
      container
          .read(sessionProvider.notifier)
          .resetPassword(recovery, 'new-password'),
      throwsA(isA<ApiFailure>()),
    );
    expect(container.read(sessionProvider).value, isNull);
    expect(await store.read(), isNull);
  });

  test('parallel requests share one refresh', () async {
    final container = await start(saved: session(lifetime: Duration.zero));
    final account = container.read(accountApiProvider);
    await Future.wait([for (var i = 0; i < 5; i++) account.send('GET', '/me')]);
    expect(auth.requests, 1);
    expect(api.requests, 5);
  });

  test('being offline keeps the session', () async {
    final saved = session(lifetime: Duration.zero);
    for (final reply in [offline, refused, authError(500, 'unexpected')]) {
      final container = await start(saved: saved, authReplies: [reply]);
      await expectLater(
        container.read(accountApiProvider).send('GET', '/me'),
        throwsA(isA<ApiFailure>()),
      );
      expect(container.read(sessionProvider).value, isNotNull);
      expect(store.value, isNotNull);
    }
  });

  test('a session that ended on the server signs out', () async {
    final container = await start(
      saved: session(lifetime: Duration.zero),
      authReplies: [authError(400, 'refresh_token_not_found')],
    );
    await expectLater(
      container.read(accountApiProvider).send('GET', '/me'),
      throwsA(isA<ApiFailure>()),
    );
    expect(container.read(sessionProvider).value, isNull);
    expect(store.value, isNull);
  });

  test('a refused token is renewed and the request repeated once', () async {
    final refusal = replyJson(401, {
      'error': {'code': 'session_invalid', 'message': 'no'},
    });
    var container = await start(
      saved: session(),
      apiReplies: [
        refusal,
        replyJson(200, {'ok': true}),
      ],
    );
    final result = await container.read(accountApiProvider).send('GET', '/me');
    expect(result, {'ok': true});

    container = await start(saved: session(), apiReplies: [refusal]);
    await expectLater(
      container.read(accountApiProvider).send('GET', '/me'),
      throwsA(isA<ApiFailure>()),
    );
    expect(api.requests, 2);
  });

  test('signing out works offline', () async {
    final container = await start(saved: session(), authReplies: [offline]);
    await container.read(sessionProvider.notifier).signOut();
    expect(container.read(sessionProvider).value, isNull);
    expect(store.value, isNull);
  });

  test('a build with a server key is refused', () {
    AppConfig parse(String key) => AppConfig.parse(
      api: 'https://api.example.com',
      auth: 'https://auth.example.com',
      authKey: key,
      release: true,
    );
    expect(parse('sb_publishable_abc').authPublicKey, 'sb_publishable_abc');
    // Payloads: {"role":"anon"} and {"role":"service_role"}
    expect(parse('a.eyJyb2xlIjoiYW5vbiJ9.c').authPublicKey, isNotEmpty);
    for (final key in [
      '',
      'sb_secret_abc',
      'a.eyJyb2xlIjoic2VydmljZV9yb2xlIn0.c',
    ]) {
      expect(() => parse(key), throwsA(isA<ConfigException>()), reason: key);
    }
  });
}

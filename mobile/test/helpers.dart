import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:build_proof/core/config/app_config.dart';
import 'package:build_proof/core/network/api_client.dart';
import 'package:build_proof/core/providers.dart';
import 'package:build_proof/core/session/session.dart';
import 'package:build_proof/core/session/session_controller.dart';
import 'package:build_proof/core/session/session_store.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';

class MemoryStore implements SessionStore {
  MemoryStore([this.value]);

  String? value;

  @override
  Future<Session?> read() async =>
      value == null ? null : Session.decode(value!);
  @override
  Future<void> write(Session session) async => value = session.encode();
  @override
  Future<void> clear() async => value = null;
}

typedef Reply = Future<ResponseBody> Function();

Reply replyJson(int status, Map<String, dynamic> body) =>
    () async => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        'content-type': ['application/json'],
      },
    );

final Reply ready = replyJson(200, {
  'status': 'ready',
  'checks': {'database': 'ok'},
  'version': '0.1.0',
  'minimumAppBuild': 1,
});
final Reply degraded = replyJson(503, {'status': 'degraded'});
Future<ResponseBody> refused() async =>
    throw const SocketException('Connection refused');
Future<ResponseBody> offline() async =>
    throw const SocketException('Failed host lookup: example.com');
Future<ResponseBody> insecure() async =>
    throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
Future<ResponseBody> hanging() => Completer<ResponseBody>().future;

// Answers requests in order and repeats the last reply
class ScriptedServer implements HttpClientAdapter {
  ScriptedServer(this.replies);

  List<Reply> replies;
  int requests = 0;
  int cancelled = 0;
  final seen = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final reply = replies[requests.clamp(0, replies.length - 1)];
    requests++;
    seen.add(options);
    cancelFuture?.then((_) => cancelled++).ignore();
    return reply();
  }

  @override
  void close({bool force = false}) {}
}

Future<ProviderContainer> createContainer(
  ScriptedServer server, {
  int build = 1,
  Map<String, Object> saved = const {},
  SessionStore? sessions,
  List<Override> more = const [],
  Future<bool> Function()? network,
}) async {
  SharedPreferences.setMockInitialValues(saved);
  final preferences = await SharedPreferences.getInstance();
  final config = AppConfig(
    apiBaseUrl: Uri.parse('https://api.example.com'),
    authBaseUrl: Uri.parse('https://auth.example.com'),
    authPublicKey: 'public-key',
  );
  return ProviderContainer(
    overrides: [
      appConfigProvider.overrideWithValue(config),
      preferencesProvider.overrideWithValue(preferences),
      appVersionProvider.overrideWithValue(
        AppVersion(name: '1.0.0', build: build),
      ),
      apiClientProvider.overrideWithValue(
        ApiClient(config.apiBaseUrl, adapter: server, hasNetwork: network),
      ),
      sessionStoreProvider.overrideWithValue(sessions ?? MemoryStore()),
      ...more,
    ],
  );
}

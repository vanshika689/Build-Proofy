import 'dart:io';

import 'package:build_proof/core/network/api_client.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers.dart';

void main() {
  Future<ApiFailureKind> failureOf(ApiClient client) async {
    try {
      await client.getJson('/health/ready');
    } on ApiFailure catch (failure) {
      return failure.kind;
    } finally {
      client.close();
    }
    fail('The request should have failed');
  }

  final address = Uri.parse('https://api.example.com');

  for (final (name, reply, kind) in [
    (
      'a refused certificate',
      () async => throw const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
      ApiFailureKind.insecureConnection,
    ),
    (
      'a TLS failure',
      () async => throw const TlsException('bad record'),
      ApiFailureKind.insecureConnection,
    ),
    (
      'a missing network route',
      () async => throw const SocketException(
        'Connection failed',
        osError: OSError('Network is unreachable', 101),
      ),
      ApiFailureKind.noInternet,
    ),
    ('a failed name lookup', offline, ApiFailureKind.noInternet),
    ('a refused connection', refused, ApiFailureKind.noResponse),
    ('a client error', replyJson(404, {}), ApiFailureKind.rejected),
    ('a rate limit', replyJson(429, {}), ApiFailureKind.rateLimited),
    ('a server error', replyJson(500, {}), ApiFailureKind.serverError),
  ]) {
    test('recognises $name', () async {
      final client = ApiClient(address, adapter: ScriptedServer([reply]));
      expect(await failureOf(client), kind);
    });
  }

  group('without a network', () {
    var asked = 0;
    Future<bool> none() async {
      asked++;
      return false;
    }

    setUp(() => asked = 0);

    test('a refused local connection counts as offline', () async {
      HttpOverrides.global = null;
      // A port that was just closed refuses, as a local address does in airplane mode
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      final address = Uri.parse('http://127.0.0.1:$port');
      expect(
        await failureOf(ApiClient(address, hasNetwork: none)),
        ApiFailureKind.noInternet,
      );
      expect(
        await failureOf(ApiClient(address, hasNetwork: () async => true)),
        ApiFailureKind.noResponse,
      );
    });

    test('answers of the server are never called offline', () async {
      for (final (reply, kind) in [
        (replyJson(500, {}), ApiFailureKind.serverError),
        (replyJson(404, {}), ApiFailureKind.rejected),
        (replyJson(429, {}), ApiFailureKind.rateLimited),
      ]) {
        final client = ApiClient(
          address,
          adapter: ScriptedServer([reply]),
          hasNetwork: none,
        );
        expect(await failureOf(client), kind);
      }
      final ok = ApiClient(
        address,
        adapter: ScriptedServer([
          replyJson(200, {'status': 'ready'}),
        ]),
        hasNetwork: none,
      );
      expect(await ok.getJson('/health/ready'), {'status': 'ready'});
      expect(asked, 0);
    });
  });

  group('over a real connection', () {
    late HttpServer server;

    setUp(() async {
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });
    tearDown(() => server.close(force: true));

    Uri url(String scheme) => Uri.parse('$scheme://127.0.0.1:${server.port}');

    test('gives up when the server holds the request', () async {
      server.listen((request) {});
      final client = ApiClient(
        url('http'),
        responseTimeout: const Duration(milliseconds: 200),
      );
      expect(await failureOf(client), ApiFailureKind.noResponse);
    });

    test('refuses a server without a valid secure connection', () async {
      server.listen((request) => request.response.close());
      expect(
        await failureOf(ApiClient(url('https'))),
        ApiFailureKind.insecureConnection,
      );
    });

    test('does not accept a web page as an answer', () async {
      server.listen((request) {
        request.response
          ..headers.contentType = ContentType.html
          ..write('<html>Sign in to this network</html>')
          ..close();
      });
      expect(
        await failureOf(ApiClient(url('http'))),
        ApiFailureKind.serverError,
      );
    });

    test('stops when it is cancelled', () async {
      server.listen((request) {});
      final client = ApiClient(url('http'));
      final token = CancelToken();
      final request = client.getJson('/health/ready', cancelToken: token);
      token.cancel();
      await expectLater(
        request,
        throwsA(
          isA<ApiFailure>().having(
            (failure) => failure.kind,
            'kind',
            ApiFailureKind.cancelled,
          ),
        ),
      );
      client.close();
    });
  });
}

import 'dart:async';

import 'package:dio/dio.dart' show FormData, ProgressCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_client.dart';
import '../providers.dart';
import 'auth_client.dart';
import 'session.dart';
import 'session_store.dart';

final sessionStoreProvider = Provider<SessionStore>(
  (ref) => const SecureSessionStore(),
);

final authClientProvider = Provider<AuthClient>((ref) {
  final config = ref.watch(appConfigProvider);
  final client = ApiClient(
    config.authBaseUrl,
    headers: {'apikey': config.authPublicKey},
    hasNetwork: ref.watch(networkCheckProvider),
  );
  ref.onDispose(client.close);
  return AuthClient(client);
});

// The signed-in account, or null
final sessionProvider = AsyncNotifierProvider<SessionController, Session?>(
  SessionController.new,
);

class SessionController extends AsyncNotifier<Session?> {
  Future<Session>? _refreshing;

  AuthClient get _auth => ref.read(authClientProvider);
  SessionStore get _store => ref.read(sessionStoreProvider);

  @override
  Future<Session?> build() => ref.watch(sessionStoreProvider).read();

  Future<void> signIn(String email, String password) async =>
      _accept(await _auth.signIn(email, password));

  Future<void> confirmEmail(String email, String code) async =>
      _accept(await _auth.confirmEmail(email, code));

  // The account opens only after the new password is saved
  Future<void> resetPassword(Session recovery, String password) async {
    await _auth.changePassword(recovery.accessToken, password);
    await _accept(recovery);
  }

  // Signs in again, which sensitive actions need
  Future<Session> confirmPassword(String password) async {
    final session = await _auth.signIn(state.value!.email, password);
    await _accept(session);
    return session;
  }

  Future<void> changePassword(String current, String next) async {
    final session = await confirmPassword(current);
    await _auth.changePassword(session.accessToken, next);
  }

  // Signing out works without a connection
  Future<void> signOut() async {
    final session = state.value;
    await _forget();
    if (session == null) return;
    try {
      await _auth.signOut(session.accessToken);
    } on ApiFailure {
      // The session then ends on the server when it expires
    }
  }

  Future<String> accessToken({bool renew = false}) async {
    final session = await future;
    if (session == null) throw const ApiFailure(ApiFailureKind.rejected);
    if (!renew && !session.needsRefresh(DateTime.now())) {
      return session.accessToken;
    }
    // A refresh token works once, so parallel requests share one refresh
    final refreshed = await (_refreshing ??= _refresh(session)
        .whenComplete(() => _refreshing = null));
    return refreshed.accessToken;
  }

  Future<Session> _refresh(Session old) async {
    try {
      final session = await _auth.refresh(old.refreshToken);
      if (state.value?.refreshToken != old.refreshToken) {
        // Signed out or changed account while waiting
        throw const ApiFailure(ApiFailureKind.cancelled);
      }
      await _accept(session);
      return session;
    } on ApiFailure catch (failure) {
      const ended = {
        'refresh_token_not_found',
        'refresh_token_already_used',
        'session_not_found',
        'session_expired',
        'user_not_found',
        'user_banned',
      };
      // Only a definite refusal signs out; being offline does not
      if (ended.contains(failure.code) &&
          state.value?.refreshToken == old.refreshToken) {
        await _forget();
      }
      rethrow;
    }
  }

  Future<void> _accept(Session session) async {
    await _store.write(session);
    state = AsyncData(session);
  }

  Future<void> _forget() async {
    state = const AsyncData(null);
    await _store.clear();
  }
}

final accountApiProvider = Provider<AccountApi>(AccountApi.new);

// Requests in the name of the signed-in user
class AccountApi {
  const AccountApi(this._ref);

  final Ref _ref;

  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    ProgressCallback? onSendProgress,
  }) async {
    final sessions = _ref.read(sessionProvider.notifier);
    Future<Map<String, dynamic>> request(String token) => _ref
        .read(apiClientProvider)
        .send(
          method,
          '/v1$path',
          body: body is FormData Function() ? body() : body,
          query: query,
          accessToken: token,
          onSendProgress: onSendProgress,
        );
    try {
      return await request(await sessions.accessToken());
    } on ApiFailure catch (failure) {
      if (failure.code != 'session_invalid') rethrow;
      // The token ended early, for example because the phone clock is wrong
      return request(await sessions.accessToken(renew: true));
    }
  }
}

// The server addresses phones by token, so the token methods are used
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_client.dart';
import '../session/session_controller.dart';

// Values of the Firebase app, fixed when the app is built. Without them the
// app works normally, and results are shown when it is opened
const _options = FirebaseOptions(
  apiKey: String.fromEnvironment('FIREBASE_API_KEY'),
  appId: String.fromEnvironment('FIREBASE_APP_ID'),
  messagingSenderId: String.fromEnvironment('FIREBASE_SENDER_ID'),
  projectId: String.fromEnvironment('FIREBASE_PROJECT_ID'),
);

abstract interface class PushService {
  bool get available;

  Future<void> start({
    required void Function(String taskId) onOpen,
    required void Function() onMessage,
  });
  Future<void> register();
  Future<void> unregister();
}

final pushServiceProvider = Provider<PushService>(FirebasePush.new);

class FirebasePush implements PushService {
  FirebasePush(this._ref);

  final Ref _ref;
  bool _started = false;

  @override
  bool get available =>
      _options.apiKey.isNotEmpty &&
      _options.appId.isNotEmpty &&
      _options.messagingSenderId.isNotEmpty &&
      _options.projectId.isNotEmpty;

  @override
  Future<void> start({
    required void Function(String taskId) onOpen,
    required void Function() onMessage,
  }) async {
    if (!available || _started) return;
    await Firebase.initializeApp(options: _options);
    _started = true;
    void open(RemoteMessage message) {
      final taskId = message.data['taskId'];
      if (taskId is String) onOpen(taskId);
    }

    FirebaseMessaging.onMessage.listen((_) => onMessage());
    FirebaseMessaging.onMessageOpenedApp.listen(open);
    FirebaseMessaging.instance.onTokenRefresh.listen(
      (token) => unawaited(_send('/devices', token)),
    );
    final first = await FirebaseMessaging.instance.getInitialMessage();
    if (first != null) open(first);
  }

  @override
  Future<void> register() async {
    if (!_started) return;
    await FirebaseMessaging.instance.setAutoInitEnabled(true);
    final token = await FirebaseMessaging.instance.getToken();
    if (token != null) await _send('/devices', token);
  }

  // The next account on this phone must not receive these messages
  @override
  Future<void> unregister() async {
    if (!_started) return;
    final token = await FirebaseMessaging.instance.getToken();
    if (token != null) await _send('/devices/remove', token);
    await FirebaseMessaging.instance.setAutoInitEnabled(false);
    await FirebaseMessaging.instance.deleteToken();
  }

  Future<void> _send(String path, String token) async {
    if (_ref.read(sessionProvider).value == null) return;
    try {
      await _ref
          .read(accountApiProvider)
          .send('POST', path, body: {'token': token});
    } on ApiFailure {
      // Registered again at the next start
    }
  }
}

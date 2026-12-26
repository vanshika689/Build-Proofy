import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/api_client.dart';
import '../../core/network/retry_policy.dart';
import '../../core/providers.dart';
import 'server_status.dart';

final serverStatusProvider =
    NotifierProvider<ServerStatusController, ServerStatus>(
      ServerStatusController.new,
    );

class ServerStatusController extends Notifier<ServerStatus> {
  static const wakingNoticeAfter = Duration(seconds: 3);

  static const _reconnectPolicy = RetryPolicy(
    firstDelay: Duration(seconds: 10),
    longestDelay: Duration(seconds: 60),
  );

  static const _wakingPolicy = RetryPolicy();

  final _random = Random();
  Timer? _clock;
  Timer? _next;
  CancelToken? _request;
  int _run = 0;
  int _reconnects = 0;
  bool _hidden = false;

  @override
  ServerStatus build() {
    final lifecycle = AppLifecycleListener(onHide: _pause, onShow: _resume);
    ref.onDispose(() {
      _stop();
      lifecycle.dispose();
    });
    Future.microtask(() {
      if (ref.mounted && !_hidden) unawaited(connect());
    });
    return const Connecting();
  }

  // Each call replaces any check that is still running
  Future<void> connect() {
    state = const Connecting();
    return _waitForServer(firstAttempt: 0);
  }

  Future<void> _waitForServer({required int firstAttempt}) {
    final run = _stop();
    var elapsed = Duration.zero;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      elapsed += const Duration(seconds: 1);
      if (elapsed >= _wakingPolicy.totalTime) {
        _finish(const Disconnected(ConnectionProblem.noResponse));
      } else if (elapsed >= wakingNoticeAfter) {
        state = Waking(elapsed);
      } else if (state is! Connecting) {
        // An earlier result is not shown while the server stays silent
        state = const Connecting();
      }
    });
    return _attempt(run, firstAttempt);
  }

  Future<void> _attempt(int run, int attempt) async {
    final result = await _check(attempt);
    if (run != _run) return;
    if (result != null) return _finish(result);
    _next = Timer(
      _wakingPolicy.delayFor(attempt, _random),
      () => _attempt(run, attempt + 1),
    );
  }

  // Returns null when the check should be repeated
  Future<ServerStatus?> _check(int attempt) async {
    final token = _request = CancelToken();
    try {
      final json = await ref
          .read(apiClientProvider)
          .getJson('/health/ready', cancelToken: token);
      final info = ServerInfo.fromJson(json);
      final build = ref.read(appVersionProvider).build;
      return build < info.minimumAppBuild ? UpdateRequired(info) : Ready(info);
    } on ApiFailure catch (failure) {
      return switch (failure.kind) {
        ApiFailureKind.noInternet when attempt > 0 => const Disconnected(
          ConnectionProblem.noInternet,
        ),
        ApiFailureKind.insecureConnection => const Disconnected(
          ConnectionProblem.insecureConnection,
        ),
        ApiFailureKind.rateLimited => const Disconnected(
          ConnectionProblem.rateLimited,
        ),
        ApiFailureKind.rejected => const Disconnected(
          ConnectionProblem.serviceUnavailable,
        ),
        // The server is awake but its database is not
        ApiFailureKind.serverError
            when failure.body?['status'] == 'degraded' && attempt > 0 =>
          const Disconnected(ConnectionProblem.serviceUnavailable),
        _ => null,
      };
    } on TypeError {
      return const Disconnected(ConnectionProblem.serviceUnavailable);
    }
  }

  void _finish(ServerStatus result) {
    _stop();
    _reconnects = 0;
    state = result;
    _scheduleReconnect();
  }

  // Runs only while disconnected and visible, so an idle server can sleep
  void _scheduleReconnect() {
    final current = state;
    if (_hidden || current is! Disconnected) return;
    final delay = switch (current.problem) {
      ConnectionProblem.noInternet => const Duration(seconds: 5),
      ConnectionProblem.rateLimited => const Duration(seconds: 60),
      _ => _reconnectPolicy.delayFor(_reconnects++, _random),
    };
    _next = Timer(delay, _recheck);
  }

  // Checks once in the background and keeps the current problem on screen
  Future<void> _recheck() async {
    final run = _stop();
    final result = await _check(1);
    if (run != _run) return;
    if (result != null) {
      state = result;
    } else if (state case Disconnected(
      problem: != ConnectionProblem.noResponse,
    )) {
      // The server stopped answering, so it may be starting up
      return connect();
    }
    _scheduleReconnect();
  }

  // A hidden app sends nothing
  void _pause() {
    _hidden = true;
    _stop();
  }

  void _resume() {
    _hidden = false;
    unawaited(switch (state) {
      Connecting() || Waking() => connect(),
      Disconnected() => _recheck(),
      Ready() || UpdateRequired() => _waitForServer(firstAttempt: 1),
    });
  }

  // Ends every timer and request, and returns the number of the next run
  int _stop() {
    _clock?.cancel();
    _next?.cancel();
    _request?.cancel();
    return ++_run;
  }
}

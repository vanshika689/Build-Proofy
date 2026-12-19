import 'dart:async';
import 'dart:math';

import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_client.dart';
import '../network/retry_policy.dart';
import '../session/session_controller.dart';
import 'local_database.dart';
import 'sync_engine.dart';
import 'task_models.dart';
import 'task_store.dart';

final userIdProvider = Provider<String?>(
  (ref) =>
      ref.watch(sessionProvider.select((session) => session.value?.userId)),
);

typedef OpenDatabase = LocalDatabase Function(String userId);

final openDatabaseProvider = Provider<OpenDatabase>(
  (ref) =>
      (userId) => LocalDatabase(driftDatabase(name: 'bp_$userId')),
);

// Only read by screens that need a signed-in user
final taskStoreProvider = Provider<TaskStore>((ref) {
  final userId = ref.watch(userIdProvider);
  if (userId == null) throw StateError('nobody is signed in');
  final database = ref.watch(openDatabaseProvider)(userId);
  ref.onDispose(database.close);
  return TaskStore(database);
});

// Signed out, there is nothing to show and nothing to open
Stream<T> _stored<T>(Ref ref, Stream<T> Function(TaskStore store) watch) =>
    ref.watch(userIdProvider) == null
    ? const Stream.empty()
    : watch(ref.watch(taskStoreProvider));

final tasksProvider = StreamProvider<List<Task>>(
  (ref) => _stored(ref, (store) => store.watchTasks()),
);
final taskProvider = StreamProvider.autoDispose.family<Task?, String>(
  (ref, id) => _stored(ref, (store) => store.watchTask(id)),
);
final categoriesProvider = StreamProvider<List<TaskCategory>>(
  (ref) => _stored(ref, (store) => store.watchCategories()),
);
final tagsProvider = StreamProvider<List<TaskTag>>(
  (ref) => _stored(ref, (store) => store.watchTags()),
);
final operationsProvider = StreamProvider<List<Operation>>(
  (ref) => _stored(ref, (store) => store.watchOperations()),
);

class SyncState {
  const SyncState({this.running = false, this.problem, this.lastSync});

  final bool running;
  final ApiFailureKind? problem;
  final DateTime? lastSync;
}

final syncProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);

// Syncs after each change, when the app is opened and after a lost connection
class SyncController extends Notifier<SyncState> {
  static const _policy = RetryPolicy(
    firstDelay: Duration(seconds: 5),
    longestDelay: Duration(minutes: 2),
  );

  final _random = Random();
  Timer? _retry;
  int _failures = 0;
  bool _hidden = false;
  SyncEngine? _engine;

  @override
  SyncState build() {
    if (ref.watch(userIdProvider) == null) return const SyncState();
    final store = ref.watch(taskStoreProvider);
    final engine = SyncEngine(store, ref.read(accountApiProvider).send);
    _engine = engine;
    _failures = 0;

    final lifecycle = AppLifecycleListener(
      onHide: () {
        _hidden = true;
        _retry?.cancel();
      },
      onShow: () {
        _hidden = false;
        unawaited(sync());
      },
    );
    var newest = 0;
    final changes = store.watchOperations().listen((operations) {
      final last = operations.lastOrNull?.position ?? 0;
      if (last > newest) {
        newest = last;
        unawaited(sync());
      }
    });
    ref.onDispose(() {
      _engine = null;
      _retry?.cancel();
      lifecycle.dispose();
      unawaited(changes.cancel());
    });
    Future.microtask(() {
      if (identical(_engine, engine)) unawaited(sync());
    });
    return const SyncState();
  }

  Future<void> sync() async {
    final engine = _engine;
    if (engine == null) return;
    _retry?.cancel();
    state = SyncState(
      running: true,
      problem: state.problem,
      lastSync: state.lastSync,
    );
    ApiFailureKind? problem;
    try {
      await engine.run();
    } on ApiFailure catch (failure) {
      problem = failure.kind;
    } on Object {
      problem = ApiFailureKind.serverError;
    }
    // The account can change or end while a request is running
    if (!identical(engine, _engine)) return;
    if (problem == null) {
      _failures = 0;
      state = SyncState(lastSync: DateTime.now());
      return;
    }
    state = SyncState(problem: problem, lastSync: state.lastSync);
    if (_hidden || problem == ApiFailureKind.rejected) return;
    _retry?.cancel();
    _retry = Timer(_policy.delayFor(_failures++, _random), sync);
  }
}

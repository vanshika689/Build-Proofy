import 'package:build_proof/core/data/local_database.dart';
import 'package:build_proof/core/data/sync_engine.dart';
import 'package:build_proof/core/data/task_models.dart';
import 'package:build_proof/core/data/task_store.dart';
import 'package:build_proof/core/network/api_client.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

Json serverTask(String id, [Json values = const {}]) => {
  'id': id,
  'title': 'Essay',
  'description': '',
  'priority': 'medium',
  'status': 'pending',
  'tagIds': <String>[],
  'progress': 0,
  'dueAt': null,
  ...values,
};

Json page(
  int cursor, {
  List<Json> tasks = const [],
  List<Json> deleted = const [],
  bool more = false,
}) => {
  'reset': false,
  'cursor': cursor,
  'more': more,
  'tasks': tasks,
  'categories': const <Json>[],
  'tags': const <Json>[],
  'deleted': deleted,
};

Never offline() => throw const ApiFailure(ApiFailureKind.noInternet);

void main() {
  late LocalDatabase db;
  late TaskStore store;
  late SyncEngine engine;
  late List<Json> sent;
  late List<int> asked;
  late Json Function(Json operation) answer;
  late Json Function(int since) changes;

  setUp(() {
    db = LocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    store = TaskStore(db);
    sent = [];
    asked = [];
    answer = (operation) => {'status': 'applied'};
    changes = page;
    engine = SyncEngine(store, (method, path, {body, query}) async {
      if (path == '/changes') {
        final since = query!['since'] as int;
        asked.add(since);
        return changes(since);
      }
      final operations = ((body! as Json)['operations'] as List).cast<Json>();
      sent.addAll(operations);
      return {
        'results': [
          for (final item in operations)
            {'operationId': item['operationId'], ...answer(item)},
        ],
      };
    });
  });

  Future<List<Task>> tasks() => store.watchTasks().first;
  Future<List<Operation>> waiting() => store.watchOperations().first;
  Future<void> syncFails() =>
      expectLater(engine.run(), throwsA(isA<ApiFailure>()));
  Future<Task> download([Json values = const {}]) async {
    changes = (since) =>
        page(since + 1, tasks: [if (since == 0) serverTask('t', values)]);
    await engine.run();
    changes = page;
    return (await tasks()).single;
  }

  test('a new task is visible offline and survives a restart', () async {
    changes = (_) => offline();
    answer = (_) => offline();
    await store.createTask({'title': 'Run'});
    await syncFails();
    expect((await tasks()).single.title, 'Run');
    expect((await TaskStore(db).watchTasks().first).single.title, 'Run');
    expect(await waiting(), hasLength(1));
  });

  test('changes are sent in order and repeated with the same number', () async {
    final id = await store.createTask({'title': 'Run'});
    await store.updateTask((await tasks()).single, {'title': 'Run far'});
    answer = (_) => offline();
    await syncFails();
    final first = sent.first;
    sent.clear();
    answer = (_) => {'status': 'applied'};
    await engine.run();
    expect(sent.map((item) => item['type']), ['task.create', 'task.update']);
    expect(sent.first['operationId'], first['operationId']);
    expect(sent.first['entityId'], id);
    expect(await waiting(), isEmpty);
  });

  test('only edited fields are sent, with their old value', () async {
    final task = await download({'dueAt': '2027-01-01T10:00:00.000Z'});
    await store.updateTask(task, {
      'title': 'Long essay',
      'priority': 'medium',
      'dueAt': '2027-01-01T11:00:00.000+01:00',
    });
    await engine.run();
    expect(sent.single['changes'], {
      'title': {'from': 'Essay', 'to': 'Long essay'},
    });
  });

  test('a download does not hide changes that are not sent yet', () async {
    final task = await download();
    await store.updateTask(task, {'title': 'Mine'});
    final other = serverTask('t', {'title': 'Other', 'priority': 'high'});
    await store.saveChanges([
      page(9, tasks: [other]),
    ], full: false);
    final shown = (await tasks()).single;
    expect((shown.title, shown.priority), ('Mine', TaskPriority.high));
  });

  group('a conflict', () {
    setUp(() async {
      final task = await download();
      await store.updateTask(task, {'title': 'Mine', 'priority': 'low'});
      answer = (_) => {
        'status': 'conflict',
        'fields': ['title'],
        'task': serverTask('t', {'title': 'Theirs'}),
      };
      await engine.run();
      answer = (_) => {'status': 'applied'};
      sent.clear();
    });

    test('holds later changes until it is decided', () async {
      await store.setStatus('t', 'in_progress');
      await engine.run();
      expect(sent, isEmpty);
      expect((await waiting()).first.state, OperationState.conflict);
    });

    test('can keep the version of this phone', () async {
      await store.resolveConflict((await waiting()).single, keepMine: true);
      await engine.run();
      expect(sent.single['changes'], {
        'title': {'from': 'Theirs', 'to': 'Mine'},
        'priority': {'from': 'medium', 'to': 'low'},
      });
    });

    test('can keep the server version and the other edits', () async {
      await store.updateTask((await tasks()).single, {'title': 'Mine again'});
      await store.resolveConflict((await waiting()).first, keepMine: false);
      await engine.run();
      expect(sent.map((item) => item['changes']), [
        {
          'priority': {'from': 'medium', 'to': 'low'},
        },
        {
          'title': {'from': 'Theirs', 'to': 'Mine again'},
        },
      ]);
    });
  });

  test('a refused change is undone and explained', () async {
    final task = await download();
    await store.updateTask(task, {'title': 'New'});
    answer = (_) => {
      'status': 'rejected',
      'code': 'task_closed',
      'message': 'Closed.',
    };
    await engine.run();
    expect((await tasks()).single.title, 'Essay');
    final refused = (await waiting()).single;
    expect(refused.state, OperationState.rejected);
    expect(refused.problem, contains('Closed.'));
    await store.dismiss(refused);
    expect(await waiting(), isEmpty);
  });

  test('deleting removes subtasks and clears a category', () async {
    final category = await store.createCategory('Work', '#112233');
    final parent = await store.createTask({
      'title': 'Main',
      'categoryId': category,
    });
    final child = await store.createTask({
      'title': 'Part',
      'parentTaskId': parent,
    });
    await store.createTask({'title': 'Detail', 'parentTaskId': child});
    await store.deleteCategory(category);
    final main = (await tasks()).firstWhere((task) => task.id == parent);
    expect(main.categoryId, isNull);
    await store.deleteTask(parent);
    expect(await tasks(), isEmpty);
  });

  test('archiving and restoring offline keeps the state', () async {
    await download({'status': 'awaiting_evidence'});
    await store.setStatus('t', 'archived');
    expect((await tasks()).single.status, TaskStatus.archived);
    await store.setStatus('t', 'restored');
    expect((await tasks()).single.status, TaskStatus.awaitingEvidence);
  });

  test('a full download is saved completely or not at all', () async {
    changes = (since) =>
        since == 0 ? page(5, tasks: [serverTask('a')], more: true) : offline();
    await syncFails();
    expect(await tasks(), isEmpty);
    expect(await store.cursor(), 0);
  });

  test('a reset removes old copies but keeps unsent work', () async {
    await download();
    await store.createTask({'title': 'Unsent'});
    answer = (item) => {
      'status': 'applied',
      'task': serverTask(item['entityId'] as String, {'title': 'Unsent'}),
    };
    changes = (since) => since > 0
        ? {...page(0, more: true), 'reset': true}
        : page(
            1,
            tasks: [
              serverTask(sent.last['entityId'] as String, {'title': 'Unsent'}),
            ],
          );
    asked.clear();
    await engine.run();
    expect(asked, [1, 0]);
    expect((await tasks()).map((task) => task.title), ['Unsent']);
  });

  test('deletions from another phone are applied', () async {
    await download();
    changes = (since) => page(
      since + 1,
      deleted: [
        {'entityType': 'tasks', 'id': 't'},
      ],
    );
    await engine.run();
    expect(await tasks(), isEmpty);
  });
}

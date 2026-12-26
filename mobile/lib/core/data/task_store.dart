import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'local_database.dart';
import 'task_models.dart';

typedef Json = Map<String, dynamic>;

// Everything the app knows about tasks, categories and tags.
// Changes are visible at once and wait here until the server confirmed them
class TaskStore {
  TaskStore(this.db);

  static const _cursor = 'cursor';
  static const _uuid = Uuid();

  final LocalDatabase db;

  Stream<List<Task>> watchTasks() =>
      _watch('task').map((items) => items.map(Task.new).toList());

  Stream<Task?> watchTask(String id) =>
      (db.select(db.records)
            ..where((r) => r.kind.equals('task') & r.id.equals(id)))
          .watchSingleOrNull()
          .map((row) => row?.visible)
          .distinct()
          .map((text) => text == null ? null : Task(_map(text)));

  Stream<List<TaskCategory>> watchCategories() => _watch('category').map(
    (items) => [
      for (final json in items)
        TaskCategory(
          json['id'] as String,
          json['name'] as String,
          json['color'] as String,
        ),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
  );

  Stream<List<TaskTag>> watchTags() => _watch('tag').map(
    (items) => [
      for (final json in items)
        TaskTag(json['id'] as String, json['name'] as String),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
  );

  // Changes that still need to reach the server, or need a decision
  Stream<List<Operation>> watchOperations() => (db.select(
    db.operations,
  )..orderBy([(o) => OrderingTerm.asc(o.position)])).watch();

  Stream<List<Json>> _watch(String kind) =>
      (db.select(db.records)
            ..where((r) => r.kind.equals(kind) & r.visible.isNotNull()))
          .watch()
          .map((rows) => [for (final row in rows) _map(row.visible!)]);

  Future<String> createTask(Json data) => _create('task', data);
  Future<String> createCategory(String name, String color) =>
      _create('category', {'name': name, 'color': color});
  Future<String> createTag(String name) => _create('tag', {'name': name});

  Future<String> _create(String kind, Json data) async {
    final id = _uuid.v4();
    await _enqueue('$kind.create', id, {'data': data});
    return id;
  }

  // Sends only the fields that differ, with the value each change was based on
  Future<void> updateTask(Task before, Json after) async {
    final changes = {
      for (final MapEntry(:key, :value) in after.entries)
        if (!_same(key, before.json[key], value))
          key: {'from': before.json[key], 'to': value},
    };
    if (changes.isEmpty) return;
    await _enqueue('task.update', before.id, {'changes': changes});
  }

  Future<void> setStatus(String taskId, String status) =>
      _enqueue('task.status', taskId, {'status': status});
  Future<void> deleteTask(String id) => _enqueue('task.delete', id, {});
  Future<void> updateCategory(TaskCategory value) =>
      _enqueue('category.update', value.id, {
        'data': {'name': value.name, 'color': value.color},
      });
  Future<void> deleteCategory(String id) => _enqueue('category.delete', id, {});
  Future<void> deleteTag(String id) => _enqueue('tag.delete', id, {});

  Future<void> _enqueue(String type, String entityId, Json payload) =>
      db.transaction(() async {
        await db
            .into(db.operations)
            .insert(
              OperationsCompanion.insert(
                operationId: _uuid.v4(),
                type: type,
                entityId: entityId,
                payload: jsonEncode(payload),
                state: OperationState.waiting,
              ),
            );
        await _rebuild();
      });

  // Changes to a task with an open conflict wait until it is decided
  Future<List<Operation>> nextBatch() async {
    final all = await _operations();
    final blocked = {
      for (final item in all)
        if (item.state == OperationState.conflict) item.entityId,
    };
    return all
        .where(
          (item) =>
              item.state == OperationState.waiting &&
              !blocked.contains(item.entityId),
        )
        .take(50)
        .toList();
  }

  static Json toRequest(Operation operation) => {
    'operationId': operation.operationId,
    'type': operation.type,
    'entityId': operation.entityId,
    ..._map(operation.payload),
  };

  Future<void> saveResults(List<Json> results) => db.transaction(() async {
    final waiting = {
      for (final item in await _operations()) item.operationId: item,
    };
    for (final result in results) {
      final operation = waiting[result['operationId']];
      if (operation == null) continue;
      final task = result['task'] as Json?;
      if (task != null) await _saveServer('task', task['id'] as String, task);

      if (result['status'] == 'applied') {
        if (task == null) await _confirm(operation);
        await _remove(operation);
        continue;
      }
      final conflict = result['status'] == 'conflict';
      await _change(
        operation,
        OperationsCompanion(
          state: Value(
            conflict ? OperationState.conflict : OperationState.rejected,
          ),
          problem: Value(
            jsonEncode(
              conflict
                  ? {'fields': result['fields']}
                  : {'code': result['code'], 'message': result['message']},
            ),
          ),
        ),
      );
    }
    await _rebuild();
  });

  // Keeps the value of this phone or the one on the server for the fields
  // that were changed on both sides. All other changes are kept anyway
  Future<void> resolveConflict(Operation conflict, {required bool keepMine}) =>
      db.transaction(() async {
        final server = await _server('task', conflict.entityId);
        final changes = _map(conflict.payload)['changes'] as Json;
        if (server == null) {
          changes.clear();
        } else {
          final mine = <String, Object?>{};
          for (final field
              in (_map(conflict.problem!)['fields'] as List).cast<String>()) {
            final change = changes[field] as Json;
            mine[field] = change['to'];
            if (keepMine) {
              change['from'] = server[field];
            } else {
              changes.remove(field);
            }
          }
          if (!keepMine) await _rebaseLater(conflict, mine, server);
        }
        if (changes.isEmpty) {
          await _remove(conflict);
        } else {
          // Takes the same place in the queue under a new number
          await _change(
            conflict,
            OperationsCompanion(
              operationId: Value(_uuid.v4()),
              payload: Value(jsonEncode({'changes': changes})),
              state: const Value(OperationState.waiting),
              problem: const Value(null),
            ),
          );
        }
        await _rebuild();
      });

  // Later edits were based on the value that is now given up
  Future<void> _rebaseLater(Operation conflict, Json mine, Json server) async {
    for (final item in await _operations()) {
      if (item.position <= conflict.position ||
          item.entityId != conflict.entityId ||
          item.type != 'task.update') {
        continue;
      }
      final changes = _map(item.payload)['changes'] as Json;
      for (final MapEntry(:key, :value) in mine.entries) {
        final change = changes[key] as Json?;
        if (change == null || !_same(key, change['from'], value)) continue;
        change['from'] = server[key];
      }
      await _change(
        item,
        OperationsCompanion(payload: Value(jsonEncode({'changes': changes}))),
      );
    }
  }

  Future<void> dismiss(Operation operation) => db.transaction(() async {
    await _remove(operation);
    await _rebuild();
  });

  Future<({Json data, DateTime savedAt})?> readDocument(String path) async {
    final row = await (db.select(
      db.documents,
    )..where((d) => d.path.equals(path))).getSingleOrNull();
    return row == null ? null : (data: _map(row.data), savedAt: row.savedAt);
  }

  Future<void> saveDocument(String path, Json data, DateTime savedAt) => db
      .into(db.documents)
      .insertOnConflictUpdate(
        DocumentsCompanion.insert(
          path: path,
          data: jsonEncode(data),
          savedAt: savedAt,
        ),
      );

  Future<int> countUnsent() async =>
      (await _operations()).length + (await allDrafts()).length;

  Stream<List<Draft>> watchDrafts(String taskId) =>
      (db.select(db.drafts)
            ..where((d) => d.taskId.equals(taskId))
            ..orderBy([(d) => OrderingTerm.asc(d.createdAt)]))
          .watch();

  Future<List<Draft>> allDrafts() => db.select(db.drafts).get();

  Future<Draft?> nextDraft() =>
      (db.select(db.drafts)
            ..where((d) => d.problem.isNull())
            ..orderBy([(d) => OrderingTerm.asc(d.createdAt)])
            ..limit(1))
          .getSingleOrNull();

  Future<void> saveDraft(DraftsCompanion draft) =>
      db.into(db.drafts).insert(draft);

  Future<void> removeDraft(String id) =>
      (db.delete(db.drafts)..where((d) => d.id.equals(id))).go();

  Future<void> setDraftProblem(String id, String? problem) =>
      (db.update(db.drafts)..where((d) => d.id.equals(id))).write(
        DraftsCompanion(problem: Value(problem)),
      );

  // The same number is used until the server answered, so a repeated
  // request cannot start the work twice
  Future<String> requestKey(String purpose) async {
    final name = 'request:$purpose';
    final row = await (db.select(
      db.settings,
    )..where((s) => s.name.equals(name))).getSingleOrNull();
    if (row != null) return row.value;
    final key = _uuid.v4();
    await db
        .into(db.settings)
        .insert(SettingsCompanion.insert(name: name, value: key));
    return key;
  }

  Future<void> forgetRequestKey(String purpose) => (db.delete(
    db.settings,
  )..where((s) => s.name.equals('request:$purpose'))).go();

  Future<void> wipe() => db.transaction(() async {
    for (final table in db.allTables) {
      await db.delete(table).go();
    }
  });

  Future<void> removeDocument(String path) =>
      (db.delete(db.documents)..where((d) => d.path.equals(path))).go();

  Future<Json?> serverTask(String id) => _server('task', id);

  // A refused change is sent again as a new one
  Future<void> retry(Operation operation) => db.transaction(() async {
    await _change(
      operation,
      OperationsCompanion(
        operationId: Value(_uuid.v4()),
        state: const Value(OperationState.waiting),
        problem: const Value(null),
      ),
    );
    await _rebuild();
  });

  Future<int> cursor() async {
    final row = await (db.select(
      db.settings,
    )..where((s) => s.name.equals(_cursor))).getSingleOrNull();
    return int.parse(row?.value ?? '0');
  }

  // Saves downloaded changes. A full download also removes what is missing
  Future<void> saveChanges(List<Json> pages, {required bool full}) =>
      db.transaction(() async {
        if (full) {
          await db
              .update(db.records)
              .write(const RecordsCompanion(server: Value(null)));
        }
        const kinds = {
          'tasks': 'task',
          'categories': 'category',
          'tags': 'tag',
        };
        for (final page in pages) {
          for (final MapEntry(key: name, value: kind) in kinds.entries) {
            for (final item in (page[name] as List).cast<Json>()) {
              await _saveServer(kind, item['id'] as String, item);
            }
          }
          for (final item in (page['deleted'] as List).cast<Json>()) {
            final kind = kinds[item['entityType']];
            if (kind != null) {
              await _saveServer(kind, item['id'] as String, null);
            }
          }
        }
        await db
            .into(db.settings)
            .insertOnConflictUpdate(
              SettingsCompanion.insert(
                name: _cursor,
                value: '${pages.last['cursor']}',
              ),
            );
        await _rebuild();
      });

  // The answer to these has no content, so the change itself is the new copy
  Future<void> _confirm(Operation operation) async {
    final [kind, action] = operation.type.split('.');
    if (action == 'delete') {
      return _saveServer(kind, operation.entityId, null);
    }
    final data = _map(operation.payload)['data'] as Json?;
    if (data == null) return;
    await _saveServer(kind, operation.entityId, {
      'id': operation.entityId,
      ...data,
    });
  }

  // Applies every unsent change on top of the last server copies
  Future<void> _rebuild() async {
    final rows = await db.select(db.records).get();
    final visible = {
      for (final row in rows)
        if (row.server != null) (row.kind, row.id): _map(row.server!),
    };
    for (final item in await _operations()) {
      if (item.state != OperationState.rejected) _apply(visible, item);
    }
    final known = {for (final row in rows) (row.kind, row.id): row};
    await db.batch((batch) {
      for (final (kind, id) in {...known.keys, ...visible.keys}) {
        final json = visible[(kind, id)];
        final text = json == null ? null : jsonEncode(json);
        final old = known[(kind, id)];
        if (text == null && old?.server == null) {
          batch.deleteWhere(
            db.records,
            (r) => r.kind.equals(kind) & r.id.equals(id),
          );
        } else if (old == null || old.visible != text) {
          batch.insert(
            db.records,
            RecordsCompanion.insert(kind: kind, id: id, visible: Value(text)),
            onConflict: DoUpdate((_) => RecordsCompanion(visible: Value(text))),
          );
        }
      }
    });
  }

  static void _apply(Map<(String, String), Json> all, Operation operation) {
    final [kind, action] = operation.type.split('.');
    final id = operation.entityId;
    final payload = _map(operation.payload);
    final current = all[(kind, id)];
    switch (action) {
      case 'create':
        all[(kind, id)] = {
          'id': id,
          if (kind == 'task') ...{
            'status': 'pending',
            'priority': 'medium',
            'description': '',
            'tagIds': const <String>[],
            'progress': 0,
            'requiresProof': false,
          },
          ...payload['data'] as Json,
        };
      case 'update' when current != null && kind == 'task':
        for (final MapEntry(:key, :value)
            in (payload['changes'] as Json).entries) {
          current[key] = (value as Json)['to'];
        }
        // A ticked-off task that now needs proof is open again
        if (current['requiresProof'] == true && current['status'] == 'done') {
          current['status'] = 'pending';
          current['doneAt'] = null;
        }
      case 'update' when current != null:
        current.addAll(payload['data'] as Json);
      case 'status' when current != null:
        _applyStatus(current, payload['status'] as String);
      case 'delete':
        all.remove((kind, id));
        if (kind == 'task') _removeSubtasks(all, id);
        for (final MapEntry(key: (other, _), value: json) in all.entries) {
          if (other != 'task') continue;
          if (kind == 'category' && json['categoryId'] == id) {
            json['categoryId'] = null;
          }
          if (kind == 'tag') {
            json['tagIds'] = [
              for (final tag in json['tagIds'] as List)
                if (tag != id) tag,
            ];
          }
        }
    }
  }

  static void _applyStatus(Json task, String status) {
    if (status == 'reopened') {
      if (task['status'] != 'done' && task['status'] != 'completed') return;
      task
        ..['status'] = 'pending'
        ..['doneAt'] = null
        ..['completedAt'] = null;
    } else if (status == 'done') {
      if (task['requiresProof'] == true) return;
      task
        ..['status'] = 'done'
        ..['doneAt'] ??= DateTime.now().toUtc().toIso8601String();
    } else if (status == 'restored') {
      if (task['status'] != 'archived') return;
      // Only the server knows the earlier state if it was archived there
      task['status'] = task.remove('statusBeforeArchive') ?? 'pending';
    } else {
      if (status == 'archived') task['statusBeforeArchive'] = task['status'];
      task['status'] = status;
    }
  }

  static void _removeSubtasks(Map<(String, String), Json> all, String id) {
    final children = [
      for (final MapEntry(key: (kind, child), value: json) in all.entries)
        if (kind == 'task' && json['parentTaskId'] == id) child,
    ];
    for (final child in children) {
      all.remove(('task', child));
      _removeSubtasks(all, child);
    }
  }

  Future<List<Operation>> _operations() => (db.select(
    db.operations,
  )..orderBy([(o) => OrderingTerm.asc(o.position)])).get();

  Future<void> _change(Operation operation, OperationsCompanion values) =>
      (db.update(
        db.operations,
      )..where((o) => o.position.equals(operation.position))).write(values);

  Future<void> _remove(Operation operation) => (db.delete(
    db.operations,
  )..where((o) => o.position.equals(operation.position))).go();

  Future<Json?> _server(String kind, String id) async {
    final row = await (db.select(
      db.records,
    )..where((r) => r.kind.equals(kind) & r.id.equals(id))).getSingleOrNull();
    return row?.server == null ? null : _map(row!.server!);
  }

  Future<void> _saveServer(String kind, String id, Json? json) async {
    final value = Value(json == null ? null : jsonEncode(json));
    await db
        .into(db.records)
        .insert(
          RecordsCompanion.insert(kind: kind, id: id, server: value),
          onConflict: DoUpdate((_) => RecordsCompanion(server: value)),
        );
  }

  static bool _same(String field, Object? a, Object? b) {
    if (a == b) return true;
    if (a is List && b is List) {
      return a.length == b.length && a.toSet().containsAll(b);
    }
    if (field.endsWith('At') && a is String && b is String) {
      return DateTime.parse(a).isAtSameMomentAs(DateTime.parse(b));
    }
    return false;
  }

  static Json _map(String text) => jsonDecode(text) as Json;
}

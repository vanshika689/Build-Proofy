import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../network/api_client.dart';
import '../session/session_controller.dart';
import 'documents.dart';
import 'local_database.dart';
import 'picker_cache.dart';
import 'sync_controller.dart';

const largestFileBytes = 10 * 1024 * 1024;

final draftsProvider = StreamProvider.autoDispose.family<List<Draft>, String>(
  (ref, taskId) => ref.watch(userIdProvider) == null
      ? const Stream.empty()
      : ref.watch(taskStoreProvider).watchDrafts(taskId),
);

final draftFolderProvider = Provider<Future<Directory> Function()>(
  (ref) => () async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'evidence'));
  },
);

// Upload progress by draft id, from 0 to 1
final evidenceQueueProvider =
    NotifierProvider<EvidenceQueue, Map<String, double>>(EvidenceQueue.new);

// Evidence is kept on the phone until the server has it
class EvidenceQueue extends Notifier<Map<String, double>> {
  Future<void>? _run;
  bool _again = false;

  @override
  Map<String, double> build() {
    if (ref.watch(userIdProvider) == null) return const {};
    _run = null;
    _again = false;
    // A finished sync shows that the server can be reached
    ref.listen(syncProvider.select((sync) => sync.lastSync), (_, last) {
      if (last != null) unawaited(upload());
    });
    return const {};
  }

  Future<void> addContent(
    String taskId,
    String type,
    String content, {
    bool testingAuthorized = false,
  }) => _add(
    DraftsCompanion.insert(
      id: const Uuid().v4(),
      taskId: taskId,
      type: type,
      content: content,
      testingAuthorized: testingAuthorized,
      createdAt: DateTime.now(),
    ),
  );

  // Saves a file from a system picker. The picker's own copy in the app's
  // cache is removed afterwards, also when the file is too large or could not
  // be saved. Returns false when the file is too large
  Future<bool> addPicked(
    String taskId,
    String type,
    String name,
    int size,
    Stream<List<int>> Function() bytes, {
    String? pickerCopy,
  }) async {
    final pickerCache = ref.read(pickerCacheProvider);
    try {
      if (size > largestFileBytes) return false;
      await addFile(taskId, type, name, bytes());
      return true;
    } finally {
      await pickerCache.discard(pickerCopy);
    }
  }

  // The file is copied, because the system may remove the original
  Future<void> addFile(
    String taskId,
    String type,
    String name,
    Stream<List<int>> bytes,
  ) async {
    final id = const Uuid().v4();
    final folder = await ref.read(draftFolderProvider)();
    await folder.create(recursive: true);
    final file = File(p.join(folder.path, '$id${p.extension(name)}'));
    try {
      final sink = file.openWrite();
      try {
        await sink.addStream(bytes);
      } finally {
        await sink.close();
      }
    } on Object {
      // A partial copy is not kept
      await _deletePath(file.path);
      rethrow;
    }
    await _add(
      DraftsCompanion.insert(
        id: id,
        taskId: taskId,
        type: type,
        content: file.path,
        name: Value(name),
        testingAuthorized: false,
        createdAt: DateTime.now(),
      ),
    );
  }

  Future<void> _add(DraftsCompanion draft) async {
    await ref.read(taskStoreProvider).saveDraft(draft);
    unawaited(upload());
  }

  Future<void> discard(Draft draft) async {
    await ref.read(taskStoreProvider).removeDraft(draft.id);
    await _deleteFile(draft);
  }

  Future<void> retry(Draft draft) async {
    await ref.read(taskStoreProvider).setDraftProblem(draft.id, null);
    await upload();
  }

  // One run at a time. A call during a run joins it, and the run looks for
  // drafts once more before it ends, so no call is lost
  Future<void> upload() {
    if (ref.read(userIdProvider) == null) return Future.value();
    _again = true;
    final running = _run;
    if (running != null) return running;
    final done = Completer<void>();
    final run = _run = done.future;
    _drain(run).then(done.complete, onError: done.completeError);
    return run;
  }

  Future<void> _drain(Future<void> run) async {
    final store = ref.read(taskStoreProvider);
    // Signing out or changing the account ends this run
    bool current() =>
        ref.mounted &&
        ref.read(userIdProvider) != null &&
        identical(store, ref.read(taskStoreProvider));
    try {
      while (_again && current()) {
        _again = false;
        while (current()) {
          final draft = await store.nextDraft();
          if (draft == null || !current()) break;
          try {
            await _send(draft);
            await store.removeDraft(draft.id);
            await _deleteFile(draft);
          } on ApiFailure catch (failure) {
            if (!current()) break;
            // Other problems pass by themselves, so the draft keeps waiting
            if (failure.kind != ApiFailureKind.rejected) break;
            await store.setDraftProblem(
              draft.id,
              failure.serverMessage ?? 'The server refused this evidence.',
            );
          } on FileSystemException {
            await store.setDraftProblem(
              draft.id,
              'The file is no longer on this phone. Add it again.',
            );
          }
          if (!current()) break;
          state = {...state}..remove(draft.id);
          ref.invalidate(documentProvider(overviewPath(draft.taskId)));
        }
      }
    } finally {
      // Cleared in the same step as the last check above, with no wait between
      if (identical(_run, run)) _run = null;
      if (current()) state = const {};
    }
  }

  Future<void> _send(Draft draft) async {
    final api = ref.read(accountApiProvider);
    state = {...state, draft.id: 0};
    final name = draft.name;
    if (name == null) {
      await api.send(
        'POST',
        '/tasks/${draft.taskId}/evidence',
        body: {
          'id': draft.id,
          'type': draft.type,
          if (draft.type == 'text')
            'text': draft.content
          else ...{
            'url': draft.content,
            'testingAuthorized': draft.testingAuthorized,
          },
        },
      );
      return;
    }
    final file = File(draft.content);
    final size = await file.length();
    await api.send(
      'POST',
      '/tasks/${draft.taskId}/evidence/file',
      // Built again for each try, because it can be sent only once
      body: () => FormData.fromMap({
        'id': draft.id,
        'type': draft.type,
        'file': MultipartFile.fromStream(file.openRead, size, filename: name),
      }),
      onSendProgress: (sent, total) {
        if (total > 0 && ref.mounted) {
          state = {...state, draft.id: sent / total};
        }
      },
    );
  }

  Future<void> _deleteFile(Draft draft) async {
    if (draft.name != null) await _deletePath(draft.content);
  }

  Future<void> _deletePath(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already gone
    }
  }

  // Removes every local copy of this account before signing out, including
  // what the system pickers left in the cache
  Future<void> clear() async {
    final store = ref.read(taskStoreProvider);
    final pickerCache = ref.read(pickerCacheProvider);
    for (final draft in await store.allDrafts()) {
      await _deleteFile(draft);
    }
    await store.wipe();
    await pickerCache.sweep();
  }
}

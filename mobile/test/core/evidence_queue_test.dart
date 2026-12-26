import 'dart:async';
import 'dart:io';

import 'package:build_proof/core/data/evidence_queue.dart';
import 'package:build_proof/core/data/local_database.dart';
import 'package:build_proof/core/data/picker_cache.dart';
import 'package:build_proof/core/data/sync_controller.dart';
import 'package:build_proof/core/data/task_store.dart';
import 'package:build_proof/core/session/session_controller.dart';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../fake_backend.dart';
import '../helpers.dart';

const pickerId = '0b9f2c1e-5d4a-4c3b-9a8e-7f6d5c4b3a21';
const fileName = 'POST /v1/tasks/$taskId/evidence/file';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory drafts;
  late Directory cache;
  late FakeBackend backend;
  late ProviderContainer container;

  EvidenceQueue queue() => container.read(evidenceQueueProvider.notifier);
  TaskStore store() => container.read(taskStoreProvider);
  List<FileSystemEntity> draftFiles() =>
      drafts.existsSync() ? drafts.listSync() : const [];

  File write(String path) => File(p.join(root.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync('private picture');

  Future<bool> pick(File copy, {int? size, String type = 'screenshot'}) =>
      queue().addPicked(
        taskId,
        type,
        p.basename(copy.path),
        size ?? copy.lengthSync(),
        copy.openRead,
        pickerCopy: copy.path,
      );

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 1000 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue);
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('queue');
    drafts = Directory(p.join(root.path, 'support', 'evidence'));
    cache = Directory(p.join(root.path, 'cache'))..createSync();
    backend = FakeBackend()
      ..answers[fileName] = evidenceItem(type: 'screenshot');
    container = await createContainer(
      backend,
      sessions: MemoryStore(savedSession().encode()),
      more: [
        openDatabaseProvider.overrideWithValue(
          (_) => LocalDatabase(
            DatabaseConnection(
              NativeDatabase.memory(),
              closeStreamsSynchronously: true,
            ),
          ),
        ),
        draftFolderProvider.overrideWithValue(() async => drafts),
        pickerCacheProvider.overrideWithValue(PickerCache(() async => cache)),
      ],
    );
    await container.read(sessionProvider.future);
    container.listen(evidenceQueueProvider, (_, _) {});
  });

  tearDown(() async {
    container.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    root.deleteSync(recursive: true);
  });

  test('a picked image keeps only the app copy until it is sent', () async {
    final original = write('gallery/form.png');
    final copy = write('cache/$pickerId/form.png');
    backend.online = false;
    expect(await pick(copy), isTrue);
    expect(copy.existsSync(), isFalse);
    expect(Directory(p.join(cache.path, pickerId)).existsSync(), isFalse);
    expect(draftFiles(), hasLength(1));
    expect(await store().allDrafts(), hasLength(1));
    expect(original.existsSync(), isTrue);

    backend.online = true;
    await queue().upload();
    await until(() => draftFiles().isEmpty);
    expect(await store().allDrafts(), isEmpty);
    expect(backend.bodiesOf(fileName), hasLength(1));
    expect(original.existsSync(), isTrue);
  });

  test('a too large file is not saved and leaves no picker copy', () async {
    final copy = write('cache/file_picker/$pickerId/big.pdf');
    expect(await pick(copy, size: largestFileBytes + 1), isFalse);
    expect(copy.existsSync(), isFalse);
    expect(Directory(p.join(cache.path, 'file_picker')).existsSync(), isFalse);
    expect(draftFiles(), isEmpty);
    expect(await store().allDrafts(), isEmpty);
  });

  test('a file that cannot be read leaves no copies', () async {
    final copy = write('cache/$pickerId/photo.jpg');
    final failing = queue().addPicked(
      taskId,
      'photo',
      'photo.jpg',
      10,
      () => Stream<List<int>>.error(const FileSystemException('unreadable')),
      pickerCopy: copy.path,
    );
    await expectLater(failing, throwsA(isA<FileSystemException>()));
    expect(copy.existsSync(), isFalse);
    expect(draftFiles(), isEmpty);
    expect(await store().allDrafts(), isEmpty);
  });

  test('a refused file stays for another try until it is removed', () async {
    backend.answers[fileName] = const Refusal(
      422,
      'bad_file',
      'This file cannot be read.',
    );
    await pick(write('cache/$pickerId/report.pdf'), type: 'document');
    await queue().upload();
    final refused = (await store().allDrafts()).single;
    expect(refused.problem, 'This file cannot be read.');
    expect(draftFiles(), hasLength(1));

    await queue().retry(refused);
    expect(backend.bodiesOf(fileName), hasLength(2));
    expect(draftFiles(), hasLength(1));

    await queue().discard((await store().allDrafts()).single);
    expect(draftFiles(), isEmpty);
    expect(await store().allDrafts(), isEmpty);
  });

  test('a sweep after a restart keeps waiting evidence', () async {
    backend.online = false;
    await pick(write('cache/$pickerId/form.png'));
    final leftover = write('cache/${pickerId}77.jpg');
    final other = write('cache/libCachedImageData/a.png');
    await container.read(pickerCacheProvider).sweep();
    expect(leftover.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    expect(draftFiles(), hasLength(1));

    backend.online = true;
    await queue().upload();
    await until(() => draftFiles().isEmpty);
    expect(backend.bodiesOf(fileName), hasLength(1));
  });

  test('leaving the account removes drafts and picker copies', () async {
    backend.online = false;
    final original = write('gallery/form.png');
    await pick(write('cache/$pickerId/form.png'));
    await queue().addContent(taskId, 'text', 'My notes');
    final leftover = write('cache/file_picker/$pickerId/left.pdf');
    final other = write('cache/flutter_engine/keep.bin');
    expect(draftFiles(), hasLength(1));

    await queue().clear();
    expect(draftFiles(), isEmpty);
    expect(leftover.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    expect(original.existsSync(), isTrue);
    expect(backend.bodiesOf(fileName), isEmpty);
  });
}

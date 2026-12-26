import 'dart:io';

import 'package:build_proof/core/data/picker_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const id = '0b9f2c1e-5d4a-4c3b-9a8e-7f6d5c4b3a21';

void main() {
  late Directory root;
  late Directory cache;
  late PickerCache pickers;

  File write(String path) => File(p.join(root.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync('picture');

  setUp(() {
    root = Directory.systemTemp.createTempSync('picker');
    cache = Directory(p.join(root.path, 'cache'))..createSync();
    pickers = PickerCache(() async => cache);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('removes a gallery copy and the folder made for it', () async {
    final copy = write('cache/$id/holiday.jpg');
    await pickers.discard(copy.path);
    expect(copy.existsSync(), isFalse);
    expect(Directory(p.join(cache.path, id)).existsSync(), isFalse);
    expect(cache.existsSync(), isTrue);
  });

  test('removes a document copy and its empty folders', () async {
    final copy = write('cache/file_picker/$id/report.pdf');
    await pickers.discard(copy.path);
    expect(copy.existsSync(), isFalse);
    expect(Directory(p.join(cache.path, 'file_picker')).existsSync(), isFalse);
  });

  test('never deletes a file outside the cache folder', () async {
    final original = write('gallery/holiday.jpg');
    final draft = write('support/evidence/draft.jpg');
    final tricky = File(p.join(cache.path, '..', 'gallery', 'holiday.jpg'));
    await pickers.discard(original.path);
    await pickers.discard(tricky.path);
    await pickers.discard(draft.path);
    await pickers.discard(null);
    expect(original.existsSync(), isTrue);
    expect(draft.existsSync(), isTrue);
  });

  test('sweeps only what the pickers leave behind', () async {
    final gallery = write('cache/$id/holiday.jpg');
    final camera = write('cache/${id}123456.jpg');
    final document = write('cache/file_picker/$id/report.pdf');
    final other = write('cache/flutter_engine_data.bin');
    final otherFolder = write('cache/libCachedImageData/a.png');
    final draft = write('support/evidence/draft.jpg');
    await pickers.sweep();
    expect(gallery.existsSync(), isFalse);
    expect(camera.existsSync(), isFalse);
    expect(document.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    expect(otherFolder.existsSync(), isTrue);
    expect(draft.existsSync(), isTrue);
  });

  test('a sweep leaves copies newer than the given time', () async {
    final old = write('cache/$id/old.jpg');
    final started = DateTime.now().add(const Duration(seconds: 2));
    final fresh = File(p.join(cache.path, '${id}999.jpg'));
    await pickers.sweep(olderThan: started.subtract(const Duration(days: 1)));
    expect(old.existsSync(), isTrue);
    fresh.writeAsStringSync('new');
    await pickers.sweep(olderThan: started);
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isFalse);
  });

  test('a missing cache folder is not an error', () async {
    cache.deleteSync(recursive: true);
    await pickers.sweep();
    await pickers.discard(p.join(cache.path, id, 'x.jpg'));
  });
}

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final pickerCacheProvider = Provider<PickerCache>(
  (ref) => PickerCache(getTemporaryDirectory),
);

// The system pickers hand over copies of the chosen files in the app's cache
// folder. The app keeps its own copy until the upload, so the picker copies are
// removed once read. Only files inside the cache folder are ever deleted, never
// the originals in the gallery or in other apps.
class PickerCache {
  PickerCache(this._folder);

  final Future<Directory> Function() _folder;

  // Gallery copies sit in a folder named by a random id, camera photos are
  // files whose names start with one, documents go into file_picker
  static final _pickerName = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
  );

  Future<void> discard(String? path) async {
    if (path == null) return;
    try {
      final cache = p.canonicalize((await _folder()).path);
      final file = p.canonicalize(path);
      if (!p.isWithin(cache, file)) return;
      await _delete(File(file));
      // Folders the pickers made for this one file are removed once empty
      var folder = Directory(p.dirname(file));
      while (p.isWithin(cache, folder.path) && await folder.list().isEmpty) {
        await folder.delete();
        folder = folder.parent;
      }
    } on Exception {
      // What is left is removed by the next sweep
    }
  }

  // Removes what the pickers left behind, for example when the app was closed
  // before a copy was read. Entries newer than [olderThan] may still be in use
  // Never fails, so signing out is not held up by the cache
  Future<void> sweep({DateTime? olderThan}) async {
    try {
      final cache = await _folder();
      if (!await cache.exists()) return;
      final entries = await cache.list(followLinks: false).toList();
      for (final entry in entries) {
        final name = p.basename(entry.path);
        if (name != 'file_picker' && !_pickerName.hasMatch(name)) continue;
        if (olderThan != null) {
          final changed = (await entry.stat()).modified;
          if (!changed.isBefore(olderThan)) continue;
        }
        await _delete(entry);
      }
    } on Exception {
      // Tried again at the next sign-out or when evidence is next opened
    }
  }

  Future<void> _delete(FileSystemEntity entry) async {
    try {
      await entry.delete(recursive: true);
    } on FileSystemException {
      // Already gone
    }
  }
}

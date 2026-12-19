import '../network/api_client.dart';
import 'task_store.dart';

typedef SendRequest = Future<Json> Function(
  String method,
  String path, {
  Object? body,
  Map<String, dynamic>? query,
});

// Sends waiting changes first, then downloads what changed elsewhere
class SyncEngine {
  SyncEngine(this._store, this._send);

  final TaskStore _store;
  final SendRequest _send;
  Future<void>? _running;
  bool _again = false;

  // A call during a running sync makes it run once more at the end
  Future<void> run() {
    if (_running != null) _again = true;
    return _running ??= _loop().whenComplete(() => _running = null);
  }

  Future<void> _loop() async {
    do {
      _again = false;
      await _push();
      await _pull();
    } while (_again);
  }

  Future<void> _push() async {
    while (true) {
      final batch = await _store.nextBatch();
      if (batch.isEmpty) return;
      final answer = await _send(
        'POST',
        '/operations',
        body: {'operations': batch.map(TaskStore.toRequest).toList()},
      );
      final results = (answer['results'] as List).cast<Json>();
      final sent = {for (final item in batch) item.operationId};
      // An answer that settles nothing would repeat forever
      if (!results.any((result) => sent.contains(result['operationId']))) {
        throw const ApiFailure(ApiFailureKind.serverError);
      }
      await _store.saveResults(results);
    }
  }

  Future<void> _pull() async {
    var since = await _store.cursor();
    var full = since == 0;
    // A full download is saved as a whole, so a lost connection
    // never leaves half of the tasks on the phone
    final pages = <Json>[];
    while (true) {
      final page = await _send('GET', '/changes', query: {'since': since});
      if (page['reset'] == true) {
        if (since == 0) throw const ApiFailure(ApiFailureKind.serverError);
        since = 0;
        full = true;
        pages.clear();
        continue;
      }
      since = page['cursor'] as int;
      pages.add(page);
      final more = page['more'] as bool;
      if (!full || !more) {
        await _store.saveChanges(pages, full: full);
        pages.clear();
      }
      if (!more) return;
    }
  }
}

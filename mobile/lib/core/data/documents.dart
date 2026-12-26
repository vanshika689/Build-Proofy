import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_client.dart';
import '../session/session_controller.dart';
import 'sync_controller.dart';
import 'task_store.dart';

// An answer of the server together with the last saved copy
class RemoteDocument {
  const RemoteDocument({
    this.data,
    this.savedAt,
    this.failure,
    this.loading = false,
  });

  final Json? data;
  final DateTime? savedAt;
  final ApiFailure? failure;
  final bool loading;
}

// Keyed by path. Shows the saved copy at once and replaces it when the
// server answers, so every screen also opens without a connection
final documentProvider = NotifierProvider.autoDispose
    .family<DocumentController, RemoteDocument, String>(DocumentController.new);

class DocumentController extends Notifier<RemoteDocument> {
  DocumentController(this.path);

  final String path;
  int _run = 0;

  @override
  RemoteDocument build() {
    if (ref.watch(userIdProvider) == null) return const RemoteDocument();
    final store = ref.watch(taskStoreProvider);
    // Loads again by itself once the connection is back
    ref.listen(syncProvider, (before, now) {
      if (before?.problem != null &&
          now.problem == null &&
          state.failure != null) {
        unawaited(refresh());
      }
    });
    Future.microtask(() => _open(store));
    return const RemoteDocument(loading: true);
  }

  Future<void> _open(TaskStore store) async {
    final saved = await store.readDocument(path);
    if (!ref.mounted) return;
    if (saved != null && state.data == null) {
      state = RemoteDocument(
        data: saved.data,
        savedAt: saved.savedAt,
        loading: true,
      );
    }
    await refresh();
  }

  // Gives the newest known content, or null after the screen was closed
  Future<Json?> refresh() async {
    if (!ref.mounted || ref.read(userIdProvider) == null) return null;
    final run = ++_run;
    state = RemoteDocument(
      data: state.data,
      savedAt: state.savedAt,
      failure: state.failure,
      loading: true,
    );
    try {
      final data = await ref.read(accountApiProvider).send('GET', path);
      if (ref.mounted && run == _run) await replace(data);
    } on ApiFailure catch (failure) {
      if (!ref.mounted || run != _run) return null;
      state = RemoteDocument(
        data: state.data,
        savedAt: state.savedAt,
        failure: failure,
      );
      // Its retries notice when the connection is back
      final lost =
          failure.kind == ApiFailureKind.noInternet ||
          failure.kind == ApiFailureKind.noResponse;
      if (lost && ref.read(syncProvider).problem == null) {
        unawaited(ref.read(syncProvider.notifier).sync());
      }
    }
    return ref.mounted ? state.data : null;
  }

  // Also used when another request already returned the new content
  Future<void> replace(Json data) async {
    _run++;
    final now = DateTime.now();
    state = RemoteDocument(data: data, savedAt: now);
    await ref.read(taskStoreProvider).saveDocument(path, data, now);
  }
}

const profilePath = '/me';
String overviewPath(String taskId) => '/tasks/$taskId/overview';

// Settings, limits and consent of the signed-in user
final profileProvider = Provider.autoDispose<Json?>(
  (ref) => ref.watch(documentProvider(profilePath)).data,
);

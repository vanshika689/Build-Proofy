import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/evidence_queue.dart';
import '../../core/data/picker_cache.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import 'evidence_views.dart';

class PickedFile {
  const PickedFile(this.name, this.size, this.bytes, {this.path});

  final String name;
  final int size;
  final Stream<List<int>> Function() bytes;

  // The picker's own copy in the app's cache, removed once read
  final String? path;
}

// Files come from the system pickers, so the app needs no storage permission
class FilePickers {
  const FilePickers();

  static Future<PickedFile> _fromImage(XFile file) async => PickedFile(
    file.name,
    await file.length(),
    file.openRead,
    path: file.path,
  );

  Future<PickedFile?> camera() async {
    final file = await ImagePicker().pickImage(source: ImageSource.camera);
    return file == null ? null : _fromImage(file);
  }

  Future<List<PickedFile>> gallery() async =>
      Future.wait((await ImagePicker().pickMultiImage()).map(_fromImage));

  // Android can close the app while the camera is open
  Future<List<PickedFile>> lost() async {
    final lost = await ImagePicker().retrieveLostData();
    return Future.wait((lost.files ?? const []).map(_fromImage));
  }

  Future<PickedFile?> document() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'txt', 'md'],
    );
    if (file == null) return null;
    return PickedFile(
      file.name,
      await file.length() ?? 0,
      file.readAsByteStream,
      path: file.path,
    );
  }
}

final filePickersProvider = Provider<FilePickers>((ref) => const FilePickers());

String? checkAddress(String type, String value) {
  final address = Uri.tryParse(value.trim());
  final web =
      address != null &&
      (address.scheme == 'https' || address.scheme == 'http') &&
      address.host.contains('.');
  if (!web) return 'Enter a complete address, starting with https://';
  final parts = address.pathSegments.where((part) => part.isNotEmpty).length;
  if (type == 'website') return null;
  if (address.host != 'github.com') return 'Enter a github.com address.';
  if (type == 'github_commit') {
    return RegExp(r'^/[^/]+/[^/]+/(commit|pull/\d+/commits)/[0-9a-f]{7,40}')
            .hasMatch(address.path)
        ? null
        : 'Open the commit on GitHub and copy its address.';
  }
  return parts == 2 ? null : 'Enter the address of the repository.';
}

class EvidenceScreen extends ConsumerStatefulWidget {
  const EvidenceScreen({super.key, required this.taskId});

  final String taskId;

  @override
  ConsumerState<EvidenceScreen> createState() => _EvidenceScreenState();
}

class _EvidenceScreenState extends ConsumerState<EvidenceScreen> {
  EvidenceQueue get _queue => ref.read(evidenceQueueProvider.notifier);

  // Kept for cleanup that may finish after the page has closed
  late final PickerCache _pickerCache;

  @override
  void initState() {
    super.initState();
    _pickerCache = ref.read(pickerCacheProvider);
    unawaited(_restore());
  }

  Future<void> _restore() async {
    final opened = DateTime.now();
    final pickers = ref.read(filePickersProvider);
    try {
      final files = await pickers.lost();
      for (final file in files) {
        await _add('photo', file);
      }
    } on Exception {
      // Nothing to restore on this system
    }
    // A photo the camera returned after a restart is saved above first
    await _pickerCache.sweep(olderThan: opened);
  }

  Future<void> _add(String type, PickedFile? file) async {
    if (file == null) return;
    if (!mounted) return _pickerCache.discard(file.path);
    final saved = await _queue.addPicked(
      widget.taskId,
      type,
      file.name,
      file.size,
      file.bytes,
      pickerCopy: file.path,
    );
    if (!saved && mounted) {
      showMessage(context, '"${file.name}" is larger than 10 MB.');
    }
  }

  Future<void> _pick(Future<void> Function(FilePickers pickers) work) async {
    try {
      await work(ref.read(filePickersProvider));
    } on PlatformException {
      if (mounted) showMessage(context, 'The file could not be opened.');
    } on Exception {
      if (mounted) showMessage(context, 'The file could not be saved.');
    }
  }

  Future<void> _write(String type) async {
    final result = await showModalBottomSheet<(String, bool)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ContentSheet(type: type),
    );
    if (result == null) return;
    await _queue.addContent(
      widget.taskId,
      type,
      result.$1,
      testingAuthorized: result.$2,
    );
  }

  @override
  Widget build(BuildContext context) {
    final overview = ref
        .watch(documentProvider(overviewPath(widget.taskId)))
        .data;
    final drafts = ref.watch(draftsProvider(widget.taskId)).value ?? const [];
    final usage = ref.watch(profileProvider)?['usage'] as Json?;
    final criteria = ((overview?['criteria'] as Json?)?['criteria'] as List?)
        ?.cast<Json>();
    final evidence = ((overview?['evidence'] as List?) ?? const [])
        .cast<Json>()
        .where((item) => item['deleted'] != true);
    final hints = [
      for (final item in criteria ?? const <Json>[])
        if ((item['evidenceHint'] as String? ?? '').isNotEmpty)
          item['evidenceHint'] as String,
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Add evidence')),
      body: PageBody(
        children: [
          if (hints.isNotEmpty) ...[
            const SectionTitle('What helps here'),
            for (final hint in hints)
              Padding(
                padding: const EdgeInsets.only(bottom: Spacing.xs),
                child: Text(hint, style: context.text.bodyLarge),
              ),
            const SizedBox(height: Spacing.sm),
          ],
          for (final (icon, title, text, action) in [
            (
              Icons.photo_camera_outlined,
              'Take a photo',
              'Uses the camera app',
              () => _pick((p) async => _add('photo', await p.camera())),
            ),
            (
              Icons.screenshot_outlined,
              'Choose images',
              'PNG, JPEG or WebP, up to 10 MB each',
              () => _pick((p) async {
                for (final file in await p.gallery()) {
                  await _add('screenshot', file);
                }
              }),
            ),
            (
              Icons.description_outlined,
              'Choose a document',
              'PDF, text or Markdown, up to 10 MB',
              () => _pick((p) async => _add('document', await p.document())),
            ),
            (
              Icons.notes,
              'Write or paste text',
              'Up to 20,000 characters',
              () => _write('text'),
            ),
            (
              Icons.language,
              'Website',
              'A public address you may test',
              () => _write('website'),
            ),
            (
              Icons.commit,
              'GitHub commit',
              'The address of one commit',
              () => _write('github_commit'),
            ),
            (
              Icons.source_outlined,
              'GitHub repository',
              'For criteria about activity',
              () => _write('github_repository'),
            ),
          ])
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(icon),
              title: Text(title),
              subtitle: Text(text),
              trailing: const Icon(Icons.chevron_right),
              onTap: action,
            ),
          if (usage != null) ...[
            const SizedBox(height: Spacing.sm),
            Muted(
              'Storage: ${formatBytes(usage['storageBytes'] as num)} of '
              '${formatBytes(usage['storageLimitBytes'] as num)} used',
            ),
          ],
          if (drafts.isNotEmpty || evidence.isNotEmpty) ...[
            const SectionTitle('Added'),
            for (final draft in drafts) DraftTile(draft),
            for (final item in evidence)
              EvidenceTile(item: item, taskId: widget.taskId),
            const SizedBox(height: Spacing.md),
            FilledButton(
              onPressed: () => context.pop(),
              child: const Text('Done'),
            ),
          ],
        ],
      ),
    );
  }
}

class _ContentSheet extends StatefulWidget {
  const _ContentSheet({required this.type});

  final String type;

  @override
  State<_ContentSheet> createState() => _ContentSheetState();
}

class _ContentSheetState extends State<_ContentSheet> {
  final _form = GlobalKey<FormState>();
  final _content = TextEditingController();
  bool _authorized = false;

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isText = widget.type == 'text';
    final isWebsite = widget.type == 'website';
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        Spacing.lg,
        Spacing.lg,
        Spacing.lg,
        Spacing.lg + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              evidenceTypeLabels[widget.type]!,
              style: context.text.headlineSmall,
            ),
            const SizedBox(height: Spacing.md),
            TextFormField(
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              controller: _content,
              autofocus: true,
              minLines: isText ? 5 : 1,
              maxLines: isText ? 12 : 1,
              maxLength: isText ? 20000 : 2048,
              keyboardType: isText
                  ? TextInputType.multiline
                  : TextInputType.url,
              autocorrect: isText,
              decoration: InputDecoration(
                labelText: isText ? 'Text' : 'Address',
                alignLabelWithHint: true,
              ),
              validator: (value) => isText
                  ? (value ?? '').trim().isEmpty
                        ? 'Enter some text.'
                        : null
                  : checkAddress(widget.type, value ?? ''),
            ),
            if (isWebsite)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _authorized,
                onChanged: (value) =>
                    setState(() => _authorized = value ?? false),
                title: const Text('I own this website or may test it'),
                subtitle: const Text(
                  'Allows the server to press buttons and fill in forms. '
                  'Without this, the page is only read.',
                ),
              ),
            const SizedBox(height: Spacing.md),
            FilledButton(
              onPressed: () {
                if (!_form.currentState!.validate()) return;
                Navigator.pop(context, (_content.text.trim(), _authorized));
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
  }
}

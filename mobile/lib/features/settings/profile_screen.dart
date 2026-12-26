import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/evidence_queue.dart';
import '../../core/data/sync_controller.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/network/api_client.dart';
import '../../core/notifications/push.dart';
import '../../core/session/session_controller.dart';
import '../auth/setup_screen.dart';
import 'settings_screen.dart';
import 'timezone_picker.dart';

// Local copies are removed, so the next person on this phone finds nothing
Future<void> leaveAccount(WidgetRef ref) async {
  final sessions = ref.read(sessionProvider.notifier);
  final queue = ref.read(evidenceQueueProvider.notifier);
  try {
    await ref
        .read(pushServiceProvider)
        .unregister()
        .timeout(const Duration(seconds: 5));
  } on Exception {
    // Signing out must also work without a connection
  }
  await queue.clear();
  await sessions.signOut();
}

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  Future<void> _rename(BuildContext context, WidgetRef ref, String name) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _TextDialog(
        title: 'Change name',
        fields: const [('Name', false)],
        start: name,
        action: 'Save',
      ),
    );
    if (result == null || !context.mounted) return;
    await updateProfile(ref, {'displayName': result});
  }

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    final unsent = await ref.read(taskStoreProvider).countUnsent();
    if (!context.mounted) return;
    final sure = await confirm(
      context,
      title: 'Sign out?',
      text: unsent == 0
          ? 'Your tasks stay in your account.'
          : '${plural(unsent, 'change')} on this phone did not reach the '
                'server yet and will be lost.',
      action: 'Sign out',
      destructive: unsent > 0,
    );
    if (sure) await leaveAccount(ref);
  }

  Future<void> _changePassword(BuildContext context, WidgetRef ref) async {
    final done = await showDialog<bool>(
      context: context,
      builder: (_) => _PasswordDialog(
        title: 'Change password',
        withNew: true,
        action: 'Change',
        onSubmit: (current, next) =>
            ref.read(sessionProvider.notifier).changePassword(current, next),
      ),
    );
    if ((done ?? false) && context.mounted) {
      showMessage(context, 'Your password was changed.');
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final sure = await confirm(
      context,
      title: 'Delete your account?',
      text:
          'Your tasks, evidence, results and settings are deleted for good. '
          'This cannot be undone.',
      action: 'Continue',
      destructive: true,
    );
    if (!sure || !context.mounted) return;
    final sessions = ref.read(sessionProvider.notifier);
    final api = ref.read(accountApiProvider);
    final done = await showDialog<bool>(
      context: context,
      builder: (_) => _PasswordDialog(
        title: 'Enter your password',
        action: 'Delete account',
        onSubmit: (password, _) async {
          await sessions.confirmPassword(password);
          await api.send('POST', '/me/delete', body: {'confirm': 'DELETE'});
        },
      ),
    );
    if (done ?? false) await leaveAccount(ref);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider);
    final email = ref.watch(
      sessionProvider.select((session) => session.value?.email),
    );
    final name = profile?['displayName'] as String? ?? '';
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: PageBody(
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Name'),
            subtitle: Text(name.isEmpty ? 'Not loaded' : name),
            trailing: const Icon(Icons.edit_outlined),
            enabled: profile != null,
            onTap: () async {
              try {
                await _rename(context, ref, name);
              } on ApiFailure catch (failure) {
                if (context.mounted) showMessage(context, failure.message);
              }
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Email'),
            subtitle: Text(email ?? ''),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Time zone'),
            subtitle: Text(profile?['timezone'] as String? ?? 'Not loaded'),
            trailing: const Icon(Icons.edit_outlined),
            enabled: profile != null,
            onTap: () async {
              final zone = await pickTimezone(
                context,
                profile?['timezone'] as String?,
              );
              if (zone == null || !context.mounted) return;
              try {
                await _applyTimezone(context, ref, profile, zone);
              } on ApiFailure catch (failure) {
                if (context.mounted) showMessage(context, failure.message);
              }
            },
          ),
          ActionButton(
            label: 'Use the time zone of this phone',
            outlined: true,
            enabled: profile != null,
            onPressed: () => _usePhoneTimezone(context, ref, profile),
          ),
          const SizedBox(height: Spacing.lg),
          OutlinedButton(
            onPressed: () => _changePassword(context, ref),
            child: const Text('Change password'),
          ),
          const SizedBox(height: Spacing.sm),
          OutlinedButton(
            onPressed: () => _signOut(context, ref),
            child: const Text('Sign out'),
          ),
          const SizedBox(height: Spacing.xl),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: context.colors.error,
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: () => _delete(context, ref),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
  }
}

// Every outcome is reported, because the zone usually stays the same
Future<void> _usePhoneTimezone(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic>? profile,
) async {
  final zone = await ref.read(phoneTimezoneProvider)();
  if (!context.mounted) return;
  if (zone == null || zone.isEmpty) {
    showMessage(
      context,
      'The time zone of this phone could not be read. Your time zone was not changed.',
    );
    return;
  }
  await _applyTimezone(
    context,
    ref,
    profile,
    zone,
    same: 'Already set to $zone, the time zone of this phone.',
  );
}

Future<void> _applyTimezone(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic>? profile,
  String zone, {
  String? same,
}) async {
  if (zone == profile?['timezone']) {
    showMessage(context, same ?? 'Your time zone is already $zone.');
    return;
  }
  await updateProfile(ref, {'timezone': zone});
  if (context.mounted) showMessage(context, 'Time zone changed to $zone.');
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.fields,
    required this.start,
    required this.action,
  });

  final String title;
  final List<(String, bool)> fields;
  final String start;
  final String action;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _text = TextEditingController(text: widget.start);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _text,
      autofocus: true,
      maxLength: 80,
      textCapitalization: TextCapitalization.words,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(labelText: widget.fields.first.$1),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _text.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, _text.text.trim()),
        child: Text(widget.action),
      ),
    ],
  );
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({
    required this.title,
    required this.action,
    required this.onSubmit,
    this.withNew = false,
  });

  final String title;
  final String action;
  final bool withNew;
  final Future<void> Function(String current, String next) onSubmit;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  String? _problem;
  bool _busy = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await widget.onSubmit(_current.text, _next.text);
      if (mounted) Navigator.pop(context, true);
    } on ApiFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _problem = failure.code == 'invalid_credentials'
            ? 'The password is not correct.'
            : failure.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready =
        _current.text.isNotEmpty && (!widget.withNew || _next.text.length >= 8);
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _current,
            autofocus: true,
            obscureText: true,
            enabled: !_busy,
            onChanged: (_) => setState(() {}),
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: widget.withNew ? 'Current password' : 'Password',
              errorText: _problem,
              errorMaxLines: 3,
            ),
          ),
          if (widget.withNew) ...[
            const SizedBox(height: Spacing.md),
            TextField(
              controller: _next,
              obscureText: true,
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              autofillHints: const [AutofillHints.newPassword],
              decoration: const InputDecoration(
                labelText: 'New password',
                helperText: 'At least 8 characters',
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy || !ready ? null : _submit,
          child: Text(_busy ? 'Working' : widget.action),
        ),
      ],
    );
  }
}

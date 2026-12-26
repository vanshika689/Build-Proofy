import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/task_store.dart';
import '../../core/data/update_notice.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/network/api_client.dart';
import '../../core/session/session_controller.dart';

class GithubScreen extends ConsumerStatefulWidget {
  const GithubScreen({
    super.key,
    this.code,
    this.state,
    this.cancelled = false,
  });

  final String? code;
  final String? state;
  final bool cancelled;

  @override
  ConsumerState<GithubScreen> createState() => _GithubScreenState();
}

class _GithubScreenState extends ConsumerState<GithubScreen> {
  bool _private = false;
  bool _finishing = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _return();
  }

  @override
  void didUpdateWidget(GithubScreen old) {
    super.didUpdateWidget(old);
    if (widget.code != old.code || widget.cancelled != old.cancelled) _return();
  }

  void _return() {
    if (widget.cancelled) _problem = 'Linking was cancelled.';
    final code = widget.code;
    final state = widget.state;
    if (code != null && state != null) unawaited(_finish(code, state));
  }

  Future<void> _finish(String code, String state) async {
    _finishing = true;
    _problem = null;
    final profile = ref.read(documentProvider(profilePath).notifier);
    try {
      await ref
          .read(accountApiProvider)
          .send('POST', '/github/finish', body: {'code': code, 'state': state});
      await profile.refresh();
    } on ApiFailure catch (failure) {
      _problem = failure.message;
    }
    if (mounted) setState(() => _finishing = false);
  }

  Future<void> _start() async {
    final answer = await ref
        .read(accountApiProvider)
        .send('POST', '/github/start', body: {'includePrivate': _private});
    final address = Uri.parse(answer['url'] as String);
    if (address.scheme != 'https' || address.host != 'github.com') {
      throw const ApiFailure(ApiFailureKind.serverError);
    }
    final opened = await ref.read(openLinkProvider)(address);
    if (!opened && mounted) {
      showMessage(context, 'No browser could be opened.');
    }
  }

  Future<void> _unlink() async {
    final sure = await confirm(
      context,
      title: 'Unlink GitHub?',
      text: 'Checks that need your account stop working.',
      action: 'Unlink',
    );
    if (!sure || !mounted) return;
    final profile = ref.read(documentProvider(profilePath).notifier);
    final result = await ref.read(accountApiProvider).send('DELETE', '/github');
    await profile.refresh();
    if (mounted && result['revoked'] != true) {
      showMessage(
        context,
        'Unlinked here. You can also remove the access in your GitHub '
        'settings under Applications.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider);
    final github = profile?['github'] as Json?;
    final available = (profile?['features'] as Json?)?['github'] == true;
    return PopScope(
      canPop: context.canPop(),
      onPopInvokedWithResult: (left, _) {
        if (!left) context.go('/today');
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('GitHub'),
          // The app can be opened directly on this page
          leading: context.canPop()
              ? null
              : BackButton(onPressed: () => context.go('/today')),
        ),
        body: PageBody(
          children: [
            if (_finishing)
              const LoadingNotice(label: 'Linking your account')
            else if (github != null) ...[
              Text(
                'Linked as ${github['login']}',
                style: context.text.headlineSmall,
              ),
              const SizedBox(height: Spacing.sm),
              Muted(
                github['includesPrivate'] == true
                    ? 'Private repositories are included.'
                    : 'Only public repositories can be checked.',
              ),
              const SizedBox(height: Spacing.lg),
              ActionButton(label: 'Unlink', outlined: true, onPressed: _unlink),
            ] else ...[
              Text('Link your account', style: context.text.headlineSmall),
              const SizedBox(height: Spacing.sm),
              const Text(
                'Linking lets a verification confirm that a commit is yours. '
                'Public commits can be checked without it.',
              ),
              const SizedBox(height: Spacing.md),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Include private repositories'),
                subtitle: const Text(
                  'GitHub has no read-only permission for this. It also allows '
                  'writing, which Build Proof never does.',
                ),
                value: _private,
                onChanged: (value) => setState(() => _private = value),
              ),
              const SizedBox(height: Spacing.md),
              ActionButton(
                label: 'Continue on GitHub',
                enabled: available,
                onPressed: _start,
              ),
              if (profile != null && !available) ...[
                const SizedBox(height: Spacing.sm),
                const Muted('Linking is not set up on this server.'),
              ],
            ],
            if (_problem != null) ...[
              const SizedBox(height: Spacing.md),
              Text(_problem!, style: TextStyle(color: context.colors.error)),
            ],
          ],
        ),
      ),
    );
  }
}

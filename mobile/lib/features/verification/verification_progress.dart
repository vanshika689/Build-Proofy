import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/sync_controller.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/session/session_controller.dart';

// Follows a running verification while this screen is visible. The work
// itself continues on the server when the app is closed
class VerificationProgress extends ConsumerStatefulWidget {
  const VerificationProgress({
    super.key,
    required this.taskId,
    required this.job,
  });

  final String taskId;
  final Json job;

  @override
  ConsumerState<VerificationProgress> createState() =>
      _VerificationProgressState();
}

class _VerificationProgressState extends ConsumerState<VerificationProgress> {
  static const _stages = [
    ('queued', 'Waiting for its turn'),
    ('validation', 'Reading the evidence'),
    ('authenticity', 'Comparing with earlier evidence'),
    ('semantic', 'Checking each criterion'),
    ('decision', 'Deciding'),
  ];

  Timer? _timer;
  int _checks = 0;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _schedule();
    _lifecycle = AppLifecycleListener(
      onHide: () => _timer?.cancel(),
      onShow: () {
        _checks = 0;
        unawaited(_check());
      },
    );
  }

  // A new stage or a retry is followed closely again
  @override
  void didUpdateWidget(VerificationProgress old) {
    super.didUpdateWidget(old);
    String state(Json job) =>
        '${job['id']} ${job['status']} ${job['stage']} ${job['waitingReason']}';
    if (state(old.job) != state(widget.job)) _checks = 0;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  // Slows down, because some jobs wait until the next day
  void _schedule() {
    _timer?.cancel();
    final seconds = switch (_checks) {
      < 10 => 3,
      < 40 => 10,
      _ => 60,
    };
    _timer = Timer(Duration(seconds: seconds), _check);
  }

  Future<void> _check() async {
    _checks++;
    final overview = ref.read(
      documentProvider(overviewPath(widget.taskId)).notifier,
    );
    final sync = ref.read(syncProvider.notifier);
    final profile = ref.read(documentProvider(profilePath).notifier);
    Json? data;
    try {
      data = await overview.refresh();
    } on Exception catch (error) {
      debugPrint('Verification status not read: ${error.runtimeType}');
    }
    if (!mounted) return;
    // No answer, or another refresh at the same time, says nothing about the
    // job, so it is followed until an answer shows that it has ended
    if (data != null && data['job'] == null) {
      await sync.sync();
      await profile.refresh();
    } else {
      _schedule();
    }
  }

  Future<void> _cancel() async {
    final overview = ref.read(
      documentProvider(overviewPath(widget.taskId)).notifier,
    );
    final sync = ref.read(syncProvider.notifier);
    await ref
        .read(accountApiProvider)
        .send('POST', '/verifications/${widget.job['id']}/cancel');
    await overview.refresh();
    await sync.sync();
  }

  @override
  Widget build(BuildContext context) {
    final current = _stages.indexWhere(
      (stage) => stage.$1 == widget.job['stage'],
    );
    final later = readTime(widget.job['expectedAfter']);
    final waiting = switch (widget.job['waitingReason']) {
      'quota' =>
        'The free daily allowance for AI checks is used up. Your evidence '
            'is saved, and the verification continues by itself after the '
            'reset.',
      'provider_unavailable' =>
        'The analysis service is not answering. This continues by itself.',
      'server_busy' =>
        'A step of the verification failed. It is tried again by itself, '
            'and your evidence is kept.',
      _ => null,
    };
    return Panel(
      color: context.colors.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              widget.job['kind'] == 'appeal'
                  ? 'Reviewing your appeal'
                  : 'Verifying',
              style: context.text.titleMedium,
            ),
          ),
          const SizedBox(height: Spacing.sm),
          if (waiting != null) ...[
            Text(waiting, style: context.text.bodyMedium),
            if (later != null) Muted('Next try: ${formatMoment(later)}'),
          ] else ...[
            for (final (index, (_, label)) in _stages.indexed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
                child: Row(
                  children: [
                    SizedBox.square(
                      dimension: 20,
                      child: index == current
                          ? const CircularProgressIndicator(strokeWidth: 2)
                          : Icon(
                              index < current
                                  ? Icons.check
                                  : Icons.circle_outlined,
                              size: 18,
                              color: index < current
                                  ? context.colors.primary
                                  : context.colors.outlineVariant,
                            ),
                    ),
                    const SizedBox(width: Spacing.md),
                    Expanded(
                      child: Text(
                        label,
                        style: context.text.bodyMedium?.copyWith(
                          color: index > current
                              ? context.colors.onSurfaceVariant
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: Spacing.sm),
          const Muted('You can close the app. The result will be here.'),
          const SizedBox(height: Spacing.sm),
          ActionButton(
            label: 'Cancel verification',
            outlined: true,
            onPressed: _cancel,
          ),
        ],
      ),
    );
  }
}

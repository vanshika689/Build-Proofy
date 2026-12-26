import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/notifications/reminders.dart';
import '../../core/session/session_controller.dart';
import '../settings/privacy.dart';

// The zone decides when a day starts in reminders and statistics
final phoneTimezoneProvider = Provider<Future<String?> Function()>(
  (ref) => () async {
    try {
      return (await FlutterTimezone.getLocalTimezone()).identifier;
    } on Exception {
      return null;
    }
  },
);

// Shown once after the first sign-in
class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key});

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  bool _analysis = false;
  bool _reminders = true;

  Future<void> _finish() async {
    final profile = ref.read(documentProvider(profilePath).notifier);
    final timezone = await ref.read(phoneTimezoneProvider)();
    if (_reminders) {
      await ref.read(reminderServiceProvider).requestPermission();
    }
    if (_analysis && mounted) await saveConsent(ref, granted: true);
    if (!mounted) return;
    final saved = await ref
        .read(accountApiProvider)
        .send(
          'PATCH',
          '/me',
          body: {
            'timezone': ?timezone,
            'notifyReminders': _reminders,
            'onboardingCompleted': true,
          },
        );
    await profile.replace(saved);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: PageBody(
        children: [
          const SizedBox(height: Spacing.lg),
          Text('Two choices', style: context.text.displaySmall),
          const SizedBox(height: Spacing.sm),
          const Muted('You can change both in Settings at any time.'),
          const SizedBox(height: Spacing.lg),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Analyse my evidence'),
                  value: _analysis,
                  onChanged: (value) => setState(() => _analysis = value),
                ),
                const Muted(
                  'Suggests criteria and reviews evidence with a hosted model. '
                  'Task texts and the evidence you submit are sent to it. '
                  'Without this, only automatic checks work.',
                ),
                TextButton(
                  onPressed: () => context.push('/privacy'),
                  child: const Text('What is sent, and to whom'),
                ),
              ],
            ),
          ),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Remind me'),
                  value: _reminders,
                  onChanged: (value) => setState(() => _reminders = value),
                ),
                const Muted(
                  'Reminders come from this phone and work offline. Android '
                  'asks for permission.',
                ),
              ],
            ),
          ),
          const SizedBox(height: Spacing.md),
          ActionButton(label: 'Continue', onPressed: _finish),
        ],
      ),
    ),
  );
}

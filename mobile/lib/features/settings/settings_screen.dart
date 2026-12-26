import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/task_store.dart';
import '../../core/data/update_notice.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/format.dart';
import '../../core/network/api_client.dart';
import '../../core/notifications/push.dart';
import '../../core/notifications/reminders.dart';
import '../../core/providers.dart';
import '../../core/session/session_controller.dart';
import 'privacy.dart';

Future<void> updateProfile(WidgetRef ref, Json changes) async {
  final profile = ref.read(documentProvider(profilePath).notifier);
  final saved = await ref
      .read(accountApiProvider)
      .send('PATCH', '/me', body: changes);
  await profile.replace(saved);
}

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final document = ref.watch(documentProvider(profilePath));
    final profile = document.data;
    final version = ref.watch(appVersionProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: PageBody(
        onRefresh: ref.read(documentProvider(profilePath).notifier).refresh,
        children: [
          const UpdateNotice(),
          _Link(
            icon: Icons.person_outline,
            title: 'Profile',
            text: profile?['displayName'] as String?,
            path: '/profile',
          ),
          const _Link(
            icon: Icons.label_outline,
            title: 'Categories and tags',
            path: '/labels',
          ),
          const _Link(
            icon: Icons.history,
            title: 'Verification history',
            path: '/history',
          ),
          const SectionTitle('Appearance'),
          const ThemePicker(),
          if (profile != null)
            _AccountSettings(profile: profile)
          else if (document.failure != null)
            StateNotice(
              title: 'More settings need a connection',
              text: document.failure!.message,
              action: 'Try again',
              onAction: ref
                  .read(documentProvider(profilePath).notifier)
                  .refresh,
            )
          else
            const LoadingNotice(),
          const SectionTitle('About'),
          const _Link(
            icon: Icons.policy_outlined,
            title: 'Privacy policy',
            path: '/privacy',
          ),
          const _Link(
            icon: Icons.dns_outlined,
            title: 'Service status',
            path: '/server',
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.info_outline),
            title: const Text('Version and licences'),
            subtitle: Text('${version.name} (${version.build})'),
            onTap: () => showLicensePage(
              context: context,
              applicationName: 'Build Proof',
              applicationVersion: version.name,
            ),
          ),
        ],
      ),
    );
  }
}

class ThemePicker extends ConsumerWidget {
  const ThemePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      SegmentedButton<ThemeMode>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(
            value: ThemeMode.system,
            label: FittedBox(child: Text('System')),
          ),
          ButtonSegment(
            value: ThemeMode.light,
            label: FittedBox(child: Text('Light')),
          ),
          ButtonSegment(
            value: ThemeMode.dark,
            label: FittedBox(child: Text('Dark')),
          ),
        ],
        selected: {ref.watch(themeModeProvider)},
        onSelectionChanged: (choice) =>
            ref.read(themeModeProvider.notifier).select(choice.single),
      );
}

class _Link extends StatelessWidget {
  const _Link({
    required this.icon,
    required this.title,
    required this.path,
    this.text,
  });

  final IconData icon;
  final String title;
  final String? text;
  final String path;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(title),
    subtitle: text == null ? null : Text(text!),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => context.push(path),
  );
}

class _AccountSettings extends ConsumerStatefulWidget {
  const _AccountSettings({required this.profile});

  final Json profile;

  @override
  ConsumerState<_AccountSettings> createState() => _AccountSettingsState();
}

class _AccountSettingsState extends ConsumerState<_AccountSettings> {
  bool _saving = false;

  Future<void> _run(Future<void> Function() work) async {
    setState(() => _saving = true);
    try {
      await work();
    } on ApiFailure catch (failure) {
      if (mounted) showMessage(context, failure.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _set(String name, Object value) =>
      _run(() => updateProfile(ref, {name: value}));

  Future<void> _allowNotifications(String name, bool value) async {
    if (value) {
      final allowed = await ref
          .read(reminderServiceProvider)
          .requestPermission();
      if (!mounted) return;
      if (!allowed) {
        showMessage(
          context,
          'Allow notifications for Build Proof in the Android settings.',
        );
      }
      await ref.read(pushServiceProvider).register();
      if (!mounted) return;
    }
    await _set(name, value);
  }

  @override
  Widget build(BuildContext context) {
    final preferences = widget.profile['preferences'] as Json;
    final features = widget.profile['features'] as Json;
    final usage = widget.profile['usage'] as Json;
    final github = widget.profile['github'] as Json?;
    final consent = consentGranted(widget.profile);
    final notifications = preferences['notificationsEnabled'] as bool;

    Widget toggle(
      String title,
      String name, {
      String? text,
      bool enabled = true,
      bool notification = false,
    }) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: text == null ? null : Text(text),
      value: preferences[name] as bool,
      onChanged: _saving || !enabled
          ? null
          : (value) => notification
                ? _allowNotifications(name, value)
                : _set(name, value),
    );

    Widget choice<T extends Object>(
      String label,
      String name,
      Map<T, String> options, {
      bool enabled = true,
    }) {
      final value = preferences[name] as T;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
        child: DropdownButtonFormField<T>(
          key: ValueKey('$name $value'),
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: [
            for (final MapEntry(:key, :value) in options.entries)
              DropdownMenuItem(value: key, child: Text(value)),
            // A value set elsewhere is kept
            if (!options.containsKey(value))
              DropdownMenuItem(value: value, child: Text('$value')),
          ],
          onChanged: _saving || !enabled
              ? null
              : (next) => next == null ? null : _set(name, next),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Notifications'),
        toggle('Notifications', 'notificationsEnabled', notification: true),
        toggle(
          'Reminders and deadlines',
          'notifyReminders',
          enabled: notifications,
          notification: true,
        ),
        toggle(
          'Finished verifications',
          'notifyVerification',
          enabled: notifications,
        ),
        toggle('Appeals', 'notifyAppeals', enabled: notifications),
        if (features['push'] != true ||
            !ref.watch(pushServiceProvider).available)
          const Muted(
            'Messages while the app is closed are not set up for this version. '
            'Results appear when you open the app. Reminders work normally.',
          ),
        choice('Remind me before the due date', 'reminderLeadMinutes', const {
          0: 'At the due time',
          15: '15 minutes before',
          60: '1 hour before',
          180: '3 hours before',
          1440: '1 day before',
        }, enabled: notifications),
        _DailySummarySetting(enabled: notifications),
        const SectionTitle('Feedback'),
        choice('Tone of feedback', 'feedbackStyle', const {
          'supportive': 'Supportive',
          'direct': 'Direct',
          'humorous': 'Humorous',
          'professional': 'Professional',
        }),
        toggle(
          'Planning questions',
          'challengesEnabled',
          text: 'One optional question after a result that is not met yet',
        ),
        const SectionTitle('Analysis and privacy'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Analyse my evidence'),
          subtitle: Text(
            features['evidenceAnalysis'] == true
                ? 'Sends tasks and evidence you verify to a hosted model'
                : 'Not available on this server at the moment',
          ),
          value: consent,
          onChanged: _saving
              ? null
              : (value) => _run(() async {
                  if (value) {
                    await askForConsent(context, ref);
                  } else {
                    await saveConsent(ref, granted: false);
                  }
                }),
        ),
        choice('Delete evidence after', 'evidenceRetentionDays', const {
          7: '7 days',
          30: '30 days',
          90: '90 days',
          365: '1 year',
        }),
        _Link(
          icon: Icons.code,
          title: 'GitHub',
          text: github == null ? 'Not linked' : 'Linked as ${github['login']}',
          path: '/github',
        ),
        const SectionTitle('Use today'),
        for (final (label, value) in [
          (
            'Verifications',
            '${usage['verificationsToday']} of ${usage['verificationsPerDay']}',
          ),
          (
            'Suggestions for criteria',
            '${usage['generationsToday']} of ${usage['generationsPerDay']}',
          ),
          (
            'Storage',
            '${formatBytes(usage['storageBytes'] as num)} of '
                '${formatBytes(usage['storageLimitBytes'] as num)}',
          ),
        ])
          LabeledValue(label, value),
      ],
    );
  }
}

class _DailySummarySetting extends ConsumerWidget {
  const _DailySummarySetting({required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(dailySummaryProvider);
    final controller = ref.read(dailySummaryProvider.notifier);
    final time = TimeOfDay(
      hour: summary.minutes ~/ 60,
      minute: summary.minutes % 60,
    );
    final shown = MaterialLocalizations.of(context).formatTimeOfDay(time);

    Future<void> turn(bool on) async {
      if (on) {
        final allowed = await ref
            .read(reminderServiceProvider)
            .requestPermission();
        if (!allowed && context.mounted) {
          showMessage(
            context,
            'Allow notifications for Build Proof in the Android settings.',
          );
        }
      }
      await controller.setEnabled(on);
    }

    Future<void> pick() async {
      final chosen = await showTimePicker(context: context, initialTime: time);
      if (chosen != null) {
        await controller.setMinutes(chosen.hour * 60 + chosen.minute);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Daily summary'),
          subtitle: Text('At $shown, what is due that day on this phone'),
          value: summary.enabled,
          onChanged: enabled ? turn : null,
        ),
        if (summary.enabled)
          ListTile(
            contentPadding: EdgeInsets.zero,
            enabled: enabled,
            title: const Text('Summary time'),
            trailing: Text(shown),
            onTap: pick,
          ),
      ],
    );
  }
}

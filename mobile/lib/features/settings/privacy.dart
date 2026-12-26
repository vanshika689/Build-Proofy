import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/documents.dart';
import '../../core/data/task_store.dart';
import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/session/session_controller.dart';

// Same text and version as the server publishes in publicPages.js
const policyVersion = '2026-12';

const policySections = [
  (
    'What is stored',
    'Your email address, display name, time zone and settings. Your tasks, '
        'criteria, evidence, verification results, appeals and answers to '
        'challenges. If you link GitHub, your GitHub name, account number and '
        'an encrypted access token. If you allow notifications, an identifier '
        'of your phone for messages.',
  ),
  (
    'How evidence is analysed',
    'Only after you agree. When you generate criteria, the title and '
        'description of the task are sent to a hosted model. When you verify a '
        'task, its criteria and the submitted evidence are sent too: text, the '
        'content of documents, and smaller copies of images without their '
        'metadata. The server also reads image metadata, but never location '
        'data. You can withdraw your consent in Settings at any time. Your '
        'tasks stay, and analysis stops. Automatic checks, such as counting '
        'words or opening a website you submitted, run on the server without '
        'the model and need no consent.',
  ),
  (
    'Who processes the data',
    'Supabase stores accounts, the database and files. Render runs the '
        'server. Cloudflare runs the hosted model and the browser that tests '
        'websites. Google Firebase delivers notifications, which never contain '
        'task titles or evidence. GitHub is asked about commits and '
        'repositories you submit. Websites you submit receive a visit from the '
        'server. These companies may process data outside your country.',
  ),
  (
    'Who can see it',
    'Only you can see your tasks and evidence in the app. Files are private '
        'and are opened through links that expire after five minutes. The '
        'operator of this service can technically access the database, and '
        'uses that only to run and repair it. Nothing is sold or used for '
        'advertising.',
  ),
  (
    'How long it is kept',
    'Evidence is deleted after 90 days unless you choose another period in '
        'Settings. You can delete single items or your whole account at any '
        'time. Written results of earlier verifications stay until you delete '
        'the task, and they can describe what the evidence showed. Deleted '
        'files can take up to a day to disappear from storage, and provider '
        'backups can keep copies for a limited time.',
  ),
  (
    'What not to submit',
    'Do not submit passwords, identity documents, medical or financial '
        'records, or pictures of other people without their permission. Only '
        'submit websites that you own or are allowed to test.',
  ),
  (
    'Limits of the analysis',
    'An assessment can be wrong. Hashes, metadata and analysis cannot prove '
        'that a file is authentic. You can appeal every decision. Nothing in '
        'the app has legal or similar effects for you.',
  ),
  ('Age', 'The service is meant for people aged 16 and over.'),
];

class PrivacyScreen extends StatelessWidget {
  const PrivacyScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Privacy policy')),
    body: PageBody(
      children: [
        const Muted('Version $policyVersion'),
        for (final (title, text) in policySections) ...[
          SectionTitle(title),
          Text(text, style: context.text.bodyLarge),
        ],
      ],
    ),
  );
}

bool consentGranted(Json? profile) =>
    (profile?['consent'] as Json?)?['granted'] == true;

Future<void> saveConsent(WidgetRef ref, {required bool granted}) async {
  final profile = ref.read(documentProvider(profilePath).notifier);
  await ref
      .read(accountApiProvider)
      .send(
        'POST',
        '/me/consent',
        body: {'granted': granted, if (granted) 'version': policyVersion},
      );
  await profile.refresh();
}

// Asks before evidence or a task is analysed for the first time
Future<bool> askForConsent(BuildContext context, WidgetRef ref) async {
  if (consentGranted(ref.read(profileProvider))) return true;
  final agreed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => Padding(
      padding: const EdgeInsets.all(Spacing.lg),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Allow analysis?', style: context.text.headlineSmall),
            const SizedBox(height: Spacing.md),
            Text(policySections[1].$2, style: context.text.bodyLarge),
            const SizedBox(height: Spacing.sm),
            Text(policySections[5].$2, style: context.text.bodyLarge),
            const SizedBox(height: Spacing.lg),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Allow analysis'),
            ),
            const SizedBox(height: Spacing.sm),
            OutlinedButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Not now'),
            ),
          ],
        ),
      ),
    ),
  );
  if (agreed != true) return false;
  await saveConsent(ref, granted: true);
  return true;
}

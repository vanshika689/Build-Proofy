import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../design/app_theme.dart';
import '../design/components.dart';
import '../network/api_client.dart';
import '../providers.dart';
import 'task_store.dart';

typedef OpenLink = Future<bool> Function(Uri address);

// Opens addresses in the browser, never inside the app
final openLinkProvider = Provider<OpenLink>(
  (ref) =>
      (address) => launchUrl(address, mode: LaunchMode.externalApplication),
);

// The newest published version, or null when it is unknown
final latestReleaseProvider = FutureProvider<Json?>((ref) async {
  try {
    final answer = await ref.read(apiClientProvider).getJson('/v1/app/release');
    return answer['release'] as Json?;
  } on ApiFailure {
    return null;
  }
});

// Only download pages of official releases are opened
Uri? releaseAddress(Json? release) {
  final address = Uri.tryParse(release?['url'] as String? ?? '');
  return address?.scheme == 'https' && address?.host == 'github.com'
      ? address
      : null;
}

class UpdateNotice extends ConsumerWidget {
  const UpdateNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final release = ref.watch(latestReleaseProvider).value;
    final address = releaseAddress(release);
    final current = ref.watch(appVersionProvider).build;
    if (address == null || (release!['build'] as int) <= current) {
      return const SizedBox.shrink();
    }
    return Panel(
      color: context.colors.primary,
      onTap: () => ref.read(openLinkProvider)(address),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Version ${release['version']} is available',
              style: context.text.titleMedium,
            ),
          ),
          const Icon(Icons.open_in_new, semanticLabel: 'Opens the browser'),
        ],
      ),
    );
  }
}

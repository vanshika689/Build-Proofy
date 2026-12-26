import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/design/app_theme.dart';
import '../../core/design/proof_seal.dart';
import '../../core/data/update_notice.dart';
import '../../core/providers.dart';
import '../settings/settings_screen.dart';
import 'server_status.dart';
import 'server_status_controller.dart';

class ServerStatusScreen extends ConsumerWidget {
  const ServerStatusScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(serverStatusProvider);
    final view = _StatusView.of(status, context);
    final busy = status is Connecting || status is Waking;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            // Fills the screen and scrolls when the text is enlarged
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Padding(
                    padding: const EdgeInsets.all(Spacing.lg),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Build Proof', style: context.text.titleMedium),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: Spacing.lg,
                          ),
                          child: _StatusDetails(status: status, view: view),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const ThemePicker(),
                            const SizedBox(height: Spacing.md),
                            FilledButton(
                              onPressed: busy
                                  ? null
                                  : ref
                                        .read(serverStatusProvider.notifier)
                                        .connect,
                              child: Text(busy ? 'Checking' : view.action),
                            ),
                            const SizedBox(height: Spacing.sm),
                            if (status is UpdateRequired)
                              const _DownloadButton()
                            else
                              TextButton(
                                onPressed: () => context.canPop()
                                    ? context.pop()
                                    : context.go('/'),
                                child: const Text('Back to the app'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StatusDetails extends StatelessWidget {
  const _StatusDetails({required this.status, required this.view});

  final ServerStatus status;
  final _StatusView view;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ProofSeal(progress: view.progress, color: view.color, mark: view.mark),
        const SizedBox(height: Spacing.lg),
        Semantics(
          liveRegion: true,
          child: Text(view.title, style: context.text.displaySmall),
        ),
        const SizedBox(height: Spacing.md),
        Text(
          view.message,
          style: context.text.bodyLarge?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: Spacing.lg),
        _Facts(status: status),
      ],
    );
  }
}

class _StatusView {
  const _StatusView({
    required this.title,
    required this.message,
    required this.color,
    required this.progress,
    this.mark = SealMark.none,
    this.action = 'Try again',
  });

  factory _StatusView.of(ServerStatus status, BuildContext context) {
    final verdicts = context.verdicts;
    return switch (status) {
      Connecting() => _StatusView(
        title: 'Connecting',
        message: 'Checking that the service is available.',
        color: context.colors.primary,
        progress: 0.04,
      ),
      Waking(:final elapsed) => _StatusView(
        title: 'Waking the server',
        message:
            'It sleeps when nobody is using it. Starting up usually takes '
            'about a minute.',
        color: context.colors.primary,
        progress: elapsed.inSeconds / 90,
      ),
      Ready() => _StatusView(
        title: 'Ready',
        message: 'The server and its database are working.',
        color: verdicts.verified,
        progress: 1,
        mark: SealMark.check,
        action: 'Check again',
      ),
      UpdateRequired() => _StatusView(
        title: 'Update needed',
        message:
            'This version of Build Proof is too old for the server. Install '
            'the latest version to continue.',
        color: verdicts.uncertain,
        progress: 1,
        mark: SealMark.gap,
        action: 'Check again',
      ),
      Disconnected(:final problem) => _StatusView(
        title: switch (problem) {
          ConnectionProblem.noInternet => 'You are offline',
          ConnectionProblem.noResponse => 'No answer',
          ConnectionProblem.insecureConnection => 'Connection not secure',
          ConnectionProblem.rateLimited => 'Too many checks',
          ConnectionProblem.serviceUnavailable => 'Service unavailable',
        },
        message: switch (problem) {
          ConnectionProblem.noInternet =>
            'Turn on Wi-Fi or mobile data. The app reconnects by itself.',
          ConnectionProblem.noResponse =>
            'The server did not respond in time. Check your connection. The '
                'app keeps trying while it is open.',
          ConnectionProblem.insecureConnection =>
            'A secure connection could not be made. Check the date on your '
                'phone, or try another network.',
          ConnectionProblem.rateLimited =>
            'The app checks again by itself in a minute.',
          ConnectionProblem.serviceUnavailable =>
            'The server is running but cannot reach its data. The app keeps '
                'trying while it is open.',
        },
        color: problem == ConnectionProblem.rateLimited
            ? verdicts.uncertain
            : verdicts.rejected,
        progress: 0,
        mark: SealMark.gap,
      ),
    };
  }

  final String title;
  final String message;
  final Color color;
  final double progress;
  final SealMark mark;
  final String action;
}

class _Facts extends ConsumerWidget {
  const _Facts({required this.status});

  final ServerStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(appVersionProvider);
    final info = switch (status) {
      Ready(:final info) || UpdateRequired(:final info) => info,
      _ => null,
    };
    final facts = [
      ('App', '${version.name} (${version.build})'),
      if (info != null) ('Server', info.version),
      if (status case Waking(:final elapsed))
        ('Waiting', '${elapsed.inSeconds} s'),
    ];
    return Column(
      children: [
        for (final (label, value) in facts) ...[
          const Divider(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Spacing.sm + 2),
            child: Row(
              children: [
                Expanded(child: Text(label, style: context.text.bodyMedium)),
                Text(value, style: context.text.labelMedium),
              ],
            ),
          ),
        ],
        const Divider(),
      ],
    );
  }
}

class _DownloadButton extends ConsumerWidget {
  const _DownloadButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final address = releaseAddress(ref.watch(latestReleaseProvider).value);
    return TextButton(
      onPressed: address == null
          ? null
          : () => ref.read(openLinkProvider)(address),
      child: const Text('Download the latest version'),
    );
  }
}

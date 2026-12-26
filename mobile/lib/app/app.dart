import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/data/evidence_queue.dart';
import '../core/data/sync_controller.dart';
import '../core/design/app_theme.dart';
import '../core/design/proof_seal.dart';
import '../core/providers.dart';
import '../features/server_status/server_status.dart';
import '../features/server_status/server_status_controller.dart';
import 'router.dart';

class BuildProofApp extends ConsumerWidget {
  const BuildProofApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Sync and uploads run on every page
    ref
      ..listen(syncProvider, (_, _) {})
      ..listen(evidenceQueueProvider, (_, _) {})
      ..listen(serverStatusProvider, (before, now) {
        if (now is Ready && before is! Ready) {
          unawaited(ref.read(syncProvider.notifier).sync());
        }
      });
    return MaterialApp.router(
      title: 'Build Proof',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ref.watch(themeModeProvider),
      routerConfig: ref.watch(routerProvider),
    );
  }
}

// Shown when the app was built without a usable server address
class InvalidBuildApp extends StatelessWidget {
  const InvalidBuildApp({super.key, required this.reason});

  final String reason;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Build Proof',
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light,
    darkTheme: AppTheme.dark,
    home: Builder(
      builder: (context) => Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Spacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: Spacing.xl),
                ProofSeal(
                  progress: 0,
                  color: context.verdicts.rejected,
                  mark: SealMark.gap,
                ),
                const SizedBox(height: Spacing.lg),
                Text('This build cannot run', style: context.text.displaySmall),
                const SizedBox(height: Spacing.md),
                Text(
                  '$reason Install the latest official version of Build Proof.',
                  style: context.text.bodyLarge,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

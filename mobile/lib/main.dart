import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'app/early_links.dart';
import 'app/router.dart';
import 'app/shell.dart';
import 'core/config/app_config.dart';
import 'core/data/documents.dart';
import 'core/data/sync_controller.dart';
import 'core/notifications/push.dart';
import 'core/notifications/reminders.dart';
import 'core/providers.dart';
import 'core/session/session_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final links = EarlyLinks();
  LicenseRegistry.addLicense(_fontLicenses);

  final AppConfig config;
  try {
    config = AppConfig.fromBuild();
  } on ConfigException catch (error) {
    runApp(InvalidBuildApp(reason: error.message));
    return;
  }

  final preferences = await SharedPreferences.getInstance();
  final package = await PackageInfo.fromPlatform();
  final container = ProviderContainer(
    overrides: [
      appConfigProvider.overrideWithValue(config),
      preferencesProvider.overrideWithValue(preferences),
      appVersionProvider.overrideWithValue(
        AppVersion(
          name: package.version,
          build: int.tryParse(package.buildNumber) ?? 1,
        ),
      ),
    ],
  );
  // Known before the first page, so a link that opened the app is kept
  try {
    await container.read(sessionProvider.future);
  } on Exception {
    // Without a readable session the app starts signed out
  }
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const BuildProofApp(),
    ),
  );
  links.handOverTo(container.read(routerProvider));
  unawaited(startServices(container));
}

// Reminders and messages. The app works without them
Future<void> startServices(ProviderContainer container) async {
  void openTask(String id) {
    if (id == todayTarget) return container.read(routerProvider).go('/today');
    if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)) return;
    unawaited(container.read(routerProvider).push('/task/$id'));
  }

  final push = container.read(pushServiceProvider);
  try {
    final first = await container.read(reminderServiceProvider).start(openTask);
    container.listen(reminderPlanProvider, (_, _) {});
    if (first != null) openTask(first);
  } on Exception catch (error) {
    debugPrint('Reminders are not available: ${error.runtimeType}');
  }
  try {
    await push.start(
      onOpen: openTask,
      onMessage: () {
        unawaited(container.read(syncProvider.notifier).sync());
        container.invalidate(documentProvider(notificationsPath));
      },
    );
    container.listen(userIdProvider, (_, userId) {
      if (userId != null) unawaited(push.register());
    }, fireImmediately: true);
  } on Exception catch (error) {
    debugPrint('Messages are not available: ${error.runtimeType}');
  }
}

Stream<LicenseEntry> _fontLicenses() async* {
  for (final font in ['Newsreader', 'Archivo', 'IBMPlexMono']) {
    yield LicenseEntryWithLineBreaks([
      font,
    ], await rootBundle.loadString('assets/fonts/$font-OFL.txt'));
  }
}

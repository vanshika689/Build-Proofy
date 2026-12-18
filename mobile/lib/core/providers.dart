import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config/app_config.dart';
import 'network/api_client.dart';
import 'network/network_state.dart';

class AppVersion {
  const AppVersion({required this.name, required this.build});

  final String name;
  final int build;
}

// These three are supplied in main() before the app starts
final appConfigProvider = Provider<AppConfig>(
  (ref) => throw UnimplementedError(),
);
final appVersionProvider = Provider<AppVersion>(
  (ref) => throw UnimplementedError(),
);
final preferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError(),
);

// Replaced in tests
final networkCheckProvider = Provider<NetworkCheck>((ref) => phoneHasNetwork);

final apiClientProvider = Provider<ApiClient>((ref) {
  final client = ApiClient(
    ref.watch(appConfigProvider).apiBaseUrl,
    hasNetwork: ref.watch(networkCheckProvider),
  );
  ref.onDispose(client.close);
  return client;
});

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

class ThemeModeController extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';

  @override
  ThemeMode build() {
    final saved = ref.watch(preferencesProvider).getString(_key);
    return ThemeMode.values.asNameMap()[saved] ?? ThemeMode.system;
  }

  Future<void> select(ThemeMode mode) async {
    state = mode;
    await ref.read(preferencesProvider).setString(_key, mode.name);
  }
}

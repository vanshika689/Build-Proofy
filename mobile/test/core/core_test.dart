import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:build_proof/core/config/app_config.dart';
import 'package:build_proof/core/design/app_theme.dart';
import 'package:build_proof/core/network/retry_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('server address', () {
    // The settings files of the project, not only hand-picked examples
    for (final name in ['development', 'device', 'production.example']) {
      test('a release build refuses config/$name.json', () {
        final values = jsonDecode(
          File('config/$name.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        AppConfig parse({required bool release}) => AppConfig.parse(
          api: values['API_BASE_URL'] as String,
          auth: values['AUTH_BASE_URL'] as String,
          authKey: values['AUTH_PUBLIC_KEY'] as String,
          release: release,
        );
        expect(() => parse(release: true), throwsA(isA<ConfigException>()));
        if (name != 'production.example') {
          expect(parse(release: false).apiBaseUrl.scheme, 'http');
        }
      });
    }

    test('release builds accept a public secure address', () {
      final config = AppConfig.parseAddress(
        'https://api.example.com',
        release: true,
      );
      expect(config.host, 'api.example.com');
    });

    for (final address in [
      '',
      'not an address',
      'http://api.example.com',
      'https://localhost',
      'https://localhost:8080',
      'https://127.0.0.1',
      'https://10.0.2.2:8080',
      'https://192.168.1.20',
      'https://172.16.0.4',
      'https://8.8.8.8',
      'https://[::1]',
      'https://127.1',
      'https://laptop',
      'https://laptop.local',
      'https://api.localhost',
      'ftp://api.example.com',
      'https://x.trycloudflare.com',
      'https://abc.ngrok-free.app',
      'https://192.168.1.20.nip.io',
      'https://laptop.tail1234.ts.net',
      'https://0x7f.1',
      'https://api.invalid',
      'https://user:password@api.example.com',
      'https://api.example.com:8080',
      'https://api.example.com?x=1',
      'https://api.example.com#x',
    ]) {
      test('release builds refuse "$address"', () {
        expect(
          () => AppConfig.parseAddress(address, release: true),
          throwsA(isA<ConfigException>()),
        );
      });
    }

    test('names that only resemble a tunnel are accepted', () {
      for (final host in ['build-proof.onrender.com', 'mynip.io']) {
        final config = AppConfig.parseAddress('https://$host', release: true);
        expect(config.host, host);
      }
    });

    test('development builds may use a local address', () {
      final config = AppConfig.parseAddress(
        'http://10.0.2.2:8080',
        release: false,
      );
      expect(config.port, 8080);
    });
  });

  test('retry delays grow, stay within the limit and vary', () {
    const policy = RetryPolicy();
    final random = Random(1);
    for (var attempt = 0; attempt < 60; attempt++) {
      final limit = min(1000 * pow(2, min(attempt, 10)), 8000);
      final delay = policy.delayFor(attempt, random).inMilliseconds;
      expect(delay, inInclusiveRange(limit * 0.75, limit));
    }
  });

  // Normal text needs a contrast of at least 4.5 to be readable
  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark),
  ]) {
    test('$name theme has readable text colors', () {
      final colors = theme.colorScheme;
      final verdicts = theme.extension<VerdictColors>()!;
      for (final (foreground, background) in [
        (colors.onSurface, colors.surface),
        (colors.onSurfaceVariant, colors.surface),
        (colors.onSurfaceVariant, colors.surfaceContainer),
        (colors.primary, colors.surface),
        (colors.onPrimary, colors.primary),
        (colors.onSecondaryContainer, colors.secondaryContainer),
        (colors.error, colors.surface),
        (verdicts.verified, colors.surface),
        (verdicts.uncertain, colors.surface),
        (verdicts.rejected, colors.surface),
      ]) {
        expect(_contrast(foreground, background), greaterThanOrEqualTo(4.5));
      }
    });
  }
}

double _contrast(Color a, Color b) {
  final values = [a.computeLuminance(), b.computeLuminance()]..sort();
  return (values[1] + 0.05) / (values[0] + 0.05);
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class ConfigException implements Exception {
  const ConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AppConfig {
  const AppConfig({
    required this.apiBaseUrl,
    required this.authBaseUrl,
    required this.authPublicKey,
  });

  // The addresses are fixed when the app is built
  factory AppConfig.fromBuild() => AppConfig.parse(
    api: const String.fromEnvironment('API_BASE_URL'),
    auth: const String.fromEnvironment('AUTH_BASE_URL'),
    authKey: const String.fromEnvironment('AUTH_PUBLIC_KEY'),
    release: kReleaseMode,
  );

  factory AppConfig.parse({
    required String api,
    required String auth,
    required String authKey,
    required bool release,
  }) {
    final key = authKey.trim();
    if (key.isEmpty) {
      throw const ConfigException('This build has no sign-in key.');
    }
    // Keys that bypass the access rules must never be part of an app
    if (key.startsWith('sb_secret_') || _isServiceKey(key)) {
      throw const ConfigException('This build contains a server key.');
    }
    return AppConfig(
      apiBaseUrl: parseAddress(api, release: release),
      authBaseUrl: parseAddress(auth, release: release),
      authPublicKey: key,
    );
  }

  static bool _isServiceKey(String key) {
    final parts = key.split('.');
    if (parts.length != 3) return false;
    try {
      final claims = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      return claims is Map && claims['role'] != 'anon';
    } on FormatException {
      return false;
    }
  }

  static Uri parseAddress(String value, {required bool release}) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
      throw const ConfigException('This build has no server address.');
    }
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw const ConfigException('The server address is not a web address.');
    }
    if (release && uri.scheme != 'https') {
      throw const ConfigException('Release builds need a secure address.');
    }
    if (release && !_isPublicHost(uri.host)) {
      throw const ConfigException('Release builds need a public address.');
    }
    if (release &&
        (uri.port != 443 ||
            uri.userInfo.isNotEmpty ||
            uri.hasQuery ||
            uri.hasFragment)) {
      throw const ConfigException('Release builds need a plain web address.');
    }
    return uri;
  }

  final Uri apiBaseUrl;
  final Uri authBaseUrl;
  final String authPublicKey;

  static const _localSuffixes = [
    'local',
    'localhost',
    'localdomain',
    'internal',
    'intranet',
    'private',
    'lan',
    'home',
    'corp',
    'home.arpa',
    'test',
    'invalid',
  ];

  // Services that expose or point to a computer on a private network
  static const _tunnelSuffixes = [
    'trycloudflare.com',
    'ngrok.io',
    'ngrok.app',
    'ngrok.dev',
    'ngrok-free.app',
    'ngrok-free.dev',
    'loca.lt',
    'localtunnel.me',
    'localhost.run',
    'lhr.life',
    'serveo.net',
    'pinggy.io',
    'pinggy.link',
    'bore.pub',
    'devtunnels.ms',
    'ts.net',
    'nip.io',
    'sslip.io',
    'xip.io',
    'lvh.me',
    'localtest.me',
  ];

  // Only named public hosts are allowed, so every raw IP address is refused.
  // The server has the same rules in publicHost.js
  static bool _isPublicHost(String host) {
    final name = host.toLowerCase();
    if (InternetAddress.tryParse(name) != null) return false;
    if (!RegExp(r'^([a-z0-9_-]+\.)+[a-z][a-z0-9-]*$').hasMatch(name)) {
      return false;
    }
    return ![
      ..._localSuffixes,
      ..._tunnelSuffixes,
    ].any((suffix) => '.$name'.endsWith('.$suffix'));
  }
}

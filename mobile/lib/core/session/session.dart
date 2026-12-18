import 'dart:convert';

class Session {
  const Session({
    required this.userId,
    required this.email,
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  // The lifetime is counted on the phone, because its clock may be wrong
  factory Session.fromResponse(Map<String, dynamic> json, DateTime now) {
    final user = json['user'] as Map<String, dynamic>;
    return Session(
      userId: user['id'] as String,
      email: user['email'] as String? ?? '',
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String,
      expiresAt: now.add(Duration(seconds: json['expires_in'] as int)),
    );
  }

  factory Session.decode(String value) {
    final json = jsonDecode(value) as Map<String, dynamic>;
    return Session(
      userId: json['userId'] as String,
      email: json['email'] as String,
      accessToken: json['accessToken'] as String,
      refreshToken: json['refreshToken'] as String,
      expiresAt: DateTime.parse(json['expiresAt'] as String),
    );
  }

  final String userId;
  final String email;
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;

  String encode() => jsonEncode({
    'userId': userId,
    'email': email,
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
  });

  bool needsRefresh(DateTime now) =>
      !now.isBefore(expiresAt.subtract(const Duration(minutes: 1)));
}

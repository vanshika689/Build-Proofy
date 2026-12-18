import '../network/api_client.dart';
import 'session.dart';

// The sign-in service. New accounts and password resets use a code sent by email
class AuthClient {
  AuthClient(this._client, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final ApiClient _client;
  final DateTime Function() _now;

  Future<void> register({
    required String email,
    required String password,
    required String displayName,
  }) => _post('/signup', {
    'email': email,
    'password': password,
    'data': {'display_name': displayName},
  });

  Future<void> resendCode(String email) =>
      _post('/resend', {'type': 'signup', 'email': email});

  Future<Session> confirmEmail(String email, String code) =>
      _session('/verify', {'type': 'signup', 'email': email, 'token': code});

  Future<Session> signIn(String email, String password) => _session(
    '/token',
    {'email': email, 'password': password},
    query: {'grant_type': 'password'},
  );

  Future<void> requestReset(String email) =>
      _post('/recover', {'email': email});

  Future<Session> confirmReset(String email, String code) =>
      _session('/verify', {'type': 'recovery', 'email': email, 'token': code});

  Future<void> changePassword(String accessToken, String password) =>
      _client.send(
        'PUT',
        '/auth/v1/user',
        body: {'password': password},
        accessToken: accessToken,
      );

  Future<Session> refresh(String refreshToken) => _session(
    '/token',
    {'refresh_token': refreshToken},
    query: {'grant_type': 'refresh_token'},
  );

  Future<void> signOut(String accessToken) => _client.send(
    'POST',
    '/auth/v1/logout',
    query: {'scope': 'local'},
    accessToken: accessToken,
  );

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body, {
    Map<String, dynamic>? query,
  }) => _client.send('POST', '/auth/v1$path', body: body, query: query);

  Future<Session> _session(
    String path,
    Map<String, dynamic> body, {
    Map<String, dynamic>? query,
  }) async {
    final json = await _post(path, body, query: query);
    try {
      return Session.fromResponse(json, _now());
    } on TypeError {
      throw const ApiFailure(ApiFailureKind.serverError);
    }
  }
}

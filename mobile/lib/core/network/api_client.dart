import 'dart:io';

import 'package:dio/dio.dart';

import 'network_state.dart';

enum ApiFailureKind {
  noInternet,
  noResponse,
  insecureConnection,
  rateLimited,
  rejected,
  serverError,
  cancelled,
}

class ApiFailure implements Exception {
  const ApiFailure(this.kind, {this.statusCode, this.body});

  factory ApiFailure.fromDio(DioException error) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    final body = data is Map<String, dynamic> ? data : null;
    ApiFailure failure(ApiFailureKind kind) =>
        ApiFailure(kind, statusCode: status, body: body);

    if (error.type == DioExceptionType.cancel) {
      return failure(ApiFailureKind.cancelled);
    }
    if (status == 429) return failure(ApiFailureKind.rateLimited);
    if (status != null && status >= 400 && status < 500) {
      return failure(ApiFailureKind.rejected);
    }
    if (status != null) return failure(ApiFailureKind.serverError);

    final cause = error.error;
    if (cause is HandshakeException || cause is TlsException) {
      return failure(ApiFailureKind.insecureConnection);
    }
    // A failed name lookup or missing route means the phone is offline
    if (cause is SocketException && _isOffline(cause)) {
      return failure(ApiFailureKind.noInternet);
    }
    return failure(ApiFailureKind.noResponse);
  }

  final ApiFailureKind kind;
  final int? statusCode;
  final Map<String, dynamic>? body;

  // Short code for the reason, from this server or from the sign-in service
  String? get code => switch (body) {
    {'error': {'code': final String code}} => code,
    {'error_code': final String code} => code,
    _ => null,
  };

  // Explanation written for the user
  String? get serverMessage => switch (body) {
    {'error': {'message': final String message}} => message,
    _ => null,
  };

  static bool _isOffline(SocketException error) {
    const networkUnreachable = 101;
    return error.message.contains('Failed host lookup') ||
        error.osError?.errorCode == networkUnreachable;
  }
}

class ApiClient {
  ApiClient(
    Uri baseUrl, {
    HttpClientAdapter? adapter,
    Map<String, String> headers = const {},
    Duration responseTimeout = const Duration(seconds: 30),
    this._hasNetwork,
  }) : _dio = Dio(
         BaseOptions(
           baseUrl: baseUrl.toString(),
           connectTimeout: const Duration(seconds: 10),
           sendTimeout: const Duration(seconds: 30),
           receiveTimeout: responseTimeout,
           responseType: ResponseType.json,
           headers: headers,
         ),
       ) {
    if (adapter != null) _dio.httpClientAdapter = adapter;
  }

  final Dio _dio;
  final NetworkCheck? _hasNetwork;

  Future<Map<String, dynamic>> getJson(
    String path, {
    CancelToken? cancelToken,
  }) => send('GET', path, cancelToken: cancelToken);

  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    String? accessToken,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
  }) async {
    try {
      final response = await _dio.request<dynamic>(
        path,
        data: body,
        queryParameters: query,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        options: Options(
          method: method,
          headers: {
            if (accessToken != null) 'authorization': 'Bearer $accessToken',
          },
        ),
      );
      final data = response.data;
      if (data is Map<String, dynamic>) return data;
      if (response.statusCode == 204) return const {};
    } on DioException catch (error) {
      final failure = ApiFailure.fromDio(error);
      // A refused or silent connection looks the same with and without a
      // network, for example with a local address. Android knows the difference
      if (failure.kind == ApiFailureKind.noResponse &&
          failure.statusCode == null &&
          _hasNetwork != null &&
          !await _hasNetwork()) {
        throw ApiFailure(ApiFailureKind.noInternet, body: failure.body);
      }
      throw failure;
    }
    throw const ApiFailure(ApiFailureKind.serverError);
  }

  void close() => _dio.close(force: true);
}

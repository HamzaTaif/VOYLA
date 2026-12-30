import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

class ApiError implements Exception {
  final int statusCode;
  final String message;
  final Map<String, dynamic>? details;

  const ApiError(this.statusCode, this.message, {this.details});

  @override
  String toString() => message;
}

class ViolaApiClient {
  /// Allows Render/free-tier backends enough time to wake from cold start (50s+).
  static const _requestTimeout = Duration(seconds: 75);
  static const _bytesTimeout = Duration(seconds: 75);

  String baseUrl;
  String? token;
  final http.Client _http;

  ViolaApiClient({
    this.baseUrl = 'http://localhost:8080',
    this.token,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  String get normalizedBaseUrl => baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;

  Map<String, String> _headers({bool json = true}) => {
        if (json) 'content-type': 'application/json',
        if (token != null && token!.isNotEmpty) 'authorization': 'Bearer $token',
      };

  Future<Map<String, dynamic>> get(String path) async {
    final resp = await _http
        .get(Uri.parse('$normalizedBaseUrl$path'), headers: _headers(json: false))
        .timeout(_requestTimeout);
    return _decode(resp);
  }

  Future<Uint8List> getBytes(String path) async {
    final resp = await _http
        .get(Uri.parse('$normalizedBaseUrl$path'), headers: _headers(json: false))
        .timeout(_bytesTimeout);
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return resp.bodyBytes;
    }
    _decode(resp);
    return Uint8List(0);
  }

  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) async {
    final resp = await _http
        .post(
          Uri.parse('$normalizedBaseUrl$path'),
          headers: _headers(),
          body: jsonEncode(body ?? const {}),
        )
        .timeout(_requestTimeout);
    return _decode(resp);
  }

  Future<Uint8List> postBytes(String path, [Map<String, dynamic>? body]) async {
    final resp = await _http
        .post(
          Uri.parse('$normalizedBaseUrl$path'),
          headers: _headers(),
          body: jsonEncode(body ?? const {}),
        )
        .timeout(_bytesTimeout);
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return resp.bodyBytes;
    }
    _decode(resp);
    return Uint8List(0);
  }

  Future<Map<String, dynamic>> put(String path, Map<String, dynamic> body) async {
    final resp = await _http
        .put(
          Uri.parse('$normalizedBaseUrl$path'),
          headers: _headers(),
          body: jsonEncode(body),
        )
        .timeout(_requestTimeout);
    return _decode(resp);
  }

  Future<Map<String, dynamic>> patch(String path, [Map<String, dynamic>? body]) async {
    final resp = await _http
        .patch(
          Uri.parse('$normalizedBaseUrl$path'),
          headers: _headers(),
          body: jsonEncode(body ?? const {}),
        )
        .timeout(_requestTimeout);
    return _decode(resp);
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final resp = await _http
        .delete(Uri.parse('$normalizedBaseUrl$path'), headers: _headers(json: false))
        .timeout(_requestTimeout);
    return _decode(resp);
  }

  Map<String, dynamic> _decode(http.Response resp) {
    Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(resp.body);
      data = decoded is Map<String, dynamic> ? decoded : {'data': decoded};
    } catch (_) {
      data = {'error': resp.body.isEmpty ? 'HTTP ${resp.statusCode}' : resp.body};
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return data;
    }
    throw ApiError(
      resp.statusCode,
      (data['error'] ?? data['message'] ?? 'Request failed (${resp.statusCode})').toString(),
      details: data['details'] is Map<String, dynamic> ? data['details'] as Map<String, dynamic> : null,
    );
  }
}

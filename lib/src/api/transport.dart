import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/basics.dart';
import '../core/token_manager.dart';

/// HTTP-транспорт канала: заголовки раздела 4.1, ошибки раздела 4.3,
/// один повтор после обновления токена.
class Transport {
  Transport({
    required this.client,
    required this.baseUrl,
    required this.channelKey,
    required this.tokens,
    required this.guest,
    required this.log,
    this.appVersion = 'unknown',
    this.platform,
    this.requestTimeout = const Duration(seconds: 20),
  });

  http.Client client;
  Uri baseUrl;
  String channelKey;
  String appVersion;
  final TokenManager tokens;
  final GuestIdHolder guest;
  final AquaLog log;
  final String? platform;
  final Duration requestTimeout;

  static const String _prefix = '/channel/v1';

  String get _platform {
    if (platform != null) return platform!;
    return defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
  }

  Uri uri(String path, [Map<String, String>? query]) {
    final base = baseUrl.path.endsWith('/')
        ? baseUrl.path.substring(0, baseUrl.path.length - 1)
        : baseUrl.path;
    return baseUrl.replace(
      path: '$base$_prefix$path',
      queryParameters: (query == null || query.isEmpty) ? null : query,
    );
  }

  /// Заголовки запроса. Токен и гостевой id никогда не идут вместе.
  Map<String, String> headers({String? token, bool json = false}) {
    final h = <String, String>{
      'X-Channel-Key': channelKey,
      'X-SDK-Version': aquaChatSdkVersion,
      'X-SDK-Platform': _platform,
      'X-App-Version': appVersion,
      'X-Request-Id': uuidV4(),
      'Accept': 'application/json',
    };
    if (token != null) {
      h['X-Chat-Token'] = token;
    } else {
      final g = guest.value;
      if (g != null && g.isNotEmpty) h['X-Guest-Id'] = g;
    }
    if (json) h['Content-Type'] = 'application/json; charset=utf-8';
    return h;
  }

  /// Выполняет запрос и возвращает JSON-объект ответа.
  ///
  /// [retryOnToken]: при `TOKEN_*` один раз вызвать tokenProvider и повторить.
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    bool retryOnToken = true,
    Duration? timeout,
  }) async {
    final first = await tokens.acquire();
    if (first.unavailable) {
      throw const AquaChatApiException('TOKEN_UNAVAILABLE', 0);
    }
    try {
      return await _once(method, path, first.token, query, body, timeout);
    } on AquaChatApiException catch (e) {
      if (!retryOnToken || !e.isTokenError || first.token == null) rethrow;
      log.d('token rejected (${e.code}), refreshing once');
      final second = await tokens.refreshAfterRejection(first.token);
      if (second.unavailable) {
        throw const AquaChatApiException('TOKEN_UNAVAILABLE', 0);
      }
      return _once(method, path, second.token, query, body, timeout);
    }
  }

  Future<Map<String, dynamic>> _once(
    String method,
    String path,
    String? token,
    Map<String, String>? query,
    Object? body,
    Duration? timeout,
  ) async {
    final u = uri(path, query);
    final h = headers(token: token, json: body != null);
    final encoded = body == null ? null : jsonEncode(body);
    final http.Response res;
    try {
      final Future<http.Response> f;
      switch (method) {
        case 'POST':
          f = client.post(u, headers: h, body: encoded);
          break;
        case 'PUT':
          f = client.put(u, headers: h, body: encoded);
          break;
        case 'DELETE':
          f = client.delete(u, headers: h);
          break;
        default:
          f = client.get(u, headers: h);
      }
      res = await f.timeout(timeout ?? requestTimeout);
    } on AquaChatApiException {
      rethrow;
    } catch (e) {
      log.d('network error on $method $path: ${e.runtimeType}');
      throw const AquaChatApiException('NETWORK', 0);
    }
    if (res.statusCode >= 400)
      throw parseError(res.statusCode, res.bodyBytes, res.headers);
    return _decodeObject(res.bodyBytes);
  }

  /// Подключение к потоку событий. Возвращает ответ, когда сервер ответил 200.
  Future<http.StreamedResponse> openStream(
    String path, {
    Map<String, String>? query,
    Map<String, String>? extraHeaders,
  }) async {
    Future<http.StreamedResponse> once(String? token) async {
      final req = http.Request('GET', uri(path, query));
      req.headers.addAll(headers(token: token));
      req.headers['Accept'] = 'text/event-stream';
      req.headers['Cache-Control'] = 'no-cache';
      if (extraHeaders != null) req.headers.addAll(extraHeaders);
      final http.StreamedResponse res;
      try {
        res = await client.send(req).timeout(requestTimeout);
      } catch (e) {
        log.d('stream connect error: ${e.runtimeType}');
        throw const AquaChatApiException('NETWORK', 0);
      }
      if (res.statusCode >= 400) {
        final bytes = await res.stream.toBytes();
        throw parseError(res.statusCode, bytes, res.headers);
      }
      return res;
    }

    final first = await tokens.acquire();
    if (first.unavailable) {
      throw const AquaChatApiException('TOKEN_UNAVAILABLE', 0);
    }
    try {
      return await once(first.token);
    } on AquaChatApiException catch (e) {
      if (!e.isTokenError || first.token == null) rethrow;
      final second = await tokens.refreshAfterRejection(first.token);
      if (second.unavailable) {
        throw const AquaChatApiException('TOKEN_UNAVAILABLE', 0);
      }
      return once(second.token);
    }
  }

  Map<String, dynamic> _decodeObject(List<int> bytes) {
    if (bytes.isEmpty) return <String, dynamic>{};
    try {
      final v = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (v is Map) return v.map((k, val) => MapEntry(k.toString(), val));
    } catch (_) {
      // Ответ не JSON: считаем пустым.
    }
    return <String, dynamic>{};
  }

  /// Разбор тела ошибки (4.3).
  static AquaChatApiException parseError(
    int status,
    List<int> bodyBytes,
    Map<String, String> headers,
  ) {
    var code = 'HTTP_$status';
    try {
      final v = jsonDecode(utf8.decode(bodyBytes, allowMalformed: true));
      if (v is Map && v['error'] is Map && v['error']['code'] is String) {
        code = v['error']['code'] as String;
      }
    } catch (_) {
      // Тело не JSON: остаётся код по статусу.
    }
    if (status == 426 && code.startsWith('HTTP_')) code = 'SDK_UNSUPPORTED';
    Duration? retry;
    final ra = headers['retry-after'] ?? headers['Retry-After'];
    final secs = ra == null ? null : int.tryParse(ra.trim());
    if (secs != null && secs >= 0) retry = Duration(seconds: secs);
    return AquaChatApiException(code, status, retryAfter: retry);
  }
}

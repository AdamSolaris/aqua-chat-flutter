import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/basics.dart';
import '../core/photos.dart';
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
    this.uploadTimeout = const Duration(seconds: 90),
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
  final Duration uploadTimeout;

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

  /// Загрузка файла: `multipart/form-data`, поле `file`. Прогресс считается по
  /// байтам, которые клиент реально забрал из тела запроса. Один повтор после
  /// обновления токена, как у [send].
  Future<Map<String, dynamic>> upload(
    String path, {
    required Uint8List bytes,
    required String contentType,
    required String filename,
    void Function(int sent, int total)? onProgress,
    UploadCancelToken? cancel,
  }) async {
    final first = await tokens.acquire();
    if (first.unavailable) {
      throw const AquaChatApiException('TOKEN_UNAVAILABLE', 0);
    }
    Future<Map<String, dynamic>> once(String? token) => _uploadOnce(
        path, token, bytes, contentType, filename, onProgress, cancel);
    try {
      return await once(first.token);
    } on AquaChatApiException catch (e) {
      if (!e.isTokenError || first.token == null) rethrow;
      log.d('token rejected on upload (${e.code}), refreshing once');
      final second = await tokens.refreshAfterRejection(first.token);
      if (second.unavailable) {
        throw const AquaChatApiException('TOKEN_UNAVAILABLE', 0);
      }
      if (cancel?.isCancelled ?? false) throw const UploadCancelled();
      return once(second.token);
    }
  }

  Future<Map<String, dynamic>> _uploadOnce(
    String path,
    String? token,
    Uint8List bytes,
    String contentType,
    String filename,
    void Function(int sent, int total)? onProgress,
    UploadCancelToken? cancel,
  ) async {
    if (cancel?.isCancelled ?? false) throw const UploadCancelled();
    final boundary = 'aqua-chat-${uuidV4()}';
    final head = utf8.encode('--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$filename"\r\n'
        'Content-Type: $contentType\r\n\r\n');
    final tail = utf8.encode('\r\n--$boundary--\r\n');
    final total = head.length + bytes.length + tail.length;

    // Таймаут по простою: срок отсчитывается от последнего движения тела
    // запроса, а не от начала загрузки, и большой файл по медленной сети не
    // обрывается. По таймауту старый запрос останавливается (тело перестаёт
    // отдаваться). Если сервер успел принять тело, но не ответил, повтор
    // создаст второе вложение, а первое останется сиротой: сервер удаляет
    // неприкреплённые вложения через 24 ч.
    var stopped = false;
    Timer? idle;
    final idleFired = Completer<void>();
    void touch() {
      if (stopped) return;
      idle?.cancel();
      idle = Timer(uploadTimeout, () {
        stopped = true;
        if (!idleFired.isCompleted) idleFired.complete();
      });
    }

    final req = _UploadRequest('POST', uri(path), () async* {
      yield head;
      touch();
      const chunk = 16 * 1024;
      var sent = 0;
      for (var i = 0; i < bytes.length; i += chunk) {
        if (cancel?.isCancelled ?? false) throw const UploadCancelled();
        if (stopped) throw StateError('upload stopped');
        final end = i + chunk > bytes.length ? bytes.length : i + chunk;
        yield Uint8List.sublistView(bytes, i, end);
        touch();
        sent = end;
        onProgress?.call(sent, bytes.length);
        // Дать циклу событий обработать отмену между блоками.
        await Future<void>.delayed(Duration.zero);
      }
      if (stopped) throw StateError('upload stopped');
      yield tail;
      touch();
    }, total);
    req.headers.addAll(headers(token: token));
    req.headers['Content-Type'] = 'multipart/form-data; boundary=$boundary';

    final http.StreamedResponse res;
    touch();
    final sending = client.send(req);
    try {
      res = await Future.any<
          http.StreamedResponse>(<Future<http.StreamedResponse>>[
        sending,
        idleFired.future.then<http.StreamedResponse>(
            (_) => throw TimeoutException('upload idle')),
        if (cancel != null)
          cancel.whenCancelled.then<http.StreamedResponse>(
              (_) => throw const UploadCancelled()),
      ]);
    } catch (e) {
      stopped = true;
      // Ответ, который придёт позже, читать не нужно: освобождаем соединение.
      unawaited(sending.then<void>((r) => r.stream.listen((_) {}).cancel(),
          onError: (Object _) {}));
      if (e is UploadCancelled || (cancel?.isCancelled ?? false)) {
        throw const UploadCancelled();
      }
      if (e is AquaChatApiException) rethrow;
      log.d('network error on upload: ${e.runtimeType}');
      throw const AquaChatApiException('NETWORK', 0);
    } finally {
      // Ответ получен или запрос оборван: тело больше не отдаём.
      stopped = true;
      idle?.cancel();
    }
    final List<int> body;
    try {
      body = await res.stream.toBytes().timeout(requestTimeout);
    } catch (e) {
      log.d('upload response read failed: ${e.runtimeType}');
      throw const AquaChatApiException('NETWORK', 0);
    }
    if (res.statusCode >= 400) {
      throw parseError(res.statusCode, body, res.headers);
    }
    return _decodeObject(body);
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

/// Запрос с телом из генератора: тело читается по мере отправки.
class _UploadRequest extends http.BaseRequest {
  _UploadRequest(super.method, super.url, this._body, int length) {
    contentLength = length;
  }

  final Stream<List<int>> Function() _body;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_body());
  }
}

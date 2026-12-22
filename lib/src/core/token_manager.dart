import 'dart:async';
import 'dart:convert';

import 'basics.dart';

/// Результат запроса токена.
class TokenResult {
  const TokenResult._(this.token, this.unavailable);

  /// Клиент вошёл, токен есть.
  const TokenResult.token(String t) : this._(t, false);

  /// Клиент не вошёл (гость).
  const TokenResult.guest() : this._(null, false);

  /// tokenProvider недоступен (исключение или null после входа): не гость.
  const TokenResult.unavailable() : this._(null, true);

  final String? token;
  final bool unavailable;

  bool get isGuest => token == null && !unavailable;
}

/// Читает `exp` (секунды Unix) из полезной нагрузки JWT без проверки подписи.
DateTime? jwtExpiry(String token) {
  try {
    final parts = token.split('.');
    if (parts.length < 2) return null;
    final payload =
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
    final json = jsonDecode(payload);
    if (json is Map && json['exp'] is num) {
      return DateTime.fromMillisecondsSinceEpoch(
        (json['exp'] as num).toInt() * 1000,
        isUtc: true,
      );
    }
  } catch (_) {
    // Нечитаемый токен: срок неизвестен, обновляем только по отказу сервера.
  }
  return null;
}

/// Токен чата. Только в памяти, никуда не пишется и не логируется.
class TokenManager {
  TokenManager({
    required Future<String?> Function() provider,
    this.clock = const SystemClock(),
    AquaLog? log,
    int refreshHintSeconds = 300,
  })  : _provider = provider,
        _log = log ?? AquaLog(),
        _hintSeconds = refreshHintSeconds;

  final Clock clock;
  final AquaLog _log;
  Future<String?> Function() _provider;
  int _hintSeconds;

  String? _token;
  DateTime? _exp;
  bool _hadToken = false;
  Future<TokenResult>? _inflight;

  /// Сервер может уточнить срок обновления (`token_refresh_hint_s`).
  set refreshHintSeconds(int v) => _hintSeconds = v > 0 ? v : 300;

  /// Повторный `startUp`: новый провайдер, токен запрашивается заново.
  void replaceProvider(Future<String?> Function() provider) {
    _provider = provider;
    _token = null;
    _exp = null;
  }

  /// `logout()`: токена нет, дальше `null` от провайдера означает гостя.
  void logout() {
    _token = null;
    _exp = null;
    _hadToken = false;
    _inflight = null;
  }

  bool get hasToken => _token != null;

  bool _fresh() {
    if (_token == null) return false;
    final exp = _exp;
    if (exp == null) return true;
    final deadline = exp.subtract(Duration(seconds: _hintSeconds));
    return clock.now().toUtc().isBefore(deadline);
  }

  bool _notExpired() {
    if (_token == null) return false;
    final exp = _exp;
    return exp == null || clock.now().toUtc().isBefore(exp);
  }

  /// Текущий токен; обновляет его за `token_refresh_hint_s` до `exp`.
  Future<TokenResult> acquire() {
    if (_fresh()) return Future<TokenResult>.value(TokenResult.token(_token!));
    return _fetch();
  }

  /// Сервер отклонил `rejected`. Параллельные отказы разделяют один вызов
  /// провайдера; если токен уже заменён, провайдер не вызывается.
  Future<TokenResult> refreshAfterRejection(String? rejected) {
    final cur = _token;
    if (cur != null && rejected != null && cur != rejected) {
      return Future<TokenResult>.value(TokenResult.token(cur));
    }
    if (_inflight == null) {
      _token = null;
      _exp = null;
    }
    return _fetch();
  }

  Future<TokenResult> _fetch() {
    final running = _inflight;
    if (running != null) return running;
    final f = _doFetch();
    _inflight = f;
    f.whenComplete(() {
      if (identical(_inflight, f)) _inflight = null;
    });
    return f;
  }

  Future<TokenResult> _doFetch() async {
    String? t;
    try {
      t = await _provider();
    } catch (e) {
      _log.d('tokenProvider failed: ${e.runtimeType}');
      // Старый токен, пока он не истёк, ещё годится.
      if (_notExpired()) return TokenResult.token(_token!);
      return const TokenResult.unavailable();
    }
    if (t == null || t.isEmpty) {
      if (_hadToken) {
        _log.d('tokenProvider returned null after sign-in');
        return const TokenResult.unavailable();
      }
      _token = null;
      _exp = null;
      return const TokenResult.guest();
    }
    _token = t;
    _exp = jwtExpiry(t);
    _hadToken = true;
    return TokenResult.token(t);
  }

  /// Через сколько нужно обновить токен (для таймера экрана); `null` — не нужно.
  Duration? timeUntilRefresh() {
    final exp = _exp;
    if (_token == null || exp == null) return null;
    final at = exp.subtract(Duration(seconds: _hintSeconds));
    final d = at.difference(clock.now().toUtc());
    return d.isNegative ? Duration.zero : d;
  }
}

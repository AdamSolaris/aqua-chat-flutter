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
    this.minRefreshPeriod = const Duration(seconds: 15),
    this.maxBackoff = const Duration(minutes: 5),
  })  : _provider = provider,
        _log = log ?? AquaLog(),
        _hintSeconds = refreshHintSeconds;

  final Clock clock;

  /// Не чаще одного обновления токена за этот срок (защита от цикла).
  final Duration minRefreshPeriod;

  /// Предел паузы между попытками после сбоев провайдера.
  final Duration maxBackoff;
  final AquaLog _log;
  Future<String?> Function() _provider;
  int _hintSeconds;

  String? _token;
  DateTime? _exp;
  DateTime? _fetchedAt;
  bool _hadToken = false;
  Future<TokenResult>? _inflight;

  /// Номер сессии: растёт при `logout()` и смене провайдера. Результат
  /// запроса, начатого в прошлой сессии, отбрасывается.
  int _generation = 0;

  /// Сбои провайдера подряд и ближайшее время новой попытки.
  int _failures = 0;
  DateTime? _nextAttemptAt;

  /// Сервер может уточнить срок обновления (`token_refresh_hint_s`).
  set refreshHintSeconds(int v) => _hintSeconds = v > 0 ? v : 300;

  int get generation => _generation;

  /// Повторный `startUp`: новый провайдер, токен запрашивается заново.
  void replaceProvider(Future<String?> Function() provider) {
    _provider = provider;
    _generation++;
    _hadToken = false;
    _token = null;
    _exp = null;
    _fetchedAt = null;
    _inflight = null;
    _resetFailures();
  }

  /// `logout()`: токена нет, дальше `null` от провайдера означает гостя.
  void logout() {
    _generation++;
    _token = null;
    _exp = null;
    _fetchedAt = null;
    _hadToken = false;
    _inflight = null;
    _resetFailures();
  }

  bool get hasToken => _token != null;

  /// Текущий токен (для сравнения, не для журнала).
  String? get currentToken => _token;

  void _resetFailures() {
    _failures = 0;
    _nextAttemptAt = null;
  }

  /// За сколько до `exp` обновлять: настроенный срок, но не больше половины
  /// срока жизни токена (токен на 60 с обновляется через 30 с).
  Duration _hint() {
    final configured = Duration(seconds: _hintSeconds);
    final exp = _exp;
    final at = _fetchedAt;
    if (exp == null || at == null) return configured;
    final life = exp.difference(at.toUtc());
    if (life <= Duration.zero) return Duration.zero;
    final half = life ~/ 2;
    return half < configured ? half : configured;
  }

  bool _fresh() {
    if (_token == null) return false;
    final exp = _exp;
    if (exp == null) return true;
    final deadline = exp.subtract(_hint());
    return clock.now().toUtc().isBefore(deadline);
  }

  bool _notExpired() {
    if (_token == null) return false;
    final exp = _exp;
    return exp == null || clock.now().toUtc().isBefore(exp);
  }

  bool get _inBackoff {
    final next = _nextAttemptAt;
    return _failures > 0 &&
        next != null &&
        clock.now().toUtc().isBefore(next.toUtc());
  }

  /// Текущий токен; обновляет его за срок обновления до `exp`.
  Future<TokenResult> acquire() {
    if (_fresh()) return Future<TokenResult>.value(TokenResult.token(_token!));
    // После сбоя провайдера действует пауза: пока токен жив, отдаём его; если
    // он истёк, честно сообщаем «недоступен», не дёргая провайдера на каждый
    // запрос. Без токена вовсе (первый вход) пауза не мешает ручному повтору.
    if (_inBackoff && _token != null) {
      return Future<TokenResult>.value(_notExpired()
          ? TokenResult.token(_token!)
          : const TokenResult.unavailable());
    }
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
      _fetchedAt = null;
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

  void _noteFailure() {
    _failures++;
    var secs = minRefreshPeriod.inSeconds;
    for (var i = 1; i < _failures && secs < maxBackoff.inSeconds; i++) {
      secs *= 2;
    }
    if (secs > maxBackoff.inSeconds) secs = maxBackoff.inSeconds;
    _nextAttemptAt = clock.now().toUtc().add(Duration(seconds: secs));
  }

  Future<TokenResult> _doFetch() async {
    final gen = _generation;
    String? t;
    try {
      t = await _provider();
    } catch (e) {
      // Прошлая сессия: ни токен, ни счётчики не трогаем.
      if (gen != _generation) return const TokenResult.unavailable();
      _log.d('tokenProvider failed: ${e.runtimeType}');
      _noteFailure();
      // Старый токен, пока он не истёк, ещё годится.
      if (_notExpired()) return TokenResult.token(_token!);
      return const TokenResult.unavailable();
    }
    // `logout()` или новый провайдер за время запроса: результат чужой.
    if (gen != _generation) return const TokenResult.unavailable();
    if (t == null || t.isEmpty) {
      if (_hadToken) {
        _log.d('tokenProvider returned null after sign-in');
        _noteFailure();
        return const TokenResult.unavailable();
      }
      _token = null;
      _exp = null;
      _fetchedAt = null;
      return const TokenResult.guest();
    }
    _token = t;
    _exp = jwtExpiry(t);
    _fetchedAt = clock.now().toUtc();
    _hadToken = true;
    _resetFailures();
    return TokenResult.token(t);
  }

  /// Через сколько нужно обновить токен (для таймера экрана); `null` — не
  /// нужно. Не меньше [minRefreshPeriod]; после сбоев провайдера пауза растёт.
  Duration? timeUntilRefresh() {
    if (_failures > 0) {
      final next = _nextAttemptAt;
      var d = next == null
          ? minRefreshPeriod
          : next.toUtc().difference(clock.now().toUtc());
      if (d < minRefreshPeriod) d = minRefreshPeriod;
      return d;
    }
    final exp = _exp;
    if (_token == null || exp == null) return null;
    final at = exp.subtract(_hint());
    var d = at.difference(clock.now().toUtc());
    if (d < minRefreshPeriod) d = minRefreshPeriod;
    return d;
  }
}

import 'dart:math';

import 'package:flutter/foundation.dart';

/// Версия пакета, уходит в `X-SDK-Version`.
const String aquaChatSdkVersion = '0.2.0-dev.1';

/// Часы. В тестах подменяются на фейковые.
abstract class Clock {
  const Clock();
  DateTime now();
}

/// Системные часы.
class SystemClock extends Clock {
  const SystemClock();
  @override
  DateTime now() => DateTime.now();
}

/// Журнал разработчика. Пишет только при `enabled`; вызывающий код обязан
/// не передавать сюда токены, push-токены и тексты сообщений.
class AquaLog {
  AquaLog({this.enabled = false, this.sink});

  bool enabled;

  /// Приёмник строк (в тестах). Без приёмника — `debugPrint`.
  void Function(String line)? sink;

  void d(String message) {
    if (!enabled) return;
    final line = '[aqua_chat] $message';
    final s = sink;
    if (s != null) {
      s(line);
    } else {
      debugPrint(line);
    }
  }
}

final Random _secureRandom = Random.secure();

/// UUID v4 на `Random.secure()`.
String uuidV4([Random? random]) {
  final r = random ?? _secureRandom;
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
  final s = StringBuffer();
  for (var i = 0; i < 16; i++) {
    if (i == 4 || i == 6 || i == 8 || i == 10) s.write('-');
    s.write(h(i));
  }
  return s.toString();
}

/// Ошибка обращения к серверу ассистента (раздел 4.3 контракта).
///
/// Кроме кодов сервера бывают служебные: `NETWORK` (нет связи, таймаут,
/// статус 0) и `TOKEN_UNAVAILABLE` (tokenProvider бросил исключение, статус 0).
class AquaChatApiException implements Exception {
  const AquaChatApiException(this.code, this.status, {this.retryAfter});

  final String code;
  final int status;
  final Duration? retryAfter;

  bool get isTokenError =>
      code == 'TOKEN_EXPIRED' ||
      code == 'TOKEN_INVALID' ||
      code == 'TOKEN_REVOKED';

  bool get isNetwork => code == 'NETWORK';

  @override
  String toString() => 'AquaChatApiException($code, $status)';
}

/// Хранилище небольших значений (guest_id, device_id).
///
/// В 0.1 пакет не зависит от защищённого хранилища: приложение может передать
/// свою реализацию (пример на flutter_secure_storage — в doc/INTEGRATION.md).
abstract class AquaChatStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Хранилище в памяти по умолчанию: гостевая лента не переживёт перезапуск.
class InMemoryAquaChatStorage implements AquaChatStorage {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }
}

const String kGuestIdKey = 'aqua_chat.guest_id';
const String kDeviceIdKey = 'aqua_chat.device_id';

/// Текущий гостевой идентификатор: синхронный кэш поверх хранилища.
class GuestIdHolder {
  GuestIdHolder(this._storage, this._log);

  AquaChatStorage _storage;
  final AquaLog _log;
  String? value;

  /// Гостевой id, на `merge_guest_id` которого сервер уже ответил
  /// `merged: false` (в этой версии сервер гостевую ленту не присоединяет):
  /// повторно его не отправляем.
  String? mergeDeclinedFor;

  void useStorage(AquaChatStorage s) => _storage = s;

  Future<void> load() async {
    try {
      value = await _storage.read(kGuestIdKey);
    } catch (e) {
      _log.d('storage read failed: ${e.runtimeType}');
    }
  }

  Future<void> set(String id) async {
    value = id;
    try {
      await _storage.write(kGuestIdKey, id);
    } catch (e) {
      _log.d('storage write failed: ${e.runtimeType}');
    }
  }

  Future<void> clear() async {
    value = null;
    mergeDeclinedFor = null;
    try {
      await _storage.delete(kGuestIdKey);
    } catch (e) {
      _log.d('storage delete failed: ${e.runtimeType}');
    }
  }
}

/// Ответы потока `/events`, после которых переподключаться бесполезно:
/// клиент вне пилота (`403 NOT_AVAILABLE`), канал не включён (`404 NOT_FOUND`),
/// нужен токен (`401 TOKEN_REQUIRED`).
bool isTerminalChannelError(AquaChatApiException e) =>
    (e.status == 403 && e.code == 'NOT_AVAILABLE') ||
    (e.status == 404 && e.code == 'NOT_FOUND') ||
    (e.status == 401 && e.code == 'TOKEN_REQUIRED');

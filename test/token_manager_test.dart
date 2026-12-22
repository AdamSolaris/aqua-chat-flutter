import 'dart:async';

import 'package:aqua_chat/src/core/token_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  final start = DateTime.utc(2026, 12, 21, 10);

  test('jwtExpiry читает exp без проверки подписи', () {
    final exp = start.add(const Duration(minutes: 10));
    expect(jwtExpiry(makeJwt(exp)), exp);
    expect(jwtExpiry('not-a-jwt'), isNull);
    expect(jwtExpiry('a.b.c'), isNull);
  });

  test('токен с exp через 10 минут обновляется за 5 минут до срока', () async {
    final clock = FakeClock(start);
    var calls = 0;
    final tm = TokenManager(
      clock: clock,
      provider: () async {
        calls++;
        return makeJwt(clock.now().add(const Duration(minutes: 10)),
            tag: '$calls');
      },
    );
    final first = await tm.acquire();
    expect(calls, 1);
    clock.advance(const Duration(minutes: 4));
    final again = await tm.acquire();
    expect(calls, 1);
    expect(again.token, first.token);
    clock.advance(const Duration(minutes: 2)); // осталось 4 мин < 5 мин
    final refreshed = await tm.acquire();
    expect(calls, 2);
    expect(refreshed.token, isNot(first.token));
  });

  test('пять параллельных отказов: один вызов tokenProvider', () async {
    final clock = FakeClock(start);
    var calls = 0;
    final tm = TokenManager(
      clock: clock,
      provider: () async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return makeJwt(start.add(const Duration(hours: 1)), tag: '$calls');
      },
    );
    final old = (await tm.acquire()).token;
    expect(calls, 1);
    final results = await Future.wait(
      List<Future<TokenResult>>.generate(
          5, (_) => tm.refreshAfterRejection(old)),
    );
    expect(calls, 2);
    expect(results.map((r) => r.token).toSet(), hasLength(1));
    expect(results.first.token, isNot(old));
  });

  test('исключение tokenProvider: недоступен, не гость; затем успех', () async {
    var fail = true;
    final tm = TokenManager(provider: () async {
      if (fail) throw StateError('network');
      return makeJwt(start.add(const Duration(hours: 1)));
    });
    final r = await tm.acquire();
    expect(r.unavailable, isTrue);
    expect(r.isGuest, isFalse);
    fail = false;
    final ok = await tm.acquire();
    expect(ok.token, isNotNull);
    expect(ok.unavailable, isFalse);
  });

  test(
      'null без токена до этого: гость; null после входа: недоступен до logout',
      () async {
    String? value;
    final tm = TokenManager(provider: () async => value);
    expect((await tm.acquire()).isGuest, isTrue);
    value = makeJwt(start.add(const Duration(seconds: 1)));
    expect((await tm.acquire()).token, isNotNull);
    value = null;
    final r = await tm.refreshAfterRejection(null);
    expect(r.unavailable, isTrue);
    tm.logout();
    expect((await tm.acquire()).isGuest, isTrue);
  });

  group('срок обновления и сбои провайдера', () {
    test('токен на 60 с обновляется через 30 с, а не при каждом запросе',
        () async {
      final clock = FakeClock(start);
      var calls = 0;
      final tm = TokenManager(
        clock: clock,
        provider: () async {
          calls++;
          return makeJwt(clock.now().add(const Duration(seconds: 60)),
              tag: '$calls');
        },
      );
      await tm.acquire();
      await tm.acquire();
      await tm.acquire();
      expect(calls, 1);
      expect(tm.timeUntilRefresh(), const Duration(seconds: 30));
      clock.advance(const Duration(seconds: 29));
      await tm.acquire();
      expect(calls, 1);
      clock.advance(const Duration(seconds: 2));
      await tm.acquire();
      expect(calls, 2);
    });

    test('таймер не короче 15 секунд даже для почти истёкшего токена',
        () async {
      final clock = FakeClock(start);
      final short = TokenManager(
        clock: clock,
        provider: () async =>
            makeJwt(clock.now().add(const Duration(seconds: 10))),
      );
      await short.acquire();
      expect(short.timeUntilRefresh(), const Duration(seconds: 15));
      final expired = TokenManager(
        clock: clock,
        provider: () async =>
            makeJwt(clock.now().subtract(const Duration(minutes: 1))),
      );
      await expired.acquire();
      expect(expired.timeUntilRefresh(), const Duration(seconds: 15));
    });

    test('провайдер падает: пауза растёт, запросы не бьют провайдера',
        () async {
      final clock = FakeClock(start);
      var calls = 0;
      var fail = false;
      final tm = TokenManager(
        clock: clock,
        provider: () async {
          calls++;
          if (fail) throw StateError('offline');
          return makeJwt(clock.now().add(const Duration(minutes: 10)));
        },
      );
      await tm.acquire();
      expect(calls, 1);
      clock.advance(const Duration(minutes: 6)); // токен жив, но пора обновить
      fail = true;
      final r = await tm.acquire();
      expect(r.token, isNotNull, reason: 'старый токен ещё годится');
      expect(calls, 2);
      await tm.acquire();
      await tm.acquire();
      expect(calls, 2, reason: 'пауза после сбоя');
      expect(tm.timeUntilRefresh(), const Duration(seconds: 15));
      clock.advance(const Duration(seconds: 16));
      await tm.acquire();
      expect(calls, 3);
      expect(tm.timeUntilRefresh(), const Duration(seconds: 30));
      clock.advance(const Duration(seconds: 31));
      await tm.acquire();
      expect(calls, 4);
      expect(tm.timeUntilRefresh(), const Duration(seconds: 60));
      // Провайдер ожил: пауза сброшена.
      fail = false;
      clock.advance(const Duration(seconds: 61));
      await tm.acquire();
      expect(tm.timeUntilRefresh(), isNot(const Duration(seconds: 60)));
    });

    test('токен истёк во время паузы: провайдер не зовётся на каждый запрос',
        () async {
      final clock = FakeClock(start);
      var calls = 0;
      var fail = false;
      final tm = TokenManager(
        clock: clock,
        provider: () async {
          calls++;
          if (fail) throw StateError('offline');
          return makeJwt(clock.now().add(const Duration(minutes: 1)));
        },
      );
      await tm.acquire();
      clock.advance(const Duration(seconds: 40));
      fail = true;
      await tm.acquire(); // сбой, токен ещё жив
      expect(calls, 2);
      clock.advance(
          const Duration(seconds: 25)); // токен истёк, пауза 15 с прошла
      expect((await tm.acquire()).unavailable, isTrue);
      expect(calls, 3);
      // Пока идёт новая пауза, запросы провайдера не бьют.
      for (var i = 0; i < 5; i++) {
        expect((await tm.acquire()).unavailable, isTrue);
      }
      expect(calls, 3);
    });

    test('null после входа тоже считается сбоем с паузой', () async {
      final clock = FakeClock(start);
      String? value = makeJwt(start.add(const Duration(minutes: 10)));
      final tm = TokenManager(clock: clock, provider: () async => value);
      await tm.acquire();
      value = null;
      clock.advance(const Duration(minutes: 6));
      final r = await tm.acquire();
      expect(r.unavailable, isTrue);
      expect(tm.timeUntilRefresh(), const Duration(seconds: 15));
    });
  });

  group('смена сессии', () {
    test('logout во время запроса токена: результат отбрасывается', () async {
      final gate = Completer<String?>();
      var calls = 0;
      final tm = TokenManager(provider: () {
        calls++;
        return calls == 1
            ? gate.future
            : Future<String?>.value(
                makeJwt(start.add(const Duration(hours: 1)), tag: 'new'));
      });
      final f = tm.acquire();
      tm.logout();
      gate.complete(makeJwt(start.add(const Duration(hours: 1)), tag: 'old'));
      final r = await f;
      expect(r.unavailable, isTrue);
      expect(tm.hasToken, isFalse);
      final next = await tm.acquire();
      expect(next.token, contains('sig'));
      expect(calls, 2);
    });

    test('новый провайдер во время запроса: токен старого не принимается',
        () async {
      final gate = Completer<String?>();
      final tm = TokenManager(provider: () => gate.future);
      final old = tm.acquire();
      final tokenB = makeJwt(start.add(const Duration(hours: 1)), tag: 'b');
      tm.replaceProvider(() async => tokenB);
      final fresh = await tm.acquire();
      expect(fresh.token, tokenB);
      gate.complete(makeJwt(start.add(const Duration(hours: 1)), tag: 'a'));
      expect((await old).unavailable, isTrue);
      expect(tm.currentToken, tokenB);
    });
  });
}

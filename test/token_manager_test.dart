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
}

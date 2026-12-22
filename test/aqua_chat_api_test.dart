import 'dart:async';

import 'package:aqua_chat/aqua_chat.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers.dart';

/// Имитация RemoteMessage из firebase_messaging: пакет читает `data` динамически.
class FakeRemoteMessage {
  FakeRemoteMessage(this.data, {this.messageId});
  final Map<String, dynamic> data;
  final String? messageId;
}

Future<void> start(http.Client client, {List<String>? log}) {
  return AquaChat.startUp(
    channelKey: 'ck_test',
    serverUrl: Uri.parse('https://chat.example.test'),
    tokenProvider: () async => null,
    appVersion: '2.14.0+512',
    debugLog: log != null,
    httpClient: client,
    logSink: log?.add,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(AquaChat.resetForTest);

  group('handlePush', () {
    test('до startUp: без исключения, наши данные распознаются', () {
      expect(
          AquaChat.handlePush(
              FakeRemoteMessage(<String, dynamic>{'aqua_chat': '1'})),
          isTrue);
      expect(AquaChat.handlePush(<String, dynamic>{'x': 1}), isFalse);
      expect(() => AquaChat.setPushToken('t'), returnsNormally);
    });

    test('Map, объект с .data, Map<Object?, Object?> и чужой объект', () async {
      final calls = <String>[];
      await start(MockClient((r) async {
        calls.add(r.url.path);
        return http.Response('{"unread_count": 2}', 200,
            headers: <String, String>{'content-type': 'application/json'});
      }));
      expect(
          AquaChat.handlePush(
              <String, dynamic>{'aqua_chat': '1', 'unread_count': '3'}),
          isTrue);
      expect(AquaChat.unreadCount.value, 3);
      expect(AquaChat.handlePush(<Object?, Object?>{'aqua_chat': '1'}), isTrue);
      expect(
          AquaChat.handlePush(FakeRemoteMessage(
              <String, dynamic>{'aqua_chat': '1'},
              messageId: 'm1')),
          isTrue);
      expect(AquaChat.handlePush(<String, dynamic>{'other': '1'}), isFalse);
      expect(AquaChat.handlePush(<String, dynamic>{'aqua_chat': '0'}), isFalse);
      expect(AquaChat.handlePush(Object()), isFalse);
      expect(AquaChat.handlePush(42), isFalse);
      expect(
          AquaChat.handlePush(
              FakeRemoteMessage(<String, dynamic>{'foo': 'bar'})),
          isFalse);
      // Счётчик обновляется через GET /unread.
      await waitFor(
          () => calls.where((p) => p.endsWith('/unread')).length >= 2);
      expect(AquaChat.unreadCount.value, 2);
    });

    test(
        'handlePushTap открывает чат (откладывает до навигатора) и возвращает bool',
        () async {
      await start(MockClient((r) async => http.Response('{}', 200)));
      expect(
          AquaChat.handlePushTap(<String, dynamic>{'aqua_chat': '1'}), isTrue);
      expect(AquaChat.debugPendingPushOpen, isTrue);
      expect(AquaChat.handlePushTap(<String, dynamic>{'no': '1'}), isFalse);
    });

    test('холодный старт: push в первые 5 с после startUp считается нажатием',
        () async {
      final clock = FakeClock(DateTime(2026, 12, 22, 12));
      await AquaChat.startUp(
        channelKey: 'ck_test',
        serverUrl: Uri.parse('https://chat.example.test'),
        tokenProvider: () async => null,
        httpClient: MockClient((r) async => http.Response('{}', 200)),
        clock: clock,
      );
      // Первый кадр уже показан, приложение на переднем плане.
      AquaChat.debugFirstFrameRasterized = true;
      expect(AquaChat.debugLooksLikeTap(), isTrue);
      clock.advance(const Duration(seconds: 4));
      expect(AquaChat.debugLooksLikeTap(), isTrue);
      clock.advance(const Duration(seconds: 2));
      expect(AquaChat.debugLooksLikeTap(), isFalse,
          reason: 'через 6 с это обычное уведомление на переднем плане');
    });

    test('startUp: один ChatApi на процесс, сброс «вне пилота»', () async {
      await start(MockClient((r) async =>
          http.Response('{"error":{"code":"NOT_AVAILABLE"}}', 403)));
      final api = AquaChat.debugApi!;
      await waitFor(() => api.unreadBlocked);
      await start(MockClient((r) async => http.Response(
          '{"unread_count": 5}', 200,
          headers: <String, String>{'content-type': 'application/json'})));
      expect(identical(AquaChat.debugApi, api), isTrue);
      await waitFor(() => AquaChat.unreadCount.value == 5);
      expect(api.unreadBlocked, isFalse);
    });

    test('setPushToken только запоминает токен', () async {
      final calls = <String>[];
      await start(MockClient((r) async {
        calls.add('${r.method} ${r.url.path}');
        return http.Response('{}', 200);
      }));
      calls.clear();
      AquaChat.setPushToken('tok', type: AquaPushTokenType.apns);
      expect(AquaChat.debugPushToken, 'tok');
      expect(AquaChat.debugPushTokenType, AquaPushTokenType.apns);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls.where((c) => c.contains('push-devices')), isEmpty);
    });
  });

  group('isAvailable', () {
    test('кэш: два вызова — один запрос; после logout — новый', () async {
      var n = 0;
      await start(MockClient((r) async {
        if (r.url.path.endsWith('/availability')) {
          n++;
          return http.Response('{"available": true}', 200);
        }
        return http.Response('{}', 200);
      }));
      expect(await AquaChat.isAvailable(), isTrue);
      expect(await AquaChat.isAvailable(), isTrue);
      expect(n, 1);
      await AquaChat.logout();
      expect(await AquaChat.isAvailable(), isTrue);
      expect(n, 2);
    });

    test('ошибка сервера и сети — false', () async {
      await start(MockClient((r) async {
        if (r.url.path.endsWith('/availability'))
          return http.Response('{}', 503);
        return http.Response('{}', 200);
      }));
      expect(await AquaChat.isAvailable(), isFalse);
      AquaChat.resetForTest();
      await start(MockClient((r) async {
        if (r.url.path.endsWith('/availability'))
          throw http.ClientException('offline');
        return http.Response('{}', 200);
      }));
      expect(await AquaChat.isAvailable(), isFalse);
    });

    test('таймаут 3 с — false', () async {
      await start(MockClient((r) {
        if (r.url.path.endsWith('/availability')) {
          return Completer<http.Response>().future; // никогда не отвечает
        }
        return Future<http.Response>.value(http.Response('{}', 200));
      }));
      final sw = Stopwatch()..start();
      expect(await AquaChat.isAvailable(), isFalse);
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    }, timeout: const Timeout(Duration(seconds: 10)));
  });

  test('методы до startUp бросают понятный StateError', () async {
    expect(() => AquaChat.isAvailable(), throwsStateError);
    expect(() => AquaChat.logout(), throwsStateError);
    expect(AquaChat.isOpen, isFalse);
  });

  test('startUp: заголовки с appVersion; без appVersion — unknown', () async {
    final seen = <Map<String, String>>[];
    await start(MockClient((r) async {
      seen.add(Map<String, String>.from(r.headers));
      return http.Response('{"unread_count": 0}', 200);
    }));
    await waitFor(() => seen.isNotEmpty);
    expect(seen.first['X-App-Version'], '2.14.0+512');
    AquaChat.resetForTest();
    seen.clear();
    await AquaChat.startUp(
      channelKey: 'ck_test',
      serverUrl: Uri.parse('https://chat.example.test'),
      tokenProvider: () async => null,
      httpClient: MockClient((r) async {
        seen.add(Map<String, String>.from(r.headers));
        return http.Response('{"unread_count": 0}', 200);
      }),
    );
    await waitFor(() => seen.isNotEmpty);
    expect(seen.first['X-App-Version'], 'unknown');
  });

  test('onLink не задан: в debugLog предупреждение, без токенов', () async {
    final lines = <String>[];
    await start(MockClient((r) async => http.Response('{}', 200)), log: lines);
    expect(lines.any((l) => l.contains('onLink is not set')), isTrue);
  });
}

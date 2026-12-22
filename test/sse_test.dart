import 'dart:async';
import 'dart:convert';

import 'package:aqua_chat/src/api/sse_client.dart';
import 'package:aqua_chat/src/core/basics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'helpers.dart';

Stream<List<int>> bytesOf(List<String> parts) =>
    Stream<List<int>>.fromIterable(parts.map(utf8.encode));

void main() {
  group('SseParser', () {
    test('многострочный data, id и event', () async {
      final evs = await SseParser.parse(bytesOf(<String>[
        'id: 5\nevent: message.created\ndata: {"a":\n',
        'data: 1}\n\n',
      ])).toList();
      expect(evs, hasLength(1));
      expect(evs.single.id, '5');
      expect(evs.single.numericId, 5);
      expect(evs.single.event, 'message.created');
      expect(evs.single.data, '{"a":\n1}');
    });

    test('комментарии и пульс не дают событий', () async {
      final evs = await SseParser.parse(bytesOf(<String>[
        ': ping\n\n',
        'event: typing\ndata: {"active":true}\n\n',
        ': ping\n',
      ])).toList();
      expect(evs.map((e) => e.event), <String>['typing']);
      expect(evs.single.id, isNull);
    });

    test('CRLF и разрыв посреди многобайтового символа', () async {
      final all = utf8.encode('event: x\r\ndata: привет\r\n\r\n');
      final cut = 14; // внутри «привет»
      final evs =
          await SseParser.parse(Stream<List<int>>.fromIterable(<List<int>>[
        all.sublist(0, cut),
        all.sublist(cut),
      ])).toList();
      expect(evs.single.data, 'привет');
    });

    test('поле без пробела после двоеточия и незнакомые поля', () async {
      final evs = await SseParser.parse(bytesOf(<String>[
        'retry: 3000\nfoo: bar\nevent:reset\ndata:{"reason":"gap_too_old"}\n\n',
      ])).toList();
      expect(evs.single.event, 'reset');
      expect(evs.single.data, '{"reason":"gap_too_old"}');
    });
  });

  group('RealtimeChannel', () {
    test('обрыв после события N: Last-Event-ID и события без дублей', () async {
      var connection = 0;
      final lastIds = <String?>[];
      final hold = StreamController<List<int>>();
      final h = Harness(handler: (req) {
        if (!req.path.endsWith('/events')) return errorRes('NOT_FOUND', 404);
        connection++;
        lastIds.add(req.headers['Last-Event-ID']);
        if (connection == 1) {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              utf8.encode(
                  'id: 1\nevent: unread.changed\ndata: {"unread_count":1}\n\n'),
              utf8.encode(
                  'id: 2\nevent: unread.changed\ndata: {"unread_count":2}\n\n'),
            ]),
            200,
          );
        }
        hold.add(utf8.encode(
          'id: 2\nevent: unread.changed\ndata: {"unread_count":2}\n\n'
          'id: 3\nevent: unread.changed\ndata: {"unread_count":3}\n\n',
        ));
        return http.StreamedResponse(hold.stream, 200);
      });
      final got = <int>[];
      final ch = RealtimeChannel(
        transport: h.transport,
        log: h.log,
        backoffBase: const Duration(milliseconds: 1),
        onEvent: (e) {
          if (e.id != null) got.add(e.id!);
        },
      );
      ch.start(0);
      await waitFor(() => got.length >= 3);
      ch.stop();
      unawaited(hold.close());
      expect(got, <int>[1, 2, 3]);
      expect(lastIds[0], isNull);
      expect(lastIds[1], '2');
    });

    test('нет данных дольше пульса: переподключение', () async {
      var connections = 0;
      final holds = <StreamController<List<int>>>[];
      final h = Harness(handler: (req) {
        connections++;
        final c = StreamController<List<int>>();
        holds.add(c);
        c.add(utf8.encode(': ping\n\n'));
        return http.StreamedResponse(c.stream, 200);
      });
      final ch = RealtimeChannel(
        transport: h.transport,
        log: h.log,
        pulseTimeout: const Duration(milliseconds: 40),
        shortLived: Duration.zero,
        backoffBase: const Duration(milliseconds: 1),
      );
      ch.start(0);
      await waitFor(() => connections >= 2);
      ch.stop();
      for (final c in holds) {
        unawaited(c.close());
      }
      expect(connections, greaterThanOrEqualTo(2));
    });

    test('три коротких соединения подряд: переход на опрос', () async {
      var sse = 0;
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/events/poll')) {
          return jsonRes(<String, dynamic>{
            'events': <dynamic>[
              <String, dynamic>{
                'id': 7,
                'event': 'unread.changed',
                'data': <String, dynamic>{'unread_count': 4},
              },
            ],
            'reset': false,
          });
        }
        sse++;
        return http.StreamedResponse(const Stream<List<int>>.empty(), 200);
      });
      final got = <int>[];
      final ch = RealtimeChannel(
        transport: h.transport,
        log: h.log,
        backoffBase: const Duration(milliseconds: 1),
        pollInterval: const Duration(milliseconds: 5),
        onEvent: (e) {
          if (e.id != null) got.add(e.id!);
        },
      );
      ch.start(0);
      await waitFor(() => got.isNotEmpty);
      expect(ch.mode, ChannelMode.poll);
      expect(sse, 3);
      final poll = h.where('GET', '/events/poll').first;
      expect(poll.url.queryParameters['after'], '0');
      await waitFor(() => h.where('GET', '/events/poll').length >= 2);
      expect(h.where('GET', '/events/poll').last.url.queryParameters['after'],
          '7');
      ch.stop();
      expect(got, <int>[7]); // повторный опрос не дублирует событие
    });

    test('нет ни байта за 20 с (в тесте 30 мс): сразу опрос', () async {
      final holds = <StreamController<List<int>>>[];
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/events/poll')) {
          return jsonRes(
              <String, dynamic>{'events': <dynamic>[], 'reset': false});
        }
        final c = StreamController<List<int>>();
        holds.add(c);
        return http.StreamedResponse(c.stream, 200);
      });
      final ch = RealtimeChannel(
        transport: h.transport,
        log: h.log,
        firstByteTimeout: const Duration(milliseconds: 30),
        pollInterval: const Duration(milliseconds: 5),
      );
      ch.start(0);
      await waitFor(() => ch.mode == ChannelMode.poll);
      ch.stop();
      for (final c in holds) {
        unawaited(c.close());
      }
    });

    test('session.ended завершает поток и не переподключается сам', () async {
      var connections = 0;
      final h = Harness(handler: (req) {
        connections++;
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode(
              'event: session.ended\ndata: {"reason":"token_expired"}\n\n')),
          200,
        );
      });
      final events = <String>[];
      final ch = RealtimeChannel(
        transport: h.transport,
        log: h.log,
        onEvent: (e) => events.add(e.event),
      );
      ch.start(0);
      await waitFor(() => events.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(events, <String>['session.ended']);
      expect(connections, 1);
      expect(ch.isRunning, isFalse);
    });

    test('заголовки: токен или гость, никогда оба', () async {
      final h = Harness(
        handler: (req) => jsonRes(<String, dynamic>{}),
        tokenProvider: () async =>
            makeJwt(DateTime.now().add(const Duration(hours: 1))),
      );
      h.guest.value = 'g_abc';
      await h.transport.send('GET', '/unread');
      final r = h.requests.single;
      expect(r.headers['X-Chat-Token'], isNotNull);
      expect(r.headers.containsKey('X-Guest-Id'), isFalse);
      expect(r.headers['X-Channel-Key'], 'ck_test_key');
      expect(r.headers['X-SDK-Version'], aquaChatSdkVersion);
      expect(r.headers['X-SDK-Platform'], 'android');
      expect(r.headers['X-App-Version'], '2.14.0+512');
      expect(
          r.headers['X-Request-Id'],
          matches(RegExp(
              r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));

      final g = Harness(handler: (req) => jsonRes(<String, dynamic>{}));
      g.guest.value = 'g_abc';
      await g.transport.send('GET', '/unread');
      expect(g.requests.single.headers['X-Guest-Id'], 'g_abc');
      expect(g.requests.single.headers.containsKey('X-Chat-Token'), isFalse);
    });

    test('ошибка 429 несёт retryAfter', () async {
      final h = Harness(
          handler: (req) =>
              errorRes('RATE_LIMITED', 429, {'retry-after': '7'}));
      try {
        await h.transport.send('GET', '/unread');
        fail('ожидалось исключение');
      } on AquaChatApiException catch (e) {
        expect(e.code, 'RATE_LIMITED');
        expect(e.status, 429);
        expect(e.retryAfter, const Duration(seconds: 7));
      }
    });
  });
}

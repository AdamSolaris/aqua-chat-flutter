import 'dart:async';
import 'dart:convert';

import 'package:aqua_chat/src/api/sse_client.dart';
import 'package:aqua_chat/src/core/basics.dart';
import 'package:aqua_chat/src/core/chat_controller.dart';
import 'package:aqua_chat/src/core/feed_store.dart';
import 'package:aqua_chat/src/models.dart';
import 'package:aqua_chat/src/public_types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'helpers.dart';

ChatController makeController(
  Harness h, {
  List<AquaChatEvent>? events,
  ChannelFactory? channelFactory,
  String? orderId,
}) {
  return ChatController(
    api: h.api,
    tokens: h.tokens,
    guest: h.guest,
    log: h.log,
    emit: (e) => events?.add(e),
    setUnread: (_) {},
    orderId: orderId,
    localeCode: 'ru',
    channelFactory: channelFactory,
    sendRetryBase: const Duration(milliseconds: 5),
    reconnectBase: const Duration(milliseconds: 5),
  );
}

String jwt() => makeJwt(DateTime.now().add(const Duration(hours: 1)));

void main() {
  group('гость и присоединение', () {
    test('гостевой open: guest_id сохранён и уходит в X-Guest-Id', () async {
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(mode: 'guest', guestId: 'g_new'));
        }
        return jsonRes(<String, dynamic>{'unread_count': 0});
      });
      final c = makeController(h);
      await c.open();
      expect(c.phase, ChatPhase.ready);
      expect(c.isGuestMode, isTrue);
      expect(h.guest.value, 'g_new');
      expect(await h.storage.read(kGuestIdKey), 'g_new');
      expect(h.requests.first.headers.containsKey('X-Guest-Id'), isFalse);
      await c.api.unread();
      expect(h.requests.last.headers['X-Guest-Id'], 'g_new');
      c.dispose();
    });

    test('вход: open с merge_guest_id, при merged:true guest_id удалён',
        () async {
      final h = Harness(
        tokenProvider: () async => jwt(),
        handler: (req) => jsonRes(openJson(merged: true)),
      );
      await h.storage.write(kGuestIdKey, 'g_old');
      await h.guest.load();
      final c = makeController(h, orderId: 'ORD-1');
      await c.open();
      final r = h.requests.single;
      expect(r.json['merge_guest_id'], 'g_old');
      expect(r.json['order_id'], 'ORD-1');
      expect(r.json['locale'], 'ru');
      expect(r.headers['X-Chat-Token'], isNotNull);
      expect(r.headers.containsKey('X-Guest-Id'), isFalse);
      expect(h.guest.value, isNull);
      expect(await h.storage.read(kGuestIdKey), isNull);
      c.dispose();
    });

    test('409 GUEST_MERGED_ELSEWHERE: guest_id удалён, open без merge_guest_id',
        () async {
      var n = 0;
      final h = Harness(
        tokenProvider: () async => jwt(),
        handler: (req) {
          n++;
          if (n == 1) return errorRes('GUEST_MERGED_ELSEWHERE', 409);
          return jsonRes(openJson());
        },
      );
      await h.storage.write(kGuestIdKey, 'g_old');
      await h.guest.load();
      final c = makeController(h);
      await c.open();
      expect(h.requests, hasLength(2));
      expect(h.requests[0].json['merge_guest_id'], 'g_old');
      expect(h.requests[1].json['merge_guest_id'], isNull);
      expect(h.guest.value, isNull);
      expect(c.phase, ChatPhase.ready);
      c.dispose();
    });

    test('merged:false: тот же guest_id больше не отправляется', () async {
      final h = Harness(
        tokenProvider: () async => jwt(),
        handler: (req) => jsonRes(openJson(merged: false)),
      );
      await h.storage.write(kGuestIdKey, 'g_old');
      await h.guest.load();
      final c = makeController(h);
      await c.open();
      await c.open(silent: true);
      expect(h.requests[0].json['merge_guest_id'], 'g_old');
      expect(h.requests[1].json['merge_guest_id'], isNull);
      // Новый гостевой id снова может быть присоединён.
      await h.guest.set('g_other');
      await c.open(silent: true);
      expect(h.requests[2].json['merge_guest_id'], 'g_other');
      c.dispose();
    });

    test('GUEST_INVALID: сброс и новый гостевой open', () async {
      var n = 0;
      final h = Harness(handler: (req) {
        n++;
        if (n == 1) return errorRes('GUEST_INVALID', 403);
        return jsonRes(openJson(mode: 'guest', guestId: 'g_fresh'));
      });
      h.guest.value = 'g_stale';
      final c = makeController(h);
      await c.open();
      expect(h.requests[0].headers['X-Guest-Id'], 'g_stale');
      expect(h.requests[1].headers.containsKey('X-Guest-Id'), isFalse);
      expect(h.guest.value, 'g_fresh');
      c.dispose();
    });

    test('исключение tokenProvider: недоступен, гостевого open нет', () async {
      final h = Harness(
        tokenProvider: () async => throw StateError('offline'),
        handler: (req) => jsonRes(openJson()),
      );
      final c = makeController(h);
      await c.open();
      expect(c.phase, ChatPhase.unavailable);
      expect(h.requests, isEmpty);
      c.dispose();
    });

    test('426: «Обновите приложение», повторов нет', () async {
      final h = Harness(handler: (req) => errorRes('SDK_UNSUPPORTED', 426));
      final c = makeController(h);
      await c.open();
      expect(c.phase, ChatPhase.updateRequired);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.requests, hasLength(1));
      c.dispose();
    });

    test('503 «недоступен»: автоповтор приводит к рабочему состоянию',
        () async {
      var n = 0;
      final h = Harness(handler: (req) {
        n++;
        if (n == 1) return errorRes('SERVICE_UNAVAILABLE', 503);
        return jsonRes(openJson());
      });
      final c = makeController(h);
      await c.open();
      expect(c.phase, ChatPhase.unavailable);
      await waitFor(() => c.phase == ChatPhase.ready);
      c.dispose();
    });
  });

  group('отправка', () {
    test('повтор после сбоя идёт с тем же client_message_id', () async {
      var fail = true;
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.path.endsWith('/messages') && req.method == 'POST') {
          if (fail) {
            fail = false;
            throw http.ClientException('offline');
          }
          final b = req.json;
          return jsonRes(<String, dynamic>{
            'item': feedItemJson('srv:1',
                eventId: 11,
                role: 'client',
                text: b['text'] as String,
                cmid: b['client_message_id'] as String),
            'event_id': 11,
          }, 202);
        }
        return jsonRes(<String, dynamic>{});
      });
      final events = <AquaChatEvent>[];
      final c = makeController(h, events: events);
      await c.open();
      c.sendText('Где мой заказ?');
      expect(c.store.items.single.sendState, SendState.sending);
      await waitFor(() => h.where('POST', '/messages').length >= 2);
      await waitFor(() => c.store.items.every((e) => !e.isLocal));
      final posts = h.where('POST', '/messages').toList();
      expect(posts[0].json['client_message_id'],
          posts[1].json['client_message_id']);
      expect(c.store.items.single.id, 'srv:1');
      expect(c.store.items.single.sendState, SendState.sent);
      expect(events.where((e) => e.name == 'message_sent').single.params,
          <String, String>{'kind': 'text'});
      c.dispose();
    });

    test('три реплики без сети уходят по порядку после восстановления',
        () async {
      var online = false;
      final sent = <String>[];
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          if (!online) throw http.ClientException('offline');
          final b = req.json;
          sent.add(b['text'] as String);
          return jsonRes(<String, dynamic>{
            'item': feedItemJson('srv:${sent.length}',
                eventId: 20 + sent.length,
                role: 'client',
                text: b['text'] as String,
                cmid: b['client_message_id'] as String),
            'event_id': 20 + sent.length,
          }, 202);
        }
        return jsonRes(<String, dynamic>{});
      });
      final c = makeController(h);
      await c.open();
      c.sendText('один');
      c.sendText('два');
      c.sendText('три');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(sent, isEmpty);
      online = true;
      await waitFor(() => sent.length == 3);
      expect(sent, <String>['один', 'два', 'три']);
      await waitFor(() => c.store.items.every((e) => !e.isLocal));
      expect(c.store.items.map((e) => e.message!.text),
          <String>['один', 'два', 'три']);
      c.dispose();
    });

    test('карточка: reply_to.kind = card, кнопки гаснут, текст = payload',
        () async {
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(items: <Map<String, dynamic>>[
            feedItemJson('a:1',
                text: 'По какому заказу?',
                cards: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 'ORD-1',
                    'title': 'Заказ 1',
                    'payload': 'Заказ №1'
                  },
                ],
                quickReplies: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 'o',
                    'label': 'Другой',
                    'payload': 'Другой'
                  },
                ]),
          ]));
        }
        final b = req.json;
        return jsonRes(<String, dynamic>{
          'item': feedItemJson('srv:9',
              eventId: 12,
              role: 'client',
              text: 'Заказ №1',
              cmid: b['client_message_id'] as String),
        }, 202);
      });
      final events = <AquaChatEvent>[];
      final c = makeController(h, events: events);
      await c.open();
      expect(c.store.activeInteractive?.id, 'a:1');
      c.sendReply(kind: 'card', id: 'ORD-1', payload: 'Заказ №1');
      expect(c.store.items.last.message!.text, 'Заказ №1');
      expect(c.store.activeInteractive, isNull);
      await waitFor(() => h.where('POST', '/messages').isNotEmpty);
      final body = h.where('POST', '/messages').single.json;
      expect(body['reply_to'], <String, dynamic>{
        'kind': 'card',
        'id': 'ORD-1',
        'payload': 'Заказ №1'
      });
      expect(body['text'], '');
      await waitFor(() => events.any((e) => e.name == 'message_sent'));
      expect(events.last.params['kind'], 'card');
      c.dispose();
    });
  });

  group('события аналитики и поток', () {
    test('chat_opened, handed_to_specialist без текстов и токенов', () async {
      final token = jwt();
      final hold = StreamController<List<int>>();
      final h = Harness(
        tokenProvider: () async => token,
        handler: (req) {
          if (req.path.endsWith('/open'))
            return jsonRes(openJson(lastEventId: 5));
          if (req.path.endsWith('/events')) {
            hold.add(utf8.encode(
                'id: 6\nevent: handoff.changed\ndata: {"handoff":{"status":"waiting","after_hours":true,"opens_at":"2026-12-22T08:00:00+03:00"}}\n\n'
                'id: 7\nevent: message.created\ndata: {"item":${jsonEncode(feedItemJson('srv:7', eventId: 7, role: 'specialist', text: 'Секретный текст'))}}\n\n'));
            return http.StreamedResponse(hold.stream, 200);
          }
          return jsonRes(<String, dynamic>{});
        },
      );
      final events = <AquaChatEvent>[];
      final c = makeController(
        h,
        events: events,
        channelFactory: (onEvent, onError) => RealtimeChannel(
            transport: h.transport,
            log: h.log,
            onEvent: onEvent,
            onError: onError),
      );
      await c.open();
      await waitFor(() => c.handoff != null && c.store.length == 1);
      expect(events.map((e) => e.name),
          <String>['chat_opened', 'handed_to_specialist']);
      expect(events.first.params,
          <String, String>{'source': 'button', 'mode': 'client'});
      expect(c.handoff!.afterHours, isTrue);
      expect(h.where('GET', '/events').single.headers['Last-Event-ID'], '5');
      for (final e in events) {
        expect(e.toString().contains(token), isFalse);
        expect(e.toString().contains('Секретный'), isFalse);
      }
      c.dispose();
      unawaited(hold.close());
    });

    test('страж: токен, push-токен и тексты не попадают в debugLog', () async {
      final lines = <String>[];
      final t1 =
          makeJwt(DateTime.now().add(const Duration(hours: 1)), tag: 'one');
      final t2 =
          makeJwt(DateTime.now().add(const Duration(hours: 1)), tag: 'two');
      var provided = 0;
      var expiredOnce = false;
      var failSend = true;
      final h = Harness(
        logLines: lines,
        tokenProvider: () async => (++provided == 1) ? t1 : t2,
        handler: (req) {
          if (req.path.endsWith('/open')) {
            if (!expiredOnce) {
              expiredOnce = true;
              return errorRes('TOKEN_EXPIRED', 401);
            }
            return jsonRes(openJson());
          }
          if (req.method == 'POST') {
            if (failSend) {
              failSend = false;
              throw http.ClientException('offline sekret-message');
            }
            return jsonRes(<String, dynamic>{
              'item': feedItemJson('srv:1',
                  role: 'client',
                  text: 'Личное сообщение',
                  cmid: req.json['client_message_id'] as String),
            }, 202);
          }
          return jsonRes(<String, dynamic>{});
        },
      );
      final c = makeController(h);
      await c.open();
      c.sendText('Личное сообщение');
      await waitFor(() => c.store.items.every((e) => !e.isLocal));
      expect(provided, 2);
      expect(lines, isNotEmpty);
      final joined = lines.join('\n');
      for (final secret in <String>[
        t1,
        t2,
        'Личное сообщение',
        'sekret-message',
        'ck_test_key'
      ]) {
        expect(joined.contains(secret), isFalse,
            reason: 'в журнале найдено секретное значение');
      }
      // Подпись токена тоже не должна встречаться.
      expect(joined.contains('sigone'), isFalse);
      expect(joined.contains('sigtwo'), isFalse);
      c.dispose();
    });
  });

  group('FeedStore', () {
    test('дедуп по id и порядок', () {
      final s = FeedStore();
      s.addAll(<FeedItem>[
        FeedItem.fromJson(feedItemJson('b', eventId: 2))!,
        FeedItem.fromJson(feedItemJson('a', eventId: 1))!,
      ]);
      s.upsert(
          FeedItem.fromJson(feedItemJson('b', eventId: 2, text: 'новый'))!);
      expect(s.items.map((e) => e.id), <String>['a', 'b']);
      expect(s.items.last.message!.text, 'новый');
    });

    test(
        '500 элементов постранично (event_id 0, одно время): '
        'каждый ровно один раз, порядок верный', () {
      final s = FeedStore();
      final at = DateTime.utc(2026, 12, 21, 10).toIso8601String();
      // Сервер отдаёт страницы от новых к старым, у истории event_id равен 0.
      for (var page = 9; page >= 0; page--) {
        final items = <FeedItem>[
          for (var i = 49; i >= 0; i--)
            FeedItem.fromJson(
                feedItemJson('m:${page * 50 + i}', eventId: 0, createdAt: at))!,
        ];
        s.addPage(items, older: page != 9);
      }
      s.upsert(FeedItem.fromJson(feedItemJson('live', eventId: 600))!);
      expect(s.length, 501);
      for (var i = 0; i < 500; i++) {
        expect(s.items[i].id, 'm:$i');
      }
      expect(s.items.last.id, 'live');
    });
  });
}

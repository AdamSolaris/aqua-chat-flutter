// Регрессионные тесты по итогам проверки пакета: каждый падает без своей правки.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aqua_chat/src/api/sse_client.dart';
import 'package:aqua_chat/src/api/transport.dart';
import 'package:aqua_chat/src/core/attachment_cache.dart';
import 'package:aqua_chat/src/core/basics.dart';
import 'package:aqua_chat/src/core/chat_controller.dart';
import 'package:aqua_chat/src/core/feed_store.dart';
import 'package:aqua_chat/src/core/photos.dart';
import 'package:aqua_chat/src/models.dart';
import 'package:aqua_chat/src/ui/feed_widgets.dart' show formatDay;
import 'package:aqua_chat/src/ui/markdown.dart';
import 'package:aqua_chat/src/ui/texts.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/material.dart' show DefaultMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'helpers.dart';
import 'photos_test.dart' show FakePicker, attRes, jpeg;

String jwt2(String id) =>
    makeJwt(DateTime.now().add(const Duration(hours: 1)), tag: id, id: id);

String jwt([String tag = 'a']) =>
    makeJwt(DateTime.now().add(const Duration(hours: 1)), tag: tag);

ChatController ctl(
  Harness h, {
  PhotoPicker? picker,
  ChannelFactory? channelFactory,
  Duration reconnectBase = const Duration(milliseconds: 5),
}) {
  return ChatController(
    api: h.api,
    tokens: h.tokens,
    guest: h.guest,
    log: h.log,
    emit: (_) {},
    setUnread: (_) {},
    photoPicker: picker,
    channelFactory: channelFactory,
    sendRetryBase: const Duration(milliseconds: 5),
    reconnectBase: reconnectBase,
  );
}

ChannelFactory sse(Harness h) => (onEvent, onError) => RealtimeChannel(
      transport: h.transport,
      log: h.log,
      onEvent: onEvent,
      onError: onError,
      backoffBase: const Duration(milliseconds: 1),
    );

http.StreamedResponse postOk(Req req, {int ev = 100}) {
  final b = req.json;
  return jsonRes(<String, dynamic>{
    'item': feedItemJson('srv:${b['client_message_id']}',
        eventId: ev,
        role: 'client',
        text: (b['text'] as String?) ?? '',
        cmid: b['client_message_id'] as String,
        createdAt: DateTime.now().toUtc().toIso8601String()),
  }, 202);
}

void main() {
  group('сессия: ответы прошлой сессии отбрасываются', () {
    test('logout во время loadOlder: страница не попадает в ленту', () async {
      final gate = Completer<http.StreamedResponse>();
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(
              items: <Map<String, dynamic>>[feedItemJson('m:2', eventId: 0)],
              nextCursor: 'c1'));
        }
        if (req.path.endsWith('/messages') && req.method == 'GET') {
          return gate.future;
        }
        return jsonRes(<String, dynamic>{});
      });
      final c = ctl(h);
      await c.open();
      final f = c.loadOlder();
      await waitFor(() => h.where('GET', '/messages').isNotEmpty);
      await c.restart(wipe: true);
      gate.complete(jsonRes(<String, dynamic>{
        'items': <dynamic>[feedItemJson('old:1', eventId: 0)],
        'next_cursor': null,
      }));
      await f;
      expect(c.store.isEmpty, isTrue);
      expect(c.nextCursor, isNull);
      expect(c.loadingOlder, isFalse);
      c.dispose();
    });

    test('logout во время отправки: ответ POST не оживляет реплику', () async {
      final gate = Completer<http.StreamedResponse>();
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          return gate.future;
        }
        return jsonRes(<String, dynamic>{});
      });
      final c = ctl(h);
      await c.open();
      c.sendText('секрет');
      await waitFor(() => h.where('POST', '/messages').isNotEmpty);
      final cmid =
          h.where('POST', '/messages').single.json['client_message_id'];
      await c.restart(wipe: true);
      gate.complete(jsonRes(<String, dynamic>{
        'item': feedItemJson('srv:1',
            eventId: 5, role: 'client', text: 'секрет', cmid: '$cmid'),
      }, 202));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(c.store.isEmpty, isTrue);
      expect(c.phase, ChatPhase.closed);
      expect(h.where('POST', '/messages'), hasLength(1));
      c.dispose();
    });

    test('logout во время запроса токена: открытие не идёт на сервер',
        () async {
      final gate = Completer<String?>();
      var calls = 0;
      final h = Harness(
        tokenProvider: () {
          calls++;
          return gate.future;
        },
        handler: (req) => jsonRes(openJson()),
      );
      final c = ctl(h);
      final f = c.open();
      await waitFor(() => calls == 1);
      h.tokens.logout();
      await c.restart(wipe: true);
      gate.complete(jwt());
      await f;
      expect(h.requests, isEmpty);
      expect(c.phase, ChatPhase.closed);
      c.dispose();
    });

    test('logout не зовёт tokenProvider сам: чат закрыт до open()', () async {
      var calls = 0;
      final h = Harness(
        tokenProvider: () async {
          calls++;
          return jwt('$calls');
        },
        handler: (req) => jsonRes(openJson()),
      );
      final c = ctl(h);
      await c.open();
      expect(calls, 1);
      final before = h.requests.length;
      h.tokens.logout();
      await c.restart(wipe: true);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(calls, 1);
      expect(h.requests.length, before);
      expect(c.phase, ChatPhase.closed);
      await c.ensureOpen();
      expect(calls, 2);
      expect(c.phase, ChatPhase.ready);
      c.dispose();
    });
  });

  group('токен и поток', () {
    ChatController withStream(Harness h) => ctl(h, channelFactory: sse(h));

    test(
        'session.ended token_expired: токен уже обновлён — провайдер не зовётся',
        () async {
      var calls = 0;
      final holds = <StreamController<List<int>>>[];
      final h = Harness(
        tokenProvider: () async => jwt('${++calls}'),
        handler: (req) {
          if (req.path.endsWith('/open')) {
            return jsonRes(openJson(lastEventId: 1));
          }
          if (req.path.endsWith('/events')) {
            final c = StreamController<List<int>>();
            holds.add(c);
            return http.StreamedResponse(c.stream, 200);
          }
          return jsonRes(<String, dynamic>{});
        },
      );
      final c = withStream(h);
      await c.open();
      await waitFor(() => holds.length == 1);
      // Токен успел обновиться (например, по таймеру экрана).
      await h.tokens.refreshAfterRejection(h.tokens.currentToken);
      expect(calls, 2);
      holds[0].add(utf8.encode(
          'id: 2\nevent: session.ended\ndata: {"reason":"token_expired"}\n\n'));
      await waitFor(() => holds.length == 2);
      expect(calls, 2);
      c.dispose();
      for (final x in holds) {
        unawaited(x.close());
      }
    });

    test(
        'session.ended token_expired: тот же токен — провайдер зовётся один раз',
        () async {
      var calls = 0;
      final holds = <StreamController<List<int>>>[];
      final h = Harness(
        tokenProvider: () async => jwt('${++calls}'),
        handler: (req) {
          if (req.path.endsWith('/open')) {
            return jsonRes(openJson(lastEventId: 1));
          }
          if (req.path.endsWith('/events')) {
            final c = StreamController<List<int>>();
            holds.add(c);
            return http.StreamedResponse(c.stream, 200);
          }
          return jsonRes(<String, dynamic>{});
        },
      );
      final c = withStream(h);
      await c.open();
      await waitFor(() => holds.length == 1);
      holds[0].add(utf8.encode(
          'id: 2\nevent: session.ended\ndata: {"reason":"token_expired"}\n\n'));
      await waitFor(() => holds.length == 2);
      expect(calls, 2);
      c.dispose();
      for (final x in holds) {
        unawaited(x.close());
      }
    });

    test('session.ended с другой причиной: таймер 3 с учтён и снят при dispose',
        () async {
      final holds = <StreamController<List<int>>>[];
      final h = Harness(
        handler: (req) {
          if (req.path.endsWith('/open')) {
            return jsonRes(openJson(lastEventId: 1));
          }
          final c = StreamController<List<int>>();
          holds.add(c);
          return http.StreamedResponse(c.stream, 200);
        },
      );
      final c = withStream(h);
      await c.open();
      await waitFor(() => holds.length == 1);
      holds[0].add(utf8.encode(
          'id: 2\nevent: session.ended\ndata: {"reason":"server_restart"}\n\n'));
      await waitFor(() => c.debugHasActiveTimers);
      c.dispose();
      expect(c.debugHasActiveTimers, isFalse);
      for (final x in holds) {
        unawaited(x.close());
      }
    });

    test('«Печатает…» переживает ответ на отправку и гаснет по typing:false',
        () async {
      final hold = StreamController<List<int>>();
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(lastEventId: 5));
        }
        if (req.path.endsWith('/events')) {
          return http.StreamedResponse(hold.stream, 200);
        }
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          return postOk(req, ev: 7);
        }
        return jsonRes(<String, dynamic>{});
      });
      final c = ctl(h, channelFactory: sse(h));
      await c.open();
      await waitFor(() => h.where('GET', '/events').isNotEmpty);
      // Сначала SSE «печатает», потом ответ 202 на отправку.
      hold.add(utf8.encode('id: 6\nevent: typing\ndata: {"active":true}\n\n'));
      await waitFor(() => c.typing);
      c.sendText('привет');
      await waitFor(() => h.where('POST', '/messages').isNotEmpty);
      await waitFor(() => c.store.items.every((e) => !e.isLocal));
      expect(c.typing, isTrue);
      hold.add(utf8.encode('id: 8\nevent: typing\ndata: {"active":false}\n\n'));
      await waitFor(() => !c.typing);
      // Ответ ассистента тоже гасит «печатает».
      hold.add(utf8.encode('id: 9\nevent: typing\ndata: {"active":true}\n\n'));
      await waitFor(() => c.typing);
      hold.add(utf8.encode(
          'id: 10\nevent: message.created\ndata: {"item":${jsonEncode(feedItemJson('srv:a', eventId: 10, text: 'Ответ'))}}\n\n'));
      await waitFor(() => !c.typing);
      c.dispose();
      unawaited(hold.close());
    });

    test('SSE 403 NOT_AVAILABLE: поток не переподключается, экран недоступен',
        () async {
      var connections = 0;
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.path.endsWith('/events')) {
          connections++;
          return errorRes('NOT_AVAILABLE', 403);
        }
        return jsonRes(<String, dynamic>{});
      });
      final c = ctl(h,
          channelFactory: sse(h), reconnectBase: const Duration(hours: 1));
      await c.open();
      await waitFor(() => c.phase == ChatPhase.unavailable);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(connections, 1);
      c.dispose();
    });
  });

  group('RealtimeChannel', () {
    for (final t in <(int, String)>[
      (403, 'NOT_AVAILABLE'),
      (404, 'NOT_FOUND'),
      (401, 'TOKEN_REQUIRED'),
    ]) {
      test('${t.$1} ${t.$2} из /events — конец, без переподключений', () async {
        var connections = 0;
        final errors = <String>[];
        final h = Harness(handler: (req) {
          connections++;
          return errorRes(t.$2, t.$1);
        });
        final ch = RealtimeChannel(
          transport: h.transport,
          log: h.log,
          backoffBase: const Duration(milliseconds: 1),
          onError: (e) => errors.add(e.code),
        );
        ch.start(0);
        await waitFor(() => errors.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(errors, <String>[t.$2]);
        expect(connections, 1);
        expect(ch.isRunning, isFalse);
      });
    }

    test('опрос: ошибки сети дают нарастающую паузу, а не удар каждые 3 с', () {
      fakeAsync((fa) {
        final holds = <StreamController<List<int>>>[];
        var polls = 0;
        final h = Harness(handler: (req) {
          if (req.path.endsWith('/events/poll')) {
            polls++;
            throw http.ClientException('offline');
          }
          final c = StreamController<List<int>>();
          holds.add(c);
          return http.StreamedResponse(c.stream, 200);
        });
        final ch = RealtimeChannel(
          transport: h.transport,
          log: h.log,
          firstByteTimeout: const Duration(milliseconds: 20),
          pollInterval: const Duration(milliseconds: 5),
          backoffBase: const Duration(milliseconds: 20),
          backoffMax: const Duration(milliseconds: 120),
        );
        ch.start(0);
        for (var i = 0; i < 60; i++) {
          fa.elapse(const Duration(milliseconds: 10));
          fa.flushMicrotasks();
        }
        ch.stop();
        expect(polls, greaterThan(0));
        // Без паузы набралось бы около сотни запросов.
        expect(polls, lessThan(20));
        for (final c in holds) {
          unawaited(c.close());
        }
      });
    });
  });

  group('чтение', () {
    Harness readHarness(List<Map<String, dynamic>> items, {int status = 200}) {
      return Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(items: items));
        }
        if (req.path.endsWith('/read')) {
          return status == 200
              ? jsonRes(<String, dynamic>{'unread_count': 0})
              : errorRes('VALIDATION_FAILED', status);
        }
        return jsonRes(<String, dynamic>{});
      });
    }

    test('последняя реплика клиента: отмечается новейшее не клиентское',
        () async {
      final h = readHarness(<Map<String, dynamic>>[
        feedItemJson('a:1', eventId: 1),
        feedItemJson('c:1', eventId: 2, role: 'client', text: 'ответ'),
      ]);
      final c = ctl(h);
      await c.open();
      c.noteLastVisible();
      await waitFor(() => h.where('POST', '/read').isNotEmpty);
      expect(h.where('POST', '/read').single.json['last_read_id'], 'a:1');
      c.dispose();
    });

    test('временный p_ не отправляется, запасной a_ отправляется', () async {
      final h = readHarness(<Map<String, dynamic>>[
        feedItemJson('a:1', eventId: 1),
        feedItemJson('a_fallback', eventId: 2, text: 'запасной ответ'),
        feedItemJson('p_9', eventId: 3, role: 'client', text: 'моё'),
      ]);
      final c = ctl(h);
      await c.open();
      c.noteLastVisible();
      await waitFor(() => h.where('POST', '/read').isNotEmpty);
      expect(
          h.where('POST', '/read').single.json['last_read_id'], 'a_fallback');
      c.dispose();
    });

    test('422 по a_: идентификатор не повторяется, отмечается более старый',
        () {
      fakeAsync((fa) {
        final h = Harness(handler: (req) {
          if (req.path.endsWith('/open')) {
            return jsonRes(openJson(items: <Map<String, dynamic>>[
              feedItemJson('a:1', eventId: 1),
              feedItemJson('a_unknown', eventId: 2),
            ]));
          }
          if (req.path.endsWith('/read')) {
            return req.json['last_read_id'] == 'a_unknown'
                ? errorRes('VALIDATION_FAILED', 422)
                : jsonRes(<String, dynamic>{'unread_count': 0});
          }
          return jsonRes(<String, dynamic>{});
        });
        final c = ctl(h);
        unawaited(c.open());
        fa.flushMicrotasks();
        c.noteLastVisible();
        fa.flushMicrotasks();
        List<dynamic> ids() => h
            .where('POST', '/read')
            .map((r) => r.json['last_read_id'])
            .toList();
        expect(ids(), <dynamic>['a_unknown']);
        c.noteLastVisible();
        fa.elapse(const Duration(seconds: 3));
        fa.flushMicrotasks();
        expect(ids(), <dynamic>['a_unknown', 'a:1']);
        c.noteLastVisible();
        fa.elapse(const Duration(seconds: 5));
        fa.flushMicrotasks();
        expect(ids(), hasLength(2));
        c.dispose();
      });
    });
  });

  group('вложения без ссылки', () {
    test('вложение с id и без url остаётся в ленте', () {
      final it = FeedItem.fromJson(feedItemJson('a:1', text: '')
        ..['attachments'] = <dynamic>[
          <String, dynamic>{'id': 'att_1', 'type': 'image'},
          <String, dynamic>{'type': 'image'}, // ни id, ни url: пропускаем
        ])!;
      expect(it.attachments, hasLength(1));
      expect(it.attachments.single.id, 'att_1');
      expect(it.attachments.single.hasUrl, isFalse);
    });
  });

  group('лента: порядок', () {
    FeedItem hist(String id, DateTime? at) => FeedItem.fromJson(
        feedItemJson(id, eventId: 0, createdAt: at?.toIso8601String() ?? ''))!;

    test('страницы истории (event_id 0, одно время) стоят в порядке сервера',
        () {
      final at = DateTime.utc(2026, 12, 21, 10);
      final s = FeedStore();
      // Открытие: от новых к старым.
      s.addPage(<FeedItem>[hist('m:5', at), hist('m:4', at), hist('m:3', at)],
          older: false);
      // loadOlder: следующие страницы, тоже от новых к старым.
      s.addPage(<FeedItem>[hist('m:2', at), hist('m:1', at)], older: true);
      s.addPage(<FeedItem>[hist('m:0', at)], older: true);
      expect(s.items.map((e) => e.id),
          <String>['m:0', 'm:1', 'm:2', 'm:3', 'm:4', 'm:5']);
    });

    test('без времени порядок сервера тоже сохраняется', () {
      final s = FeedStore();
      s.addPage(<FeedItem>[hist('b', null), hist('a', null)], older: false);
      expect(s.items.map((e) => e.id), <String>['a', 'b']);
    });

    test('живое событие стоит после истории с event_id 0', () {
      final at = DateTime.utc(2026, 12, 21, 10);
      final s = FeedStore();
      s.addPage(<FeedItem>[hist('m:2', at), hist('m:1', at)], older: false);
      s.upsert(FeedItem.fromJson(feedItemJson('live', eventId: 40))!);
      expect(s.items.map((e) => e.id), <String>['m:1', 'm:2', 'live']);
    });

    test('открытие и loadOlder через контроллер: порядок сверху вниз',
        () async {
      final at = DateTime.utc(2026, 12, 21, 10).toIso8601String();
      Map<String, dynamic> m(String id) =>
          feedItemJson(id, eventId: 0, createdAt: at);
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(
              items: <Map<String, dynamic>>[m('m:3'), m('m:2')],
              nextCursor: 'c'));
        }
        return jsonRes(<String, dynamic>{
          'items': <dynamic>[m('m:1'), m('m:0')],
          'next_cursor': null,
        });
      });
      final c = ctl(h);
      await c.open();
      await c.loadOlder();
      expect(
          c.store.items.map((e) => e.id), <String>['m:0', 'm:1', 'm:2', 'm:3']);
      c.dispose();
    });

    test('реплика с ошибкой без повтора не висит под новыми сообщениями',
        () async {
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          return errorRes('VALIDATION_FAILED', 422);
        }
        return jsonRes(<String, dynamic>{});
      });
      final c = ctl(h);
      await c.open();
      c.sendText('не уйдёт');
      await waitFor(() => c.store.items.single.sendState == SendState.failed);
      final later = DateTime.now().add(const Duration(minutes: 1));
      c.store.upsert(FeedItem.fromJson(feedItemJson('srv:new',
          eventId: 50, createdAt: later.toUtc().toIso8601String()))!);
      expect(c.store.items.map((e) => e.isLocal), <bool>[true, false]);
      // Повтор возвращает её вниз.
      c.retrySend(c.store.items.first.clientMessageId!);
      expect(c.store.items.map((e) => e.isLocal), <bool>[false, true]);
      c.dispose();
    });
  });

  group('повторное открытие во время отправки', () {
    test('реплика, уже принятая сервером, показывается один раз', () async {
      final gate = Completer<http.StreamedResponse>();
      var opens = 0;
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          opens++;
          return jsonRes(openJson(
              items: opens == 1
                  ? <Map<String, dynamic>>[]
                  : <Map<String, dynamic>>[
                      feedItemJson('srv:1',
                          eventId: 0,
                          role: 'client',
                          text: 'Привет',
                          createdAt: DateTime.now().toUtc().toIso8601String()),
                    ]));
        }
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          return gate.future;
        }
        return jsonRes(<String, dynamic>{});
      });
      final c = ctl(h);
      await c.open();
      c.sendText('Привет');
      await waitFor(() => h.where('POST', '/messages').isNotEmpty);
      await c.open(silent: true); // сервер уже принял реплику
      expect(c.store.items.where((e) => e.message?.text == 'Привет'),
          hasLength(1));
      expect(c.store.items.single.isLocal, isFalse);
      gate.complete(jsonRes(<String, dynamic>{
        'item':
            feedItemJson('srv:1', eventId: 9, role: 'client', text: 'Привет'),
      }, 202));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(c.store.items.where((e) => e.message?.text == 'Привет'),
          hasLength(1));
      expect(h.where('POST', '/messages'), hasLength(1));
      c.dispose();
    });
  });

  group('смена клиента и фото', () {
    ({Harness h, List<String> mode, List<bool> failPost}) rig() {
      final mode = <String>['guest'];
      final failPost = <bool>[true];
      var att = 0;
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(
              mode: mode[0], guestId: mode[0] == 'guest' ? 'g_1' : null));
        }
        if (req.method == 'POST' && req.path.endsWith('/attachments')) {
          return attRes('att-${++att}');
        }
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          return failPost[0]
              ? errorRes('SERVICE_UNAVAILABLE', 503)
              : postOk(req);
        }
        return jsonRes(<String, dynamic>{'unread_count': 0});
      });
      return (h: h, mode: mode, failPost: failPost);
    }

    test('гость стал клиентом: фото в наборе и в очереди отбрасываются',
        () async {
      final r = rig();
      final picker = FakePicker();
      final c = ctl(r.h, picker: picker);
      await c.open();
      picker.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pendingReady);
      expect(c.submit('до входа'),
          isTrue); // в очереди с att-1, сервер отвечает 503
      await waitFor(() => r.h.where('POST', '/messages').isNotEmpty);
      picker.next = <PickedPhoto>[PickedPhoto.memory('b', jpeg())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pendingReady);

      r.mode[0] = 'client';
      await c.restart(); // повторный startUp после входа
      expect(c.pending, isEmpty);
      expect(c.attachIssue, AttachIssue.lost);
      r.failPost[0] = false;
      await waitFor(() => c.store.items.every((e) => !e.isLocal));
      final last = r.h.where('POST', '/messages').last.json;
      expect(last['attachment_ids'], isEmpty);
      expect(last['text'], 'до входа');
      expect(c.store.items.single.attachments, isEmpty);
      c.dispose();
    });

    test('ATTACHMENT_INVALID: фото убраны, текст уходит, пользователь знает',
        () async {
      var n = 0;
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.method == 'POST' && req.path.endsWith('/attachments')) {
          return attRes('att-1');
        }
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          n++;
          return n == 1 ? errorRes('ATTACHMENT_INVALID', 422) : postOk(req);
        }
        return jsonRes(<String, dynamic>{});
      });
      final picker = FakePicker();
      final c = ctl(h, picker: picker);
      await c.open();
      picker.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pendingReady);
      c.submit('смотрите');
      await waitFor(() => h.where('POST', '/messages').length == 2);
      final posts = h.where('POST', '/messages').map((r) => r.json).toList();
      expect(posts[0]['attachment_ids'], <String>['att-1']);
      expect(posts[1]['attachment_ids'], isEmpty);
      expect(posts[1]['text'], 'смотрите');
      expect(c.attachIssue, AttachIssue.lost);
      await waitFor(() => c.store.items.every((e) => !e.isLocal));
      c.dispose();
    });

    test(
        'ATTACHMENT_INVALID у сообщения из одних фото: оно забывается, без повторов',
        () async {
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.method == 'POST' && req.path.endsWith('/attachments')) {
          return attRes('att-1');
        }
        if (req.method == 'POST' && req.path.endsWith('/messages')) {
          return errorRes('ATTACHMENT_INVALID', 422);
        }
        return jsonRes(<String, dynamic>{});
      });
      final picker = FakePicker();
      final c = ctl(h, picker: picker);
      await c.open();
      picker.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pendingReady);
      c.submit('');
      await waitFor(() => c.attachIssue == AttachIssue.lost);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.where('POST', '/messages'), hasLength(1));
      expect(c.store.isEmpty, isTrue);
      c.dispose();
    });
  });

  group('длина текста', () {
    test('считается в символах (эмодзи), не в единицах UTF-16', () async {
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson(textMax: 5));
        if (req.method == 'POST') return postOk(req);
        return jsonRes(<String, dynamic>{});
      });
      final c = ctl(h);
      await c.open();
      expect(c.submit('😀😀😀😀😀'), isTrue); // 5 символов, 10 единиц UTF-16
      expect(c.attachIssue, isNull);
      expect(c.submit('😀😀😀😀😀😀'), isFalse);
      expect(c.attachIssue, AttachIssue.textTooLong);
      c.attachIssue = null;
      c.sendText('😀😀😀😀😀😀');
      expect(c.attachIssue, AttachIssue.textTooLong,
          reason: 'отправка без тихого игнорирования');
      await waitFor(() => h.where('POST', '/messages').isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(h.where('POST', '/messages'), hasLength(1));
      c.dispose();
    });
  });

  group('GET /unread вне пилота', () {
    test('после 403 NOT_AVAILABLE повторный запрос не уходит', () async {
      final h = Harness(handler: (req) => errorRes('NOT_AVAILABLE', 403));
      await expectLater(h.api.unread(), throwsA(isA<AquaChatApiException>()));
      expect(await h.api.unread(), isNull);
      expect(h.where('GET', '/unread'), hasLength(1));
    });
  });

  group('AttachmentCache', () {
    ChatAttachment att(String id, String url) =>
        ChatAttachment(id: id, type: 'image', url: url);

    test('синхронный сбой fetch не оставляет запись в «летящих»', () async {
      final cache = AttachmentCache();
      var calls = 0;
      final r1 = await cache.refresh('a', (id) {
        calls++;
        throw StateError('sync');
      });
      expect(r1, isNull);
      final r2 = await cache.refresh('a', (id) async {
        calls++;
        return att('a', 'https://cdn.test/new.jpg');
      });
      expect(r2?.url, 'https://cdn.test/new.jpg');
      expect(calls, 2);
    });

    test('clear() посреди запроса: старый finally не стирает новую запись',
        () async {
      final cache = AttachmentCache();
      final g1 = Completer<ChatAttachment>();
      final g2 = Completer<ChatAttachment>();
      final f1 = cache.refresh('a', (id) => g1.future);
      cache.clear();
      final f2 = cache.refresh('a', (id) => g2.future);
      g1.complete(att('a', 'https://cdn.test/1.jpg'));
      await f1;
      var third = 0;
      final f3 = cache.refresh('a', (id) async {
        third++;
        return att('a', 'https://cdn.test/3.jpg');
      });
      expect(third, 0, reason: 'третий вызов делит запрос второго');
      g2.complete(att('a', 'https://cdn.test/2.jpg'));
      expect((await f2)?.url, 'https://cdn.test/2.jpg');
      expect((await f3)?.url, 'https://cdn.test/2.jpg');
    });
  });

  group('загрузка файла', () {
    Transport transportFor(Harness h, http.Client client,
        {Duration uploadTimeout = const Duration(seconds: 90)}) {
      return Transport(
        client: client,
        baseUrl: Uri.parse('https://chat.example.test'),
        channelKey: 'ck',
        tokens: h.tokens,
        guest: h.guest,
        log: h.log,
        platform: 'android',
        uploadTimeout: uploadTimeout,
      );
    }

    final okBody = jsonEncode(<String, dynamic>{
      'attachment': <String, dynamic>{
        'id': 'att-1',
        'type': 'image',
        'url': 'https://cdn.test/o.jpg',
      },
    });

    test('отмена: поздний ответ сервера вычитывается и закрывается', () async {
      final h = Harness(handler: (req) => jsonRes(<String, dynamic>{}));
      final late = Completer<http.StreamedResponse>();
      var drained = false;
      final tr = transportFor(h, _FnClient((req) => late.future));
      final token = UploadCancelToken();
      final f = tr.upload('/attachments',
          bytes: jpeg(1000),
          contentType: 'image/jpeg',
          filename: 'p.jpg',
          cancel: token);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      token.cancel();
      await expectLater(f, throwsA(isA<UploadCancelled>()));
      final body = StreamController<List<int>>(onCancel: () => drained = true);
      late.complete(http.StreamedResponse(body.stream, 200));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(drained, isTrue);
      unawaited(body.close());
    });

    test('таймаут по простою: медленная, но идущая загрузка не обрывается',
        () async {
      final h = Harness(handler: (req) => jsonRes(<String, dynamic>{}));
      final tr = transportFor(
        h,
        _FnClient((req) async {
          // 10 блоков по 15 мс: всего 150 мс при простое не больше 15 мс.
          await for (final _ in req.finalize()) {
            await Future<void>.delayed(const Duration(milliseconds: 15));
          }
          return http.StreamedResponse(
              Stream<List<int>>.value(utf8.encode(okBody)), 201);
        }),
        uploadTimeout: const Duration(milliseconds: 70),
      );
      final r = await tr.upload('/attachments',
          bytes: Uint8List(16 * 1024 * 10),
          contentType: 'image/jpeg',
          filename: 'p.jpg');
      expect((r['attachment'] as Map)['id'], 'att-1');
    });

    test('простой дольше срока: сетевая ошибка, старая отправка остановлена',
        () async {
      final h = Harness(handler: (req) => jsonRes(<String, dynamic>{}));
      var consumed = 0;
      final done = Completer<void>();
      final tr = transportFor(
        h,
        _FnClient((req) async {
          var i = 0;
          try {
            await for (final chunk in req.finalize()) {
              consumed += chunk.length;
              if (++i == 3) {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              }
            }
          } catch (_) {
            // Тело оборвано: старый запрос остановлен.
          }
          if (!done.isCompleted) done.complete();
          return http.StreamedResponse(const Stream<List<int>>.empty(), 500);
        }),
        uploadTimeout: const Duration(milliseconds: 60),
      );
      final total = 16 * 1024 * 20;
      await expectLater(
        tr.upload('/attachments',
            bytes: Uint8List(total),
            contentType: 'image/jpeg',
            filename: 'p.jpg'),
        throwsA(isA<AquaChatApiException>()
            .having((e) => e.code, 'code', 'NETWORK')),
      );
      await done.future.timeout(const Duration(seconds: 2));
      expect(consumed, lessThan(total),
          reason: 'после таймаута тело больше не отдаётся');
    });
  });

  group('повторное ревью', () {
    test('открытие устарело на записи гостевого id: лента не оживает',
        () async {
      final gate = Completer<void>();
      final storage = _GateStorage(gate);
      final h = Harness(
        storage: storage,
        handler: (req) =>
            jsonRes(openJson(mode: 'guest', guestId: 'g_old', items: [
          feedItemJson('a:1', eventId: 1),
        ])),
      );
      final c = ctl(h);
      final f = c.open();
      await waitFor(() => storage.writes > 0);
      // Выход, пока открытие пишет гостевой id.
      h.tokens.logout();
      await c.restart(wipe: true);
      await h.guest.clear();
      gate.complete();
      await f;
      expect(c.phase, ChatPhase.closed);
      expect(c.store.isEmpty, isTrue);
      expect(h.guest.value, isNull);
      c.dispose();
    });

    test('session.ended guest_merged: после logout чат не открывается заново',
        () async {
      final gate = Completer<void>();
      final storage = _GateStorage(gate, gateDelete: true);
      final holds = <StreamController<List<int>>>[];
      var opens = 0;
      final h = Harness(
        storage: storage,
        handler: (req) {
          if (req.path.endsWith('/open')) {
            opens++;
            return jsonRes(openJson(mode: 'guest', guestId: 'g_1'));
          }
          final c = StreamController<List<int>>();
          holds.add(c);
          return http.StreamedResponse(c.stream, 200);
        },
      );
      final c = ctl(h, channelFactory: sse(h));
      await c.open();
      await waitFor(() => holds.length == 1);
      holds[0].add(utf8.encode(
          'id: 11\nevent: session.ended\ndata: {"reason":"guest_merged"}\n\n'));
      await waitFor(() => storage.deletes > 0);
      await c.restart(wipe: true);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(opens, 1);
      expect(c.phase, ChatPhase.closed);
      c.dispose();
      for (final x in holds) {
        unawaited(x.close());
      }
    });

    /// Клиентский стенд: первый POST падает (503), потом уходят.
    ({Harness h, List<bool> fail, List<String> who}) clientRig() {
      final fail = <bool>[true];
      final who = <String>['A'];
      final h = Harness(
        tokenProvider: () async => jwt2(who[0]),
        handler: (req) {
          if (req.path.endsWith('/open')) {
            return jsonRes(openJson(
                mode: who[0] == 'guest' ? 'guest' : 'client',
                guestId: who[0] == 'guest' ? 'g_1' : null));
          }
          if (req.method == 'POST' && req.path.endsWith('/messages')) {
            return fail[0] ? errorRes('SERVICE_UNAVAILABLE', 503) : postOk(req);
          }
          return jsonRes(<String, dynamic>{});
        },
      );
      return (h: h, fail: fail, who: who);
    }

    test('повторный startUp того же клиента: неотправленный текст уходит',
        () async {
      final r = clientRig();
      final c = ctl(r.h);
      await c.open();
      c.sendText('мой текст');
      await waitFor(() => r.h.where('POST', '/messages').isNotEmpty);
      r.h.tokens.replaceProvider(() async => jwt2('A'));
      await c.restart();
      r.fail[0] = false;
      await waitFor(() => c.store.items.any((e) => !e.isLocal));
      expect(c.attachIssue, isNull);
      expect(c.store.items.single.message!.text, 'мой текст');
      c.dispose();
    });

    test('смена клиента A → B: очередь сброшена, пользователь уведомлён',
        () async {
      final r = clientRig();
      final c = ctl(r.h);
      await c.open();
      c.sendText('секрет клиента A');
      await waitFor(() => r.h.where('POST', '/messages').isNotEmpty);
      final posts = r.h.where('POST', '/messages').length;
      r.who[0] = 'B';
      r.h.tokens.replaceProvider(() async => jwt2('B'));
      await c.restart();
      r.fail[0] = false;
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(c.attachIssue, AttachIssue.discarded);
      expect(c.store.items, isEmpty);
      expect(r.h.where('POST', '/messages').length, posts,
          reason: 'текст A не отправлялся после смены клиента');
      c.dispose();
    });

    test('клиент → гость: очередь сброшена, провайдер вернул null сразу',
        () async {
      final r = clientRig();
      final c = ctl(r.h);
      await c.open();
      c.sendText('текст клиента');
      await waitFor(() => r.h.where('POST', '/messages').isNotEmpty);
      final posts = r.h.where('POST', '/messages').length;
      r.who[0] = 'guest';
      r.h.tokens.replaceProvider(() async => null);
      await c.restart();
      r.fail[0] = false;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(c.isGuestMode, isTrue);
      expect(c.attachIssue, AttachIssue.discarded);
      expect(r.h.where('POST', '/messages').length, posts);
      c.dispose();
    });

    test('сбой загрузки фото: причина сразу видна в attachIssue', () async {
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.path.endsWith('/attachments')) {
          return errorRes('RATE_LIMITED', 429);
        }
        return jsonRes(<String, dynamic>{});
      });
      final picker = FakePicker();
      final c = ctl(h, picker: picker);
      await c.open();
      picker.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pending.single.state == PendingState.failed);
      expect(c.attachIssue, AttachIssue.rateLimited);
      c.removePending(c.pending.single.id);
      expect(c.attachIssue, isNull);
      c.dispose();
    });

    test('удаление фото оставляет причину сбоя другого фото', () async {
      var n = 0;
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.path.endsWith('/attachments')) {
          return ++n == 1 ? errorRes('RATE_LIMITED', 429) : attRes('att-$n');
        }
        return jsonRes(<String, dynamic>{});
      });
      final picker = FakePicker();
      final c = ctl(h, picker: picker);
      await c.open();
      picker.next = <PickedPhoto>[
        PickedPhoto.memory('a', jpeg()),
        PickedPhoto.memory('b', jpeg()),
      ];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() =>
          c.pending.length == 2 &&
          c.pending.every((p) => p.state != PendingState.uploading));
      final ok = c.pending.firstWhere((p) => p.state == PendingState.uploaded);
      c.removePending(ok.id);
      expect(c.attachIssue, AttachIssue.rateLimited);
      c.dispose();
    });

    test('progressNotifier освобождается при удалении и отправке фото',
        () async {
      final h = Harness(handler: (req) {
        if (req.path.endsWith('/open')) return jsonRes(openJson());
        if (req.path.endsWith('/attachments')) return attRes('att-1');
        if (req.method == 'POST') return postOk(req);
        return jsonRes(<String, dynamic>{});
      });
      final picker = FakePicker();
      final c = ctl(h, picker: picker);
      await c.open();
      picker.next = <PickedPhoto>[
        PickedPhoto.memory('a', jpeg()),
        PickedPhoto.memory('b', jpeg()),
      ];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pendingReady);
      final removed = c.pending.first;
      final sent = c.pending.last;
      c.removePending(removed.id);
      expect(() => removed.progressNotifier.addListener(() {}),
          throwsA(isA<FlutterError>()));
      c.submit('');
      expect(() => sent.progressNotifier.addListener(() {}),
          throwsA(isA<FlutterError>()));
      c.dispose();
    });
  });

  group('разметка', () {
    test('сущности сервера: &amp; раскрывается последним', () {
      expect(decodeServerEntities('&lt;b&gt; &amp;lt; &amp;amp; a&amp;b'),
          '<b> &lt; &amp; a&b');
      expect(decodeServerEntities('без сущностей'), 'без сущностей');
    });

    test('голая ссылка без знаков конца предложения', () {
      final segs = parseInline('См. https://example.com/a?b=1. А ещё '
          '(https://example.com/x), https://example.com/y!');
      final urls = segs.where((s) => s.url != null).map((s) => s.url).toList();
      expect(urls, <String>[
        'https://example.com/a?b=1',
        'https://example.com/x',
        'https://example.com/y',
      ]);
      expect(segs.map((s) => s.text).join(), contains('b=1. А'));
    });
  });

  group('дата по языку устройства', () {
    test('formatDay берёт формат из MaterialLocalizations', () {
      const loc = DefaultMaterialLocalizations();
      final now = DateTime(2026, 12, 22, 12);
      final d = DateTime(2026, 12, 10);
      expect(formatDay(d, const AquaChatTexts(), now, loc),
          loc.formatMediumDate(d));
      expect(formatDay(DateTime(2025, 1, 5), const AquaChatTexts(), now, loc),
          loc.formatShortDate(DateTime(2025, 1, 5)));
      expect(formatDay(now, const AquaChatTexts(), now, loc), 'Сегодня');
    });
  });
}

/// Клиент, отвечающий функцией (в отличие от MockClient не читает тело сам).
class _FnClient extends http.BaseClient {
  _FnClient(this._f);
  final Future<http.StreamedResponse> Function(http.BaseRequest req) _f;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _f(request);
}

/// Хранилище, у которого запись (или удаление) ждёт сигнала.
class _GateStorage extends InMemoryAquaChatStorage {
  _GateStorage(this.gate, {this.gateDelete = false});
  final Completer<void> gate;
  final bool gateDelete;
  int writes = 0;
  int deletes = 0;

  @override
  Future<void> write(String key, String value) async {
    writes++;
    if (!gateDelete) await gate.future;
    await super.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    deletes++;
    if (gateDelete) await gate.future;
    await super.delete(key);
  }
}

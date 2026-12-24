import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aqua_chat/src/core/attachment_cache.dart';
import 'package:aqua_chat/src/core/basics.dart';
import 'package:aqua_chat/src/core/chat_controller.dart';
import 'package:aqua_chat/src/core/link_handler.dart';
import 'package:aqua_chat/src/core/photos.dart';
import 'package:aqua_chat/src/models.dart';
import 'package:aqua_chat/src/ui/attachment_widgets.dart';
import 'package:aqua_chat/src/ui/chat_screen.dart';
import 'package:aqua_chat/src/ui/feed_widgets.dart';
import 'package:aqua_chat/src/ui/texts.dart';
import 'package:aqua_chat/src/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'helpers.dart';

// Эталонные заголовки файлов.
Uint8List jpeg([int extra = 32]) => Uint8List.fromList(<int>[
      0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, //
      ...List<int>.generate(extra, (i) => i % 251),
    ]);

Uint8List png([int extra = 32]) => Uint8List.fromList(<int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
      ...List<int>.generate(extra, (i) => i % 251),
    ]);

Uint8List heic(String brand, [int extra = 32]) => Uint8List.fromList(<int>[
      0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, //
      ...brand.codeUnits,
      ...List<int>.generate(extra, (i) => i % 251),
    ]);

Uint8List gif() => Uint8List.fromList(
    <int>[...'GIF89a'.codeUnits, ...List<int>.filled(32, 1)]);

/// Настоящий PNG 1x1: картинка декодируется.
final Uint8List validPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

class FakePicker implements PhotoPicker {
  List<PickedPhoto> next = <PickedPhoto>[];
  Object? error;
  final List<(PhotoSourceKind, int)> calls = <(PhotoSourceKind, int)>[];

  @override
  Future<List<PickedPhoto>> pick(PhotoSourceKind kind,
      {required int limit}) async {
    calls.add((kind, limit));
    if (error != null) throw error!;
    final r = next;
    next = <PickedPhoto>[];
    return r;
  }
}

Map<String, dynamic> attJson(String id,
        {String url = 'https://cdn.test/o.jpg',
        String preview = 'https://cdn.test/p.jpg'}) =>
    <String, dynamic>{
      'id': id,
      'type': 'image',
      'url': url,
      'preview_url': preview,
      'width': 100,
      'height': 80,
      'size_bytes': 1234,
      'expires_at': '2099-01-01T00:00:00Z',
    };

http.StreamedResponse attRes(String id, [int status = 201]) =>
    jsonRes(<String, dynamic>{'attachment': attJson(id)}, status);

/// Сервер-заглушка: open, загрузка, отправка, свежие ссылки.
class Server {
  Server({
    this.mode = 'client',
    Map<String, dynamic>? limits,
    this.uploadHandler,
    this.postHandler,
    this.feed = const <Map<String, dynamic>>[],
  }) : limits = limits ??
            <String, dynamic>{
              'text_max_length': 4000,
              'attachments_max_count': 5,
              'attachment_max_bytes': 3145728,
              'attachment_types': <String>['image/jpeg', 'image/png'],
            };

  final String mode;
  final Map<String, dynamic> limits;
  final List<Map<String, dynamic>> feed;
  FutureOr<http.StreamedResponse> Function(Req req, int n)? uploadHandler;
  FutureOr<http.StreamedResponse> Function(Req req, int n)? postHandler;
  int uploads = 0;
  int posts = 0;

  FutureOr<http.StreamedResponse> call(Req req) {
    if (req.path.endsWith('/open')) {
      final j = openJson(
          mode: mode, guestId: mode == 'guest' ? 'g_1' : null, items: feed);
      j['limits'] = limits;
      return jsonRes(j);
    }
    if (req.method == 'POST' && req.path.endsWith('/attachments')) {
      final n = ++uploads;
      return uploadHandler != null ? uploadHandler!(req, n) : attRes('att-$n');
    }
    if (req.method == 'GET' && req.path.contains('/attachments/')) {
      return jsonRes(<String, dynamic>{
        'attachment': attJson(req.path.split('/').last,
            url: 'https://cdn.test/new.jpg',
            preview: 'https://cdn.test/new-p.jpg'),
      });
    }
    if (req.method == 'POST' && req.path.endsWith('/messages')) {
      final n = ++posts;
      if (postHandler != null) return postHandler!(req, n);
      return jsonRes(<String, dynamic>{
        'item': feedItemJson('srv:$n',
            eventId: 100 + n,
            role: 'client',
            text: (req.json['text'] as String?) ?? '',
            cmid: req.json['client_message_id'] as String)
          ..['attachments'] = <dynamic>[
            for (final id in (req.json['attachment_ids'] as List))
              attJson('$id'),
          ],
      }, 202);
    }
    return jsonRes(<String, dynamic>{'unread_count': 0});
  }
}

ChatController makeCtl(Harness h, FakePicker picker, {AttachmentCache? cache}) {
  return ChatController(
    api: h.api,
    tokens: h.tokens,
    guest: h.guest,
    log: h.log,
    emit: (_) {},
    setUnread: (_) {},
    photoPicker: picker,
    attachmentCache: cache,
    sendRetryBase: const Duration(milliseconds: 5),
  );
}

void main() {
  group('проверка файла до загрузки', () {
    const limits = ChatLimits();
    Future<PhotoCheck> check(Uint8List b, [ChatLimits l = limits]) =>
        checkPhoto(PickedPhoto.memory('x', b), l);

    test('JPEG и PNG проходят, HEIC любого бренда нет (сервер его не принимает)',
        () async {
      expect((await check(jpeg())).mime, 'image/jpeg');
      expect((await check(png())).mime, 'image/png');
      for (final b in <String>['heic', 'heix', 'mif1', 'msf1']) {
        expect((await check(heic(b))).issue, AttachIssue.badType, reason: b);
      }
    });

    test('предел размера по умолчанию 3 МБ', () {
      expect(const ChatLimits().attachmentMaxBytes, 3 * 1024 * 1024);
      expect(ChatLimits.fromJson(null).attachmentTypes,
          <String>['image/jpeg', 'image/png']);
    });

    test('другие типы и чужой бренд ftyp отклоняются, расширение не важно',
        () async {
      expect((await check(gif())).issue, AttachIssue.badType);
      expect((await check(heic('mp42'))).issue, AttachIssue.badType);
      expect((await check(heic('avif'))).issue, AttachIssue.badType);
      expect((await check(Uint8List.fromList(<int>[0xFF, 0xD8]))).issue,
          AttachIssue.badType);
      final named = PickedPhoto.memory('photo.jpg', gif());
      expect((await checkPhoto(named, limits)).issue, AttachIssue.badType);
    });

    test('размер: ровно предел проходит, больше — нет, пустой — нет', () async {
      final edge = PickedPhoto(
        name: 'a',
        length: 3145728,
        header: () async => jpeg(),
        readAll: () async => jpeg(),
      );
      expect((await checkPhoto(edge, limits)).ok, isTrue);
      final big = PickedPhoto(
        name: 'a',
        length: 3145729,
        header: () async => jpeg(),
        readAll: () async => jpeg(),
      );
      expect((await checkPhoto(big, limits)).issue, AttachIssue.tooLarge);
      expect((await check(Uint8List(0))).issue, AttachIssue.empty);
    });

    test('предел размера и типы берутся из limits', () async {
      const l = ChatLimits(
          attachmentMaxBytes: 20, attachmentTypes: <String>['image/png']);
      expect((await check(jpeg(), l)).issue, AttachIssue.tooLarge);
      expect(
          (await check(jpeg(2),
                  const ChatLimits(attachmentTypes: <String>['image/png'])))
              .issue,
          AttachIssue.badType);
      expect((await check(png(2), l)).ok, isTrue);
    });

    test('limits разбираются из ответа open, включая предел гостя', () {
      final l = ChatLimits.fromJson(<String, dynamic>{
        'text_max_length': 100,
        'attachments_max_count': 3,
        'attachment_max_bytes': 2048,
        'attachment_types': <String>['IMAGE/JPEG'],
        'guest_attachments_max_count': 1,
      });
      expect(l.attachmentsMaxCount, 3);
      expect(l.attachmentMaxBytes, 2048);
      expect(l.attachmentTypes, <String>['image/jpeg']);
      expect(l.guestAttachmentsMaxCount, 1);
      final d = ChatLimits.fromJson(null);
      expect(d.attachmentMaxBytes, 3145728);
      expect(d.guestAttachmentsMaxCount, isNull);
    });
  });

  group('загрузка файла', () {
    test('multipart с полем file, заголовки чата, прогресс до 100%', () async {
      final s = Server();
      final h = Harness(handler: s.call);
      await h.guest.set('g_9');
      final payload = jpeg(40000);
      final progress = <double>[];
      final a = await h.api.uploadAttachment(
        bytes: payload,
        mime: 'image/jpeg',
        onProgress: (sent, total) => progress.add(sent / total),
      );
      expect(a.id, 'att-1');
      expect(a.previewUrl, 'https://cdn.test/p.jpg');
      expect(a.expiresAt, isNotNull);
      final r = h.where('POST', '/attachments').single;
      expect(r.headers['Content-Type'],
          startsWith('multipart/form-data; boundary='));
      expect(r.headers['X-Channel-Key'], 'ck_test_key');
      expect(r.headers['X-Guest-Id'], 'g_9');
      expect(r.headers['X-SDK-Version'], isNotEmpty);
      expect(r.body, contains('name="file"; filename="photo.jpg"'));
      expect(r.body, contains('Content-Type: image/jpeg'));
      expect(latin1.decode(r.bodyBytes), contains(latin1.decode(payload)));
      expect(progress.length, greaterThan(1));
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i], greaterThanOrEqualTo(progress[i - 1]));
      }
      expect(progress.last, 1.0);
    });

    test('с токеном клиента уходит X-Chat-Token, а не гостевой id', () async {
      final s = Server();
      final tok = makeJwt(DateTime.now().add(const Duration(hours: 1)));
      final h = Harness(handler: s.call, tokenProvider: () async => tok);
      await h.guest.set('g_9');
      await h.api.uploadAttachment(bytes: png(), mime: 'image/png');
      final r = h.where('POST', '/attachments').single;
      expect(r.headers['X-Chat-Token'], tok);
      expect(r.headers.containsKey('X-Guest-Id'), isFalse);
      expect(r.body, contains('filename="photo.png"'));
    });

    test('отказ токена: один повтор с новым токеном', () async {
      var calls = 0;
      final s = Server(uploadHandler: (req, n) {
        calls++;
        return calls == 1 ? errorRes('TOKEN_EXPIRED', 401) : attRes('att-ok');
      });
      var t = 0;
      final h = Harness(
          handler: s.call,
          tokenProvider: () async => makeJwt(
              DateTime.now().add(const Duration(hours: 1)),
              tag: 't${t++}'));
      final a = await h.api.uploadAttachment(bytes: jpeg(), mime: 'image/jpeg');
      expect(a.id, 'att-ok');
      expect(h.where('POST', '/attachments'), hasLength(2));
    });

    test('отмена: UploadCancelled, ответ сервера не ждём', () async {
      final never = Completer<http.StreamedResponse>();
      final s = Server(uploadHandler: (req, n) => never.future);
      final h = Harness(handler: s.call);
      final cancel = UploadCancelToken();
      final f = h.api.uploadAttachment(
          bytes: jpeg(100000), mime: 'image/jpeg', cancel: cancel);
      unawaited(f.then((_) {}, onError: (_) {}));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      cancel.cancel();
      await expectLater(f, throwsA(isA<UploadCancelled>()));
    });

    test('ответ без вложения — ошибка BAD_RESPONSE', () async {
      final s = Server(
          uploadHandler: (req, n) =>
              jsonRes(<String, dynamic>{'something': 1}, 201));
      final h = Harness(handler: s.call);
      await expectLater(
          h.api.uploadAttachment(bytes: jpeg(), mime: 'image/jpeg'),
          throwsA(isA<AquaChatApiException>()
              .having((e) => e.code, 'code', 'BAD_RESPONSE')));
    });
  });

  group('контроллер: набор фото и отправка', () {
    test('кнопка есть только при источнике и разрешённом пределе', () async {
      final h = Harness(handler: Server().call);
      final c = makeCtl(h, FakePicker());
      await c.open();
      expect(c.canAttach, isTrue);
      expect(c.maxAttachments, 5);
      final h2 = Harness(
          handler: Server(limits: <String, dynamic>{
        'text_max_length': 4000,
        'attachments_max_count': 0
      }).call);
      final c2 = makeCtl(h2, FakePicker());
      await c2.open();
      expect(c2.canAttach, isFalse);
      c.dispose();
      c2.dispose();
    });

    test('выбор, загрузка каждого файла отдельно, отправка с attachment_ids',
        () async {
      final s = Server();
      final h = Harness(handler: s.call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[
        PickedPhoto.memory('a.jpg', jpeg()),
        PickedPhoto.memory('b.png', png()),
        PickedPhoto.memory('c.jpg', jpeg()),
      ];
      await c.pickPhotos(PhotoSourceKind.gallery);
      expect(p.calls.single.$2, 5);
      expect(c.pending, hasLength(3));
      await waitFor(() => c.pendingReady);
      expect(h.where('POST', '/attachments'), hasLength(3));
      expect(c.attachIssue, isNull);
      // Текст пуст — фото достаточно.
      expect(c.submit(''), isTrue);
      expect(c.pending, isEmpty);
      await waitFor(() => h.where('POST', '/messages').isNotEmpty);
      final post = h.where('POST', '/messages').single.json;
      expect(post['attachment_ids'], <String>['att-1', 'att-2', 'att-3']);
      expect(post['text'], '');
      final local = c.store.items.last;
      expect(local.attachments.map((a) => a.id),
          <String>['att-1', 'att-2', 'att-3']);
      await waitFor(() => !c.store.items.any((e) => e.isLocal));
      expect(c.store.items.last.attachments, hasLength(3));
      c.dispose();
    });

    test('отправка закрыта, пока фото грузится; с текстом тоже уходит',
        () async {
      final gate = Completer<http.StreamedResponse>();
      final s = Server(uploadHandler: (req, n) => gate.future);
      final h = Harness(handler: s.call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[PickedPhoto.memory('a.jpg', jpeg())];
      await c.pickPhotos(PhotoSourceKind.camera);
      expect(c.pendingBlocking, isTrue);
      expect(c.submit('Вот фото'), isFalse);
      gate.complete(attRes('att-1'));
      await waitFor(() => c.pendingReady);
      expect(c.submit('  Вот фото '), isTrue);
      await waitFor(() => h.where('POST', '/messages').isNotEmpty);
      expect(h.where('POST', '/messages').single.json['text'], 'Вот фото');
      c.dispose();
    });

    test('проверка до загрузки: не тот тип и большой файл не уходят на сервер',
        () async {
      final s = Server();
      final h = Harness(handler: s.call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[PickedPhoto.memory('anim.jpg', gif())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      expect(c.pending, isEmpty);
      expect(c.attachIssue, AttachIssue.badType);
      p.next = <PickedPhoto>[
        PickedPhoto(
          name: 'huge',
          length: 11 * 1024 * 1024,
          header: () async => jpeg(),
          readAll: () async => fail('большой файл читать нельзя'),
        )
      ];
      await c.pickPhotos(PhotoSourceKind.gallery);
      expect(c.pending, isEmpty);
      expect(c.attachIssue, AttachIssue.tooLarge);
      expect(h.where('POST', '/attachments'), isEmpty);
      const t = AquaChatTexts();
      expect(t.attachIssueText(AttachIssue.tooLarge), contains('10 МБ'));
      c.dispose();
    });

    test('хороший и плохой файл вместе: хороший принят, причина показана',
        () async {
      final h = Harness(handler: Server().call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[
        PickedPhoto.memory('a', gif()),
        PickedPhoto.memory('b', png()),
      ];
      await c.pickPhotos(PhotoSourceKind.gallery);
      expect(c.pending, hasLength(1));
      expect(c.attachIssue, AttachIssue.badType);
      await waitFor(() => c.pendingReady);
      c.dispose();
    });

    test('предел клиента: лишние фото не принимаются', () async {
      final h = Harness(handler: Server().call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[
        for (var i = 0; i < 7; i++) PickedPhoto.memory('f$i', jpeg(i + 1)),
      ];
      await c.pickPhotos(PhotoSourceKind.gallery);
      expect(c.pending, hasLength(5));
      expect(c.attachIssue, AttachIssue.limit);
      await c.pickPhotos(PhotoSourceKind.gallery);
      expect(p.calls, hasLength(1), reason: 'набор полон: выбор не открываем');
      expect(c.attachIssue, AttachIssue.limit);
      c.dispose();
    });

    test('гость: по умолчанию 2 фото, из limits — как прислал сервер',
        () async {
      final h = Harness(handler: Server(mode: 'guest').call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      expect(c.isGuestMode, isTrue);
      expect(c.maxAttachments, 2);
      p.next = <PickedPhoto>[
        for (var i = 0; i < 3; i++) PickedPhoto.memory('f$i', jpeg(i + 1)),
      ];
      await c.pickPhotos(PhotoSourceKind.gallery);
      expect(c.pending, hasLength(2));
      expect(c.attachIssue, AttachIssue.limit);
      expect(
          const AquaChatTexts()
              .attachIssueText(AttachIssue.limit, maxCount: c.maxAttachments),
          contains('2'));
      c.dispose();

      final h2 = Harness(
          handler: Server(mode: 'guest', limits: <String, dynamic>{
        'text_max_length': 4000,
        'attachments_max_count': 5,
        'guest_attachments_max_count': 3,
      }).call);
      final c2 = makeCtl(h2, FakePicker());
      await c2.open();
      expect(c2.maxAttachments, 3);
      c2.dispose();
    });

    test('отказ в разрешении и сбой выбора — понятные причины', () async {
      final h = Harness(handler: Server().call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.error = const PhotoPermissionDenied();
      await c.pickPhotos(PhotoSourceKind.camera);
      expect(c.attachIssue, AttachIssue.permissionDenied);
      expect(
          const AquaChatTexts().attachPermissionDenied, contains('настройках'));
      p.error = StateError('boom');
      await c.pickPhotos(PhotoSourceKind.camera);
      expect(c.attachIssue, AttachIssue.pickFailed);
      c.dispose();
    });

    test('ошибки сервера 413/415/422/429/501/503/сеть — свои сообщения',
        () async {
      final codes = <int, (String, AttachIssue)>{
        413: ('ATTACHMENT_TOO_LARGE', AttachIssue.tooLarge),
        415: ('ATTACHMENT_TYPE_NOT_ALLOWED', AttachIssue.badType),
        422: ('ATTACHMENT_INVALID', AttachIssue.invalid),
        429: ('RATE_LIMITED', AttachIssue.rateLimited),
        501: ('NOT_IMPLEMENTED', AttachIssue.notAvailable),
        // Бакет вложений не настроен: сервер отвечает 503 SERVICE_UNAVAILABLE.
        503: ('SERVICE_UNAVAILABLE', AttachIssue.unavailable),
        502: ('BAD_GATEWAY', AttachIssue.network),
      };
      for (final e in codes.entries) {
        final s =
            Server(uploadHandler: (req, n) => errorRes(e.value.$1, e.key));
        final h = Harness(handler: s.call);
        final p = FakePicker();
        final c = makeCtl(h, p);
        await c.open();
        p.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg())];
        await c.pickPhotos(PhotoSourceKind.gallery);
        await waitFor(() => c.pending.single.state == PendingState.failed);
        expect(c.pending.single.issue, e.value.$2, reason: '${e.key}');
        expect(c.pendingBlocking, isTrue);
        expect(c.submit('x'), isFalse);
        c.dispose();
      }
      expect(
          ChatController.attachIssueFor(
              const AquaChatApiException('NETWORK', 0)),
          AttachIssue.network);
      // Текст для 503 говорит «временно недоступна», а не «нет связи».
      expect(const AquaChatTexts().attachIssueText(AttachIssue.unavailable),
          contains('временно недоступна'));
    });

    test('повтор загрузки после сбоя и удаление неудавшегося фото', () async {
      final s = Server(
          uploadHandler: (req, n) =>
              n == 1 ? errorRes('UNAVAILABLE', 503) : attRes('att-$n'));
      final h = Harness(handler: s.call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pending.single.state == PendingState.failed);
      c.retryUpload(c.pending.single.id);
      await waitFor(() => c.pendingReady);
      expect(h.where('POST', '/attachments'), hasLength(2));
      c.removePending(c.pending.single.id);
      expect(c.pending, isEmpty);
      c.dispose();
    });

    test('отмена загрузки убирает фото и не оставляет ошибки', () async {
      final never = Completer<http.StreamedResponse>();
      final s = Server(uploadHandler: (req, n) => never.future);
      final h = Harness(handler: s.call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg(60000))];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pending.single.progress > 0);
      final tok = c.pending.single.cancel;
      c.removePending(c.pending.single.id);
      expect(tok.isCancelled, isTrue);
      expect(c.pending, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(c.attachIssue, isNull);
      expect(c.pending, isEmpty);
      c.dispose();
    });

    test('сбой сети при отправке: повтор с тем же client_message_id и фото',
        () async {
      final s = Server(
          postHandler: (req, n) => n == 1
              ? errorRes('UNAVAILABLE', 503)
              : jsonRes(<String, dynamic>{
                  'item': feedItemJson('srv:ok',
                      eventId: 150,
                      role: 'client',
                      text: '',
                      cmid: req.json['client_message_id'] as String)
                    ..['attachments'] = <dynamic>[attJson('att-1')],
                }, 202));
      final h = Harness(handler: s.call);
      final p = FakePicker();
      final c = makeCtl(h, p);
      await c.open();
      p.next = <PickedPhoto>[PickedPhoto.memory('a', jpeg())];
      await c.pickPhotos(PhotoSourceKind.gallery);
      await waitFor(() => c.pendingReady);
      c.submit('');
      await waitFor(() => h.where('POST', '/messages').length >= 2);
      final posts = h.where('POST', '/messages').map((r) => r.json).toList();
      expect(posts[1]['client_message_id'], posts[0]['client_message_id']);
      expect(posts[1]['attachment_ids'], <String>['att-1']);
      await waitFor(() => !c.store.items.any((e) => e.isLocal));
      c.dispose();
    });
  });

  group('истёкшая ссылка и кэш', () {
    test('параллельные запросы делят один GET, потом свежее из кэша', () async {
      final s = Server();
      final h = Harness(handler: s.call);
      final cache = AttachmentCache();
      final a = const ChatAttachment(
          id: 'a1',
          type: 'image',
          url: 'https://cdn.test/old.jpg',
          previewUrl: 'https://cdn.test/old-p.jpg');
      final r = await Future.wait(<Future<ChatAttachment?>>[
        cache.refresh('a1', h.api.attachment, failedUrl: a.url),
        cache.refresh('a1', h.api.attachment, failedUrl: a.url),
      ]);
      expect(r.every((x) => x?.url == 'https://cdn.test/new.jpg'), isTrue);
      expect(h.where('GET', '/attachments/a1'), hasLength(1));
      expect(cache.current(a).url, 'https://cdn.test/new.jpg');
      // Уже обновлено: ещё один запрос не нужен.
      await cache.refresh('a1', h.api.attachment, failedUrl: a.url);
      expect(h.where('GET', '/attachments/a1'), hasLength(1));
    });

    test('ошибка запроса свежих ссылок даёт null и не падает', () async {
      final h = Harness(handler: (req) => errorRes('NOT_FOUND', 404));
      final cache = AttachmentCache();
      expect(await cache.refresh('x', h.api.attachment), isNull);
      expect(cache.freshCount, 0);
    });

    test('logout (restart со стиранием) очищает кэш изображений и ссылки',
        () async {
      final s = Server();
      final h = Harness(handler: s.call);
      final cache =
          AttachmentCache(imageLoader: (url) => MemoryImage(validPng));
      final c = makeCtl(h, FakePicker(), cache: cache);
      await c.open();
      cache.provider('https://cdn.test/o.jpg');
      await cache.refresh('a1', h.api.attachment);
      expect(cache.imageCount, 1);
      expect(cache.freshCount, 1);
      await c.restart(wipe: true);
      expect(cache.imageCount, 0);
      expect(cache.freshCount, 0);
      // Ответ, пришедший после очистки, в кэш не попадает.
      c.dispose();
    });

    test('очистка отбрасывает запрос, начатый до неё', () async {
      final gate = Completer<http.StreamedResponse>();
      final h = Harness(handler: (req) => gate.future);
      final cache = AttachmentCache();
      final f = cache.refresh('a1', h.api.attachment);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      cache.clear();
      gate.complete(jsonRes(<String, dynamic>{'attachment': attJson('a1')}));
      await f;
      expect(cache.freshCount, 0);
    });
  });

  group('виджеты', () {
    Future<(Harness, ChatController, FakePicker)> pump(
      WidgetTester tester, {
      Server? server,
      bool withPicker = true,
      ImageProvider Function(String url)? loader,
    }) async {
      final s = server ?? Server();
      final h = Harness(handler: s.call);
      final picker = FakePicker();
      final c = ChatController(
        api: h.api,
        tokens: h.tokens,
        guest: h.guest,
        log: h.log,
        emit: (_) {},
        setUnread: (_) {},
        photoPicker: withPicker ? picker : null,
        attachmentCache: AttachmentCache(
            imageLoader: loader ?? (url) => MemoryImage(validPng)),
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            controller: c,
            config: ChatConfig(
              theme: const AquaChatTheme(),
              texts: const AquaChatTexts(),
              links: LinkHandler(launcher: (_) async => true),
            ),
            showAppBar: false,
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      return (h, c, picker);
    }

    Future<void> settle(WidgetTester tester, [int n = 6]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    Future<void> endTest(WidgetTester tester, ChatController c) async {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    }

    testWidgets('кнопка «Прикрепить фото»: видна при источнике и пределе',
        (tester) async {
      final (_, c, _) = await pump(tester);
      expect(find.byTooltip('Прикрепить фото'), findsOneWidget);
      await endTest(tester, c);
    });

    testWidgets('кнопка скрыта без источника и при нулевом пределе',
        (tester) async {
      final (_, c, _) = await pump(tester, withPicker: false);
      expect(find.byTooltip('Прикрепить фото'), findsNothing);
      await endTest(tester, c);
      final (_, c2, _) = await pump(tester,
          server: Server(limits: <String, dynamic>{
            'text_max_length': 4000,
            'attachments_max_count': 0,
          }));
      expect(find.byTooltip('Прикрепить фото'), findsNothing);
      await endTest(tester, c2);
    });

    testWidgets('лист «Камера / Галерея», миниатюра, отправка', (tester) async {
      final (h, c, picker) = await pump(tester);
      await tester.tap(find.byTooltip('Прикрепить фото'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Камера'), findsOneWidget);
      expect(find.text('Галерея'), findsOneWidget);
      picker.next = <PickedPhoto>[
        PickedPhoto.memory('a.png', png()),
        PickedPhoto.memory('b.jpg', jpeg()),
      ];
      await tester.tap(find.text('Галерея'));
      await settle(tester);
      expect(picker.calls.single.$1, PhotoSourceKind.gallery);
      expect(find.byKey(const ValueKey<String>('pending:p1')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('pending:p2')), findsOneWidget);
      expect(c.pendingReady, isTrue);

      // Убрать второе фото.
      await tester.tap(find.byTooltip('Убрать фото').last);
      await settle(tester, 2);
      expect(find.byKey(const ValueKey<String>('pending:p2')), findsNothing);

      // Текст пуст, но фото есть: «Отправить» активна.
      await tester.tap(find.byTooltip('Отправить'));
      await settle(tester);
      final post = h.where('POST', '/messages').single.json;
      expect(post['attachment_ids'], <String>['att-1']);
      expect(find.byKey(const ValueKey<String>('pending:p1')), findsNothing);
      await endTest(tester, c);
    });

    testWidgets('плохой файл: сообщение над полем, миниатюры нет',
        (tester) async {
      final (h, c, picker) = await pump(tester);
      picker.next = <PickedPhoto>[PickedPhoto.memory('a.gif', gif())];
      await tester.tap(find.byTooltip('Прикрепить фото'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Камера'));
      await settle(tester);
      expect(
          find.text('Подходят только фото JPEG и PNG.'), findsOneWidget);
      expect(find.byType(PendingPhotosStrip), findsNothing);
      expect(h.where('POST', '/attachments'), isEmpty);
      await endTest(tester, c);
    });

    testWidgets('отказ в разрешении: подсказка про настройки', (tester) async {
      final (_, c, picker) = await pump(tester);
      picker.error = const PhotoPermissionDenied();
      await tester.tap(find.byTooltip('Прикрепить фото'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Камера'));
      await settle(tester);
      expect(find.textContaining('настройках телефона'), findsOneWidget);
      await endTest(tester, c);
    });

    Server withPhotos() => Server(feed: <Map<String, dynamic>>[
          feedItemJson('a:1', eventId: 1, text: 'Вот фото')
            ..['attachments'] = <dynamic>[
              attJson('p1', url: 'https://cdn.test/1.jpg'),
              attJson('p2', url: 'https://cdn.test/2.jpg'),
            ],
        ]);

    testWidgets('фото в пузыре; нажатие открывает просмотр, листание',
        (tester) async {
      final (_, c, _) = await pump(tester, server: withPhotos());
      expect(find.text('Вот фото'), findsOneWidget);
      expect(
          find.byKey(const ValueKey<String>('attachment:p1')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('attachment:p2')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsWidgets);
      expect(find.text('Фото 2 из 2'), findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(500, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Фото 1 из 2'), findsOneWidget);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(PhotoViewerPage), findsNothing);
      await endTest(tester, c);
    });

    testWidgets('истёкшая ссылка: ровно один GET, затем показ', (tester) async {
      final bad = Uint8List.fromList(<int>[1, 2, 3]);
      final s = Server(feed: <Map<String, dynamic>>[
        feedItemJson('a:1', eventId: 1, text: 'Фото')
          ..['attachments'] = <dynamic>[
            attJson('p1',
                url: 'https://cdn.test/old.jpg',
                preview: 'https://cdn.test/old-p.jpg'),
          ],
      ]);
      final (h, c, _) = await pump(tester,
          server: s,
          loader: (url) => MemoryImage(url.contains('old') ? bad : validPng));
      for (var i = 0;
          i < 40 && h.where('GET', '/attachments/p1').isEmpty;
          i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
      expect(h.where('GET', '/attachments/p1'), hasLength(1));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
      expect(h.where('GET', '/attachments/p1'), hasLength(1));
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      expect(
          c.attachmentCache
              .current(const ChatAttachment(id: 'p1', type: 'image', url: 'x'))
              .url,
          'https://cdn.test/new.jpg');
      await endTest(tester, c);
    });

    testWidgets('свежая ссылка тоже не открылась: значок и без новых запросов',
        (tester) async {
      final bad = Uint8List.fromList(<int>[1, 2, 3]);
      final (h, c, _) = await pump(tester,
          server: withPhotos(), loader: (url) => MemoryImage(bad));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
      expect(find.byIcon(Icons.broken_image_outlined), findsNWidgets(2));
      expect(h.where('GET', '/attachments/p1'), hasLength(1));
      expect(h.where('GET', '/attachments/p2'), hasLength(1));
      await endTest(tester, c);
    });
  });
}

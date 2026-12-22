import 'package:aqua_chat/src/core/link_handler.dart';
import 'package:aqua_chat/src/models.dart';
import 'package:aqua_chat/src/public_types.dart';
import 'package:aqua_chat/src/ui/markdown.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  test('модели терпят незнакомые поля, типы и мусор', () {
    final json = feedItemJson('x:1', cards: <Map<String, dynamic>>[
      <String, dynamic>{'id': 'c', 'title': 'T', 'future_field': 1},
      <String, dynamic>{'no_id': true},
    ], actions: <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'a',
        'type': 'hologram',
        'label': 'L',
        'target': 't',
        'params': 5
      },
      <String, dynamic>{
        'id': 'b',
        'type': 'deeplink',
        'label': 'L',
        'target': 'order',
        'params': {'order_id': 7}
      },
    ])
      ..['status_banner'] = <String, dynamic>{'type': 'rainbow', 'text': 'x'}
      ..['new_top_level'] = <String, dynamic>{'a': 1}
      ..['attachments'] = <dynamic>[
        'мусор',
        <String, dynamic>{'id': 'p', 'type': 'video', 'url': 'https://x'},
      ];
    final item = FeedItem.fromJson(json)!;
    expect(item.cards, hasLength(1));
    expect(item.statusBanner, isNull);
    expect(item.actions, hasLength(2));
    expect(item.actions.last.params['order_id'], '7');
    expect(item.attachments, hasLength(1));
    expect(FeedItem.fromJson('строка'), isNull);
    expect(FeedItem.fromJson(<String, dynamic>{'id': 5})!.id, '5');
    expect(FeedItem.listFromJson(<dynamic>[1, null, json]), hasLength(1));
  });

  test('OpenResponse и HandoffState с неполными данными', () {
    final r = OpenResponse.fromJson(<String, dynamic>{
      'mode': 'guest',
      'guest_id': 'g_1',
      'feed': <String, dynamic>{'items': <dynamic>[], 'next_cursor': 'c'},
      'handoff': <String, dynamic>{'status': 'waiting', 'unknown': true},
      'surprise': 1,
    });
    expect(r.isGuest, isTrue);
    expect(r.nextCursor, 'c');
    expect(r.handoff!.isActive, isTrue);
    expect(r.limits.textMaxLength, 4000);
    expect(r.tokenRefreshHintS, 300);
    expect(OpenResponse.fromJson(<String, dynamic>{}).mode, 'client');
  });

  group('Markdown и ссылки', () {
    test('абзацы, жирный, списки', () {
      final b = parseMarkdown(
          'Привет **мир**\nвторая строка\n\n- один\n- два\n1. раз\n2. два');
      expect(b, hasLength(5));
      expect(b[0].segs.map((s) => s.text).join(), 'Привет мир\nвторая строка');
      expect(b[0].segs[1].bold, isTrue);
      expect(b[1].bullet, '•');
      expect(b[3].bullet, '1.');
    });

    test('HTML остаётся текстом', () {
      final b = parseMarkdown('<b>x</b> <script>alert(1)</script>');
      expect(b.single.segs.single.text, '<b>x</b> <script>alert(1)</script>');
      expect(b.single.segs.single.url, isNull);
    });

    test('кликабельны только https и tel', () {
      expect(isAllowedUrl('https://example.com/a'), isTrue);
      expect(isAllowedUrl('tel:+78001234567'), isTrue);
      expect(isAllowedUrl('http://example.com'), isFalse);
      expect(isAllowedUrl('javascript:alert(1)'), isFalse);
      expect(isAllowedUrl('file:///etc/passwd'), isFalse);
      final segs = parseInline(
          '[a](javascript:alert(1)) [b](https://ok.ru) http://no.ru');
      expect(segs.where((s) => s.url != null).map((s) => s.url),
          <String?>['https://ok.ru']);
    });
  });

  group('LinkHandler', () {
    test('deeplink уходит в onLink с target и params', () async {
      AquaChatLink? got;
      final h = LinkHandler(onLink: (l) {
        got = l;
        return true;
      });
      await h.handle(const AquaChatLink(
          type: 'deeplink',
          target: 'order',
          params: <String, String>{'order_id': 'ORD-1'}));
      expect(got!.target, 'order');
      expect(got!.params['order_id'], 'ORD-1');
    });

    test(
        'phone и url: если onLink вернул false — системный запуск, только tel/https',
        () async {
      final launched = <Uri>[];
      final h = LinkHandler(
        onLink: (l) => false,
        launcher: (u) async {
          launched.add(u);
          return true;
        },
      );
      await h.handle(const AquaChatLink(type: 'phone', target: '+78001234567'));
      await h.handle(
          const AquaChatLink(type: 'url', target: 'https://example.com/x'));
      await h.handle(
          const AquaChatLink(type: 'url', target: 'http://example.com'));
      await h.handle(
          const AquaChatLink(type: 'url', target: 'javascript:alert(1)'));
      await h.handle(const AquaChatLink(type: 'deeplink', target: 'order'));
      expect(launched.map((u) => u.scheme), <String>['tel', 'https']);
    });
  });
}

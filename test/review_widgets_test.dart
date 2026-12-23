// Тесты экрана и встраивания по итогам проверки пакета.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aqua_chat/aqua_chat.dart';
import 'package:aqua_chat/src/api/sse_client.dart';
import 'package:aqua_chat/src/core/attachment_cache.dart';
import 'package:aqua_chat/src/core/chat_controller.dart';
import 'package:aqua_chat/src/core/link_handler.dart';
import 'package:aqua_chat/src/core/photos.dart' as ph;
import 'package:aqua_chat/src/models.dart';
import 'package:aqua_chat/src/ui/attachment_widgets.dart';
import 'package:aqua_chat/src/ui/chat_screen.dart';
import 'package:aqua_chat/src/ui/feed_widgets.dart';
import 'package:aqua_chat/src/ui/markdown.dart';
import 'package:aqua_chat/src/ui/texts.dart' as tx;
import 'package:aqua_chat/src/ui/theme.dart' as th;
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers.dart';
import 'photos_test.dart'
    show FakePicker, Server, attJson, attRes, gif, jpeg, validPng;

/// Картинка, которая никогда не загрузится (оригинал фото «в пути»).
class NeverImage extends ImageProvider<NeverImage> {
  @override
  Future<NeverImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<NeverImage>(this);

  @override
  ImageStreamCompleter loadImage(NeverImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
}

ImageProvider unwrap(ImageProvider p) =>
    p is ResizeImage ? unwrap(p.imageProvider) : p;

void phone(WidgetTester tester,
    {Size size = const Size(320, 568), double keyboard = 0}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  if (keyboard > 0) tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
}

class Screen {
  Screen(this.h, this.c, this.tester);
  final Harness h;
  final ChatController c;
  final WidgetTester tester;

  /// Закрыть экран внутри теста: таймеры контроллера снимаются до проверки
  /// «не осталось таймеров».
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  }
}

Future<Screen> pumpScreen(
  WidgetTester tester, {
  required FutureOr<http.StreamedResponse> Function(Req req) handler,
  bool appBar = true,
  bool scaffold = false,
  double scale = 1,
  ph.PhotoPicker? picker,
  AttachmentCache? cache,
  ChannelFactory Function(Harness h)? channels,
  tx.AquaChatTexts texts = const tx.AquaChatTexts(),
  th.AquaChatTheme theme = const th.AquaChatTheme(),
  Widget Function(Widget child)? wrap,
}) async {
  final h = Harness(handler: handler);
  final c = ChatController(
    api: h.api,
    tokens: h.tokens,
    guest: h.guest,
    log: h.log,
    emit: (_) {},
    setUnread: (_) {},
    photoPicker: picker,
    attachmentCache: cache,
    channelFactory: channels?.call(h),
    reconnectBase: const Duration(hours: 1),
  );
  Widget screen = ChatScreen(
    controller: c,
    config: ChatConfig(
      theme: theme,
      texts: texts,
      links: LinkHandler(onLink: (_) => true, launcher: (_) async => true),
    ),
    showAppBar: appBar,
  );
  if (scaffold) screen = Scaffold(body: screen);
  if (wrap != null) screen = wrap(screen);
  await tester.pumpWidget(MaterialApp(
    builder: (ctx, child) => MediaQuery(
      data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: screen,
  ));
  await tester.pump();
  await tester.pump();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });
  return Screen(h, c, tester);
}

FutureOr<http.StreamedResponse> Function(Req) feedHandler(
  List<Map<String, dynamic>> items, {
  List<Map<String, dynamic>> start = const [],
  Map<String, dynamic>? handoff,
  int textMax = 4000,
}) {
  return (req) {
    if (req.path.endsWith('/open')) {
      return jsonRes(openJson(
          items: items, start: start, handoff: handoff, textMax: textMax));
    }
    if (req.method == 'POST' && req.path.endsWith('/messages')) {
      return errorRes('VALIDATION_FAILED', 422);
    }
    return jsonRes(<String, dynamic>{'unread_count': 0});
  };
}

Map<String, dynamic> reply(String id, String label) =>
    <String, dynamic>{'id': id, 'label': label, 'payload': label};

const String longLabel =
    'Очень длинная подпись кнопки быстрого ответа, которая не помещается в одну строку';

/// Время идёт на экране (fake async), реальных пауз нет.
Future<void> elapse(WidgetTester tester, [int ms = 50]) =>
    tester.pump(Duration(milliseconds: ms));

void main() {
  group('вид «чат поддержки в один экран»', () {
    // PNG 1 × 1: логотип шапки без файлов и сети.
    final logo = MemoryImage(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='));
    const header = Color(0xFF252C37);
    final look = th.AquaChatTheme(
      themeMode: ThemeMode.dark,
      dark: const th.AquaChatColors(
        background: Color(0xFF1F1F1F),
        header: header,
        headerText: Color(0xFFFFFFFF),
        headerSubtitle: Color(0xFFB0B6BF),
        clientBubble: Color(0xFF2F9E44),
        clientText: Color(0xFFFFFFFF),
        assistantBubble: Color(0xFF333333),
        assistantText: Color(0xFFF2F2F2),
        specialistBubble: Color(0xFF333333),
        specialistText: Color(0xFFF2F2F2),
        accent: Color(0xFF3FB950),
        onAccent: Color(0xFFFFFFFF),
        secondaryText: Color(0xFF8E8E93),
        divider: Color(0xFF2C2C2C),
        inputBackground: Color(0xFF2C2C2C),
        cardBackground: Color(0xFF2C2C2C),
        cardBorder: Color(0xFF3A3A3A),
        infoBanner: Color(0xFF2A2F36),
        successBanner: Color(0xFF1E3A2A),
        warningBanner: Color(0xFF4A3A14),
        bannerText: Color(0xFFE6E8EB),
        error: Color(0xFFEF9A9A),
      ),
      headerAvatar: logo,
    );
    const texts = tx.AquaChatTexts(
      title: 'Чат с поддержкой',
      subtitle: 'Всегда на связи!',
      inputHint: 'Введите сообщение...',
      emptyGreeting: 'Пишите, мы поможем!',
    );

    testWidgets('шапка: логотип, заголовок, подзаголовок и свой фон',
        (tester) async {
      await pumpScreen(tester,
          handler: feedHandler(const []), theme: look, texts: texts);
      expect(find.text('Чат с поддержкой'), findsOneWidget);
      expect(find.text('Всегда на связи!'), findsOneWidget);
      final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
      expect(avatar.backgroundImage, logo);
      expect(
          tester.widget<AppBar>(find.byType(AppBar)).backgroundColor, header);
      expect(tester.takeException(), isNull);
    });

    testWidgets('без логотипа и подзаголовка шапка — только заголовок',
        (tester) async {
      await pumpScreen(tester, handler: feedHandler(const []));
      expect(find.text('Поддержка'), findsOneWidget);
      expect(find.byType(CircleAvatar), findsNothing);
    });

    testWidgets('пустой чат: приветствие пузырём ассистента внизу',
        (tester) async {
      await pumpScreen(tester,
          handler: feedHandler(const []), theme: look, texts: texts);
      final greeting = find.text('Пишите, мы поможем!');
      expect(greeting, findsOneWidget);
      final bubble = tester.widget<Container>(
          find.ancestor(of: greeting, matching: find.byType(Container)).first);
      expect(
          (bubble.decoration! as BoxDecoration).color, const Color(0xFF333333));
      // У поля ввода, а не под шапкой.
      expect(tester.getCenter(greeting).dy,
          greaterThan(tester.getCenter(find.byType(AppBar)).dy + 200));
    });

    testWidgets('кнопка отправки — внутри поля и включается текстом',
        (tester) async {
      await pumpScreen(tester,
          handler: feedHandler(const []), theme: look, texts: texts);
      final send = find.descendant(
          of: find.byType(TextField), matching: find.byTooltip('Отправить'));
      expect(send, findsOneWidget);
      IconButton button() => tester.widget<IconButton>(find.ancestor(
          of: find.byIcon(Icons.send), matching: find.byType(IconButton)));
      expect(button().onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'Привет');
      await tester.pump();
      expect(button().onPressed, isNotNull);
    });
  });

  group('клавиатура и безопасные зоны', () {
    testWidgets('маршрут с AppBar: поле ввода над клавиатурой', (tester) async {
      phone(tester, keyboard: 280);
      await pumpScreen(tester,
          handler: feedHandler(<Map<String, dynamic>>[
            feedItemJson('a:1', eventId: 1),
          ]));
      expect(tester.getRect(find.byType(TextField)).bottom,
          lessThanOrEqualTo(568 - 280));
      expect(tester.takeException(), isNull);
    });

    testWidgets('чат во вкладке без Scaffold: поле ввода над клавиатурой',
        (tester) async {
      phone(tester, keyboard: 280);
      await pumpScreen(tester,
          appBar: false,
          handler: feedHandler(<Map<String, dynamic>>[
            feedItemJson('a:1', eventId: 1),
          ]));
      expect(tester.getRect(find.byType(TextField)).bottom,
          lessThanOrEqualTo(568 - 280));
    });

    testWidgets('чат внутри Scaffold: поле ввода над клавиатурой',
        (tester) async {
      phone(tester, keyboard: 280);
      await pumpScreen(tester,
          appBar: false,
          scaffold: true,
          handler: feedHandler(<Map<String, dynamic>>[
            feedItemJson('a:1', eventId: 1),
          ]));
      expect(tester.getRect(find.byType(TextField)).bottom,
          lessThanOrEqualTo(568 - 280));
    });
  });

  group('нет переполнения при масштабе текста 2.0 на 320 × 568', () {
    testWidgets('лента, кнопки старта и клавиатура', (tester) async {
      phone(tester, keyboard: 250);
      await pumpScreen(
        tester,
        scale: 2,
        handler: feedHandler(
          <Map<String, dynamic>>[
            feedItemJson('a:1',
                eventId: 1,
                text: 'Здравствуйте! Я помощник. ' * 6,
                cards: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 'ORD-1',
                    'title': 'Заказ №984120 на сегодня',
                    'subtitle': 'Вода Ниагара Премиум 19 л × 2 шт · 620 ₽',
                    'badge': 'В пути',
                    'payload': 'Заказ №984120',
                  },
                ]),
          ],
          start: <Map<String, dynamic>>[
            for (var i = 0; i < 8; i++) reply('s$i', 'Тема $i: $longLabel'),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
      // Кнопки старта прокручиваются, но поле ввода на месте.
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.getRect(find.byType(TextField)).bottom,
          lessThanOrEqualTo(568 - 250));
    });

    testWidgets('кнопки старта без клавиатуры: список не схлопнут',
        (tester) async {
      phone(tester);
      await pumpScreen(
        tester,
        scale: 2,
        handler:
            feedHandler(<Map<String, dynamic>>[], start: <Map<String, dynamic>>[
          for (var i = 0; i < 8; i++) reply('s$i', 'Тема $i: $longLabel'),
        ]),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Тема 0: $longLabel'), findsOneWidget);
    });

    testWidgets('состояние «недоступен»', (tester) async {
      phone(tester);
      final scr = await pumpScreen(
        tester,
        scale: 2,
        texts: const tx.AquaChatTexts(
            supportContacts: '8 800 000-00-00, help@example.test'),
        handler: (req) => errorRes('SERVICE_UNAVAILABLE', 503),
      );
      expect(find.text('Чат временно недоступен'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await scr.close();
    });

    testWidgets('состояние «недоступен» в альбомной ориентации',
        (tester) async {
      phone(tester, size: const Size(568, 320));
      final scr = await pumpScreen(
        tester,
        scale: 2,
        texts: const tx.AquaChatTexts(supportContacts: '8 800 000-00-00'),
        handler: (req) => errorRes('SERVICE_UNAVAILABLE', 503),
      );
      expect(find.text('Повторить'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await scr.close();
    });

    testWidgets('«Обновите приложение»', (tester) async {
      phone(tester, size: const Size(568, 320));
      await pumpScreen(tester,
          scale: 2, handler: (req) => errorRes('SDK_UNSUPPORTED', 426));
      expect(find.text('Обновите приложение'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('поле ввода с тремя фото, ошибкой и клавиатурой',
        (tester) async {
      phone(tester, keyboard: 200);
      final picker = FakePicker();
      final s = Server(mode: 'client');
      final scr =
          await pumpScreen(tester, scale: 2, picker: picker, handler: s.call);
      picker.next = <ph.PickedPhoto>[
        ph.PickedPhoto.memory('a.jpg', jpeg()),
        ph.PickedPhoto.memory('b.jpg', jpeg()),
        ph.PickedPhoto.memory('c.gif', gif()),
      ];
      await scr.c.pickPhotos(ph.PhotoSourceKind.gallery);
      await elapse(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(scr.c.pending, hasLength(2));
      expect(scr.c.attachIssue, ph.AttachIssue.badType);
      expect(find.byType(PendingPhotosStrip), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('кнопки старта', () {
    Future<void> check(
      WidgetTester tester,
      List<Map<String, dynamic>> items, {
      Map<String, dynamic>? handoff,
      required bool shown,
    }) async {
      await pumpScreen(tester,
          handler: feedHandler(items,
              start: <Map<String, dynamic>>[reply('s', 'Статус заказа')],
              handoff: handoff));
      expect(find.text('Статус заказа'), shown ? findsOneWidget : findsNothing);
    }

    testWidgets('пустая лента', (t) => check(t, [], shown: true));

    testWidgets(
        'последний ответ ассистента',
        (t) =>
            check(t, <Map<String, dynamic>>[feedItemJson('a:1')], shown: true));

    testWidgets(
        'последний ответ специалиста',
        (t) => check(
            t, <Map<String, dynamic>>[feedItemJson('s:1', role: 'specialist')],
            shown: false));

    testWidgets(
        'вопрос у специалиста',
        (t) => check(t, <Map<String, dynamic>>[feedItemJson('a:1')],
            handoff: <String, dynamic>{'status': 'in_progress'}, shown: false));
  });

  group('быстрые ответы и кнопки', () {
    testWidgets('длинная подпись переносится, высота не меньше 48',
        (tester) async {
      phone(tester);
      await pumpScreen(
        tester,
        handler: feedHandler(<Map<String, dynamic>>[
          feedItemJson('a:1', eventId: 1, quickReplies: <Map<String, dynamic>>[
            reply('q', longLabel),
            reply('q2', 'Да'),
          ]),
        ]),
      );
      final chip = find.ancestor(
          of: find.text(longLabel), matching: find.byType(QuickReplyChip));
      final box = tester.getRect(chip);
      expect(box.height, greaterThanOrEqualTo(48));
      expect(box.width, lessThanOrEqualTo(320 - 24 + 0.5));
      final text = tester.widget<Text>(find.text(longLabel));
      expect(text.maxLines, isNull);
      expect(text.overflow, isNull);
      // Подпись целиком в границах кнопки: многострочная, без обрезки.
      expect(tester.getRect(find.text(longLabel)).height, greaterThan(35),
          reason: 'подпись перенесена на несколько строк');
      expect(tester.getRect(find.text('Да')).height, lessThan(30));
      expect(
          tester
              .getRect(find.ancestor(
                  of: find.text('Да'), matching: find.byType(QuickReplyChip)))
              .height,
          greaterThanOrEqualTo(48));
    });

    testWidgets('кнопка действия без значка — без пустого места слева',
        (tester) async {
      await pumpScreen(
        tester,
        handler: feedHandler(<Map<String, dynamic>>[
          feedItemJson('a:1', eventId: 1, actions: <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'o',
              'type': 'deeplink',
              'label': 'Открыть заказ',
              'target': 'order',
            },
            <String, dynamic>{
              'id': 'p',
              'type': 'phone',
              'label': 'Позвонить',
              'target': '+78001234567',
            },
          ]),
        ]),
      );
      Finder iconIn(String label) => find.descendant(
          of: find.ancestor(
              of: find.text(label), matching: find.byType(ActionButton)),
          matching: find.byType(Icon));
      expect(iconIn('Открыть заказ'), findsNothing);
      expect(iconIn('Позвонить'), findsOneWidget);
    });
  });

  group('области нажатия', () {
    testWidgets('Android 48 dp и iOS 44 pt: фото, ошибка отправки, кнопки',
        (tester) async {
      final handle = tester.ensureSemantics();
      phone(tester);
      final picker = FakePicker();
      var uploads = 0;
      final s = Server(
        mode: 'client',
        uploadHandler: (req, n) {
          uploads++;
          return n == 1 ? errorRes('RATE_LIMITED', 429) : attRes('att-$n');
        },
      );
      final scr = await pumpScreen(
        tester,
        picker: picker,
        handler: (req) {
          if (req.method == 'POST' && req.path.endsWith('/messages')) {
            return errorRes('VALIDATION_FAILED', 422);
          }
          if (req.path.endsWith('/open')) {
            return jsonRes(openJson(items: <Map<String, dynamic>>[
              feedItemJson('a:1', eventId: 1, cards: <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'ORD-1',
                  'title': 'Заказ №1',
                  'payload': 'p'
                },
              ], quickReplies: <Map<String, dynamic>>[
                reply('q', 'Другой заказ'),
              ], actions: <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'o',
                  'type': 'deeplink',
                  'label': 'Открыть заказ',
                  'target': 'order',
                },
              ]),
            ]));
          }
          return s.call(req);
        },
      );
      picker.next = <ph.PickedPhoto>[
        ph.PickedPhoto.memory('a.jpg', jpeg()),
        ph.PickedPhoto.memory('b.jpg', jpeg()),
      ];
      await scr.c.pickPhotos(ph.PhotoSourceKind.gallery);
      await elapse(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(uploads, 2);
      scr.c.sendText('не уйдёт');
      await elapse(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Не отправлено'), findsOneWidget);

      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
      handle.dispose();
    });

    testWidgets(
        '«Убрать» и «Повторить» не перекрываются, обе 48 × 48 внутри полосы',
        (tester) async {
      phone(tester);
      final picker = FakePicker();
      final scr = await pumpScreen(tester,
          picker: picker,
          handler: Server(
              mode: 'client',
              uploadHandler: (req, n) => errorRes('RATE_LIMITED', 429)).call);
      picker.next = <ph.PickedPhoto>[ph.PickedPhoto.memory('a.jpg', jpeg())];
      await scr.c.pickPhotos(ph.PhotoSourceKind.gallery);
      await elapse(tester);
      await elapse(tester);
      expect(scr.c.pending.single.state, PendingState.failed);
      final item =
          tester.getRect(find.byKey(const ValueKey<String>('pending:p1')));
      Rect button(String tip) => tester.getRect(
          find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tip));
      final remove = button('Убрать фото');
      final retry = button('Повторить загрузку');
      for (final r in <Rect>[remove, retry]) {
        expect(r.width, greaterThanOrEqualTo(48));
        expect(r.height, greaterThanOrEqualTo(48));
        expect(item.contains(r.topLeft), isTrue);
        expect(item.contains(r.bottomRight - const Offset(0.5, 0.5)), isTrue);
      }
      expect(remove.overlaps(retry), isFalse);
      // Причина сбоя видна пользователю.
      expect(find.text(const tx.AquaChatTexts().attachRateLimited),
          findsOneWidget);
      // Нажатие на «Повторить» запускает повтор, а не удаляет фото.
      await tester.tap(find.byTooltip('Повторить загрузку'));
      await elapse(tester);
      expect(scr.h.where('POST', '/attachments').length, greaterThan(1));
      expect(scr.c.pending, hasLength(1));
      await scr.close();
    });
  });

  group('фото', () {
    Server photoServer() => Server(feed: <Map<String, dynamic>>[
          feedItemJson('a:1', eventId: 1, text: 'Вот фото')
            ..['attachments'] = <dynamic>[
              attJson('p1',
                  url: 'https://cdn.test/o.jpg',
                  preview: 'https://cdn.test/p.jpg'),
            ],
        ]);

    testWidgets(
        'просмотр: декодирование по ширине экрана, миниатюра как заглушка',
        (tester) async {
      phone(tester);
      final cache = AttachmentCache(imageLoader: (url) {
        if (url.contains('o.jpg')) return NeverImage();
        return MemoryImage(validPng);
      });
      await pumpScreen(tester,
          handler: photoServer().call, cache: cache, appBar: false);
      // Миниатюра декодируется по размеру плитки.
      final thumb = tester.widget<Image>(find.descendant(
          of: find.byKey(const ValueKey<String>('attachment:p1')),
          matching: find.byType(Image)));
      expect(thumb.image, isA<ResizeImage>());
      expect((thumb.image as ResizeImage).width, 96);
      await tester.tap(find.byKey(const ValueKey<String>('attachment:p1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      final images = tester
          .widgetList<Image>(find.descendant(
              of: find.byType(PhotoViewerPage), matching: find.byType(Image)))
          .toList();
      final original = images.firstWhere((i) => unwrap(i.image) is NeverImage);
      expect(original.image, isA<ResizeImage>());
      expect((original.image as ResizeImage).width, 320);
      // Пока грузится оригинал, видна миниатюра (MemoryImage).
      await elapse(tester);
      await tester.pump();
      final shown = tester
          .widgetList<Image>(find.descendant(
              of: find.byType(PhotoViewerPage), matching: find.byType(Image)))
          .any((i) => unwrap(i.image) is MemoryImage);
      expect(shown, isTrue);
    });

    testWidgets('сообщение из одного фото без url: ссылки берутся сразу',
        (tester) async {
      phone(tester);
      final s = Server(feed: <Map<String, dynamic>>[
        feedItemJson('a:1', eventId: 1, text: '')
          ..['attachments'] = <dynamic>[
            <String, dynamic>{'id': 'att_1', 'type': 'image'},
          ],
      ]);
      final cache =
          AttachmentCache(imageLoader: (url) => MemoryImage(validPng));
      final scr = await pumpScreen(tester,
          handler: s.call, cache: cache, appBar: false);
      for (var i = 0;
          i < 40 && scr.h.where('GET', '/attachments/att_1').isEmpty;
          i++) {
        await elapse(tester, 25);
        await tester.pump();
      }
      // Один запрос, без ожидания ошибки загрузки картинки.
      expect(scr.h.where('GET', '/attachments/att_1'), hasLength(1));
      expect(find.byKey(const ValueKey<String>('attachment:att_1')),
          findsOneWidget);
      for (var i = 0; i < 6; i++) {
        await elapse(tester, 25);
        await tester.pump();
      }
      expect(scr.h.where('GET', '/attachments/att_1'), hasLength(1));
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      expect(
          cache
              .current(
                  const ChatAttachment(id: 'att_1', type: 'image', url: ''))
              .url,
          'https://cdn.test/new.jpg');
    });

    test('прогресс загрузки не перерисовывает весь экран', () async {
      final gate = Completer<http.StreamedResponse>();
      final s = Server(uploadHandler: (req, n) => gate.future);
      final h = Harness(handler: s.call);
      final picker = FakePicker();
      final c = ChatController(
        api: h.api,
        tokens: h.tokens,
        guest: h.guest,
        log: h.log,
        emit: (_) {},
        setUnread: (_) {},
        photoPicker: picker,
      );
      await c.open();
      var notifications = 0;
      c.addListener(() => notifications++);
      picker.next = <ph.PickedPhoto>[
        ph.PickedPhoto.memory('a', jpeg(16 * 1024 * 12)),
      ];
      await c.pickPhotos(ph.PhotoSourceKind.gallery);
      await waitFor(() => c.pending.single.progress >= 1);
      // Выбор и старт загрузки дают пару уведомлений; блоки файла — ни одного.
      expect(notifications, lessThan(5));
      gate.complete(attRes('att-1'));
      await waitFor(() => c.pendingReady);
      c.dispose();
    });
  });

  group('чтение', () {
    List<Map<String, dynamic>> many() => <Map<String, dynamic>>[
          for (var i = 1; i <= 40; i++)
            feedItemJson('a:$i', eventId: i, text: 'Сообщение номер $i'),
        ];

    FutureOr<http.StreamedResponse> Function(Req) readsAnd(
        FutureOr<http.StreamedResponse> Function(Req) next) {
      return (req) {
        if (req.path.endsWith('/open')) {
          return jsonRes(openJson(items: many(), lastEventId: 100));
        }
        if (req.path.endsWith('/read')) {
          return jsonRes(<String, dynamic>{'unread_count': 0});
        }
        return next(req);
      };
    }

    testWidgets('скрытая вкладка (TickerMode) не отмечает прочтение',
        (tester) async {
      phone(tester);
      final h = Harness(handler: readsAnd((r) => jsonRes(<String, dynamic>{})));
      final c = ChatController(
        api: h.api,
        tokens: h.tokens,
        guest: h.guest,
        log: h.log,
        emit: (_) {},
        setUnread: (_) {},
      );
      Widget tree(bool enabled) => MaterialApp(
            home: Scaffold(
              body: TickerMode(
                enabled: enabled,
                child: ChatScreen(
                  controller: c,
                  config: ChatConfig(
                    theme: const th.AquaChatTheme(),
                    texts: const tx.AquaChatTexts(),
                    links: LinkHandler(),
                  ),
                  showAppBar: false,
                ),
              ),
            ),
          );
      await tester.pumpWidget(tree(false));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(h.where('POST', '/read'), isEmpty);
      await tester.pumpWidget(tree(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(h.where('POST', '/read'), hasLength(1));
      expect(h.where('POST', '/read').single.json['last_read_id'], 'a:40');
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    });

    testWidgets('лента прокручена вверх: новое сообщение не отмечается',
        (tester) async {
      phone(tester);
      final hold = StreamController<List<int>>();
      final scr = await pumpScreen(
        tester,
        appBar: false,
        handler: readsAnd((req) {
          if (req.path.endsWith('/events')) {
            return http.StreamedResponse(hold.stream, 200);
          }
          return jsonRes(<String, dynamic>{});
        }),
        channels: (h) => (onEvent, onError) => RealtimeChannel(
            transport: h.transport,
            log: h.log,
            onEvent: onEvent,
            onError: onError),
      );
      final hh = scr.h;
      await elapse(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(hh.where('POST', '/read').map((r) => r.json['last_read_id']),
          <dynamic>['a:40']);

      // Читатель ушёл вверх по ленте.
      await tester.drag(find.byType(ListView).first, const Offset(0, 1500));
      await tester.pump();
      hold.add(utf8.encode(
          'id: 101\nevent: message.created\ndata: {"item":${jsonEncode(feedItemJson('srv:new', eventId: 101, text: 'Новое'))}}\n\n'));
      await elapse(tester);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(hh.where('POST', '/read'), hasLength(1),
          reason: 'новое сообщение ниже экрана не прочитано');

      // Вернулся к концу ленты: теперь отметка уходит.
      await tester.drag(find.byType(ListView).first, const Offset(0, -4000));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await elapse(tester);
      await tester.pump();
      expect(hh.where('POST', '/read').last.json['last_read_id'], 'srv:new');
      await scr.close();
      unawaited(hold.close());
    });
  });

  group('открытие чата', () {
    testWidgets('вместо вращающегося индикатора — заготовка ленты',
        (tester) async {
      phone(tester);
      final handle = tester.ensureSemantics();
      final gate = Completer<http.StreamedResponse>();
      final scr = await pumpScreen(tester, handler: (req) => gate.future);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('Загрузка чата'), findsOneWidget);
      handle.dispose();
      gate.complete(jsonRes(openJson()));
      await tester.pump();
      await tester.pump();
      expect(scr.c.phase, ChatPhase.ready);
    });
  });

  group('поле ввода', () {
    testWidgets(
        'лимит в символах: эмодзи считаются по одному, счётчик у предела',
        (tester) async {
      phone(tester);
      final scr = await pumpScreen(tester,
          handler: feedHandler(<Map<String, dynamic>>[], textMax: 10));
      await tester.enterText(
          find.byType(TextField), '😀😀😀😀😀😀😀😀😀😀😀😀');
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text.runes.length, 10);
      expect(find.text('10 / 10'), findsOneWidget);
      expect(scr.c.attachIssue, isNull);
    });

    testWidgets('счётчика нет, пока до предела далеко', (tester) async {
      await pumpScreen(tester,
          handler: feedHandler(<Map<String, dynamic>>[], textMax: 100));
      await tester.enterText(find.byType(TextField), 'коротко');
      await tester.pump();
      expect(find.textContaining(' / 100'), findsNothing);
    });
  });

  group('разметка', () {
    testWidgets('распознаватели нажатий живут, пока не сменился текст',
        (tester) async {
      var which = '';
      Widget tree(String text, String tag) => MaterialApp(
            home: Scaffold(
              body: MarkdownText(
                text: text,
                style: const TextStyle(),
                linkColor: Colors.blue,
                onLink: (u) => which = '$tag $u',
              ),
            ),
          );
      GestureRecognizer? recognizerOf() {
        GestureRecognizer? r;
        final rich = tester.widget<RichText>(find.byType(RichText).first);
        rich.text.visitChildren((s) {
          if (s is TextSpan && s.recognizer != null) r = s.recognizer;
          return true;
        });
        return r;
      }

      await tester.pumpWidget(tree('[Ссылка](https://example.com/a)', 'one'));
      final first = recognizerOf();
      expect(first, isNotNull);
      await tester.pumpWidget(tree('[Ссылка](https://example.com/a)', 'two'));
      expect(identical(recognizerOf(), first), isTrue,
          reason: 'тот же текст: разбор и распознаватель не пересоздаются');
      // Нажатие вызывает актуальный обработчик.
      (first! as TapGestureRecognizer).onTap!();
      expect(which, 'two https://example.com/a');
      await tester.pumpWidget(tree('[Другая](https://example.com/b)', 'two'));
      expect(identical(recognizerOf(), first), isFalse);
    });
  });

  group('тема', () {
    test('в виджетах нет зашитых цветов Colors.*', () {
      final bad = <String>[];
      for (final f in Directory('lib/src/ui').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (RegExp(r'\bColors\.').hasMatch(lines[i]) &&
              !lines[i].trimLeft().startsWith('//')) {
            bad.add('${f.path}:${i + 1}');
          }
        }
      }
      expect(bad, isEmpty);
    });
  });

  group('встраивание: экраны и logout', () {
    final calls = <int>[0];
    late List<StreamController<List<int>>> holds;
    late GlobalKey<NavigatorState> navKey;

    http.Client mock() => MockClient.streaming((req, body) async {
          await body.drain<void>();
          if (req.url.path.endsWith('/open')) {
            return jsonRes(openJson(
                mode: 'client',
                items: <Map<String, dynamic>>[feedItemJson('a:1')]));
          }
          if (req.url.path.endsWith('/events')) {
            final c = StreamController<List<int>>();
            holds.add(c);
            return http.StreamedResponse(c.stream, 200);
          }
          return jsonRes(<String, dynamic>{'unread_count': 0});
        });

    Future<void> startAqua(WidgetTester tester) async {
      calls[0] = 0;
      await tester.runAsync(() => AquaChat.startUp(
            channelKey: 'ck',
            serverUrl: Uri.parse('https://chat.example.test'),
            tokenProvider: () async {
              calls[0]++;
              return makeJwt(DateTime.now().add(const Duration(hours: 1)),
                  tag: '${calls[0]}');
            },
            httpClient: mock(),
            navigatorKey: navKey,
          ));
    }

    setUp(() {
      holds = <StreamController<List<int>>>[];
      navKey = GlobalKey<NavigatorState>();
      AquaChat.resetForTest();
    });

    tearDown(() {
      for (final h in holds) {
        unawaited(h.close());
      }
      AquaChat.resetForTest();
    });

    Future<void> settle(WidgetTester tester, [int n = 6]) async {
      for (var i = 0; i < n; i++) {
        await elapse(tester, 10);
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Widget app(Widget home) => MaterialApp(navigatorKey: navKey, home: home);

    testWidgets('open() при смонтированном AquaChatView не создаёт второй чат',
        (tester) async {
      phone(tester);
      await startAqua(tester);
      await tester.pumpWidget(app(Scaffold(
        body: Column(children: <Widget>[
          const Expanded(child: AquaChatView()),
          Builder(
            builder: (ctx) => TextButton(
              onPressed: () => AquaChat.open(ctx),
              child: const Text('Открыть чат'),
            ),
          ),
        ]),
      )));
      await settle(tester);
      expect(AquaChat.debugLiveCount, 1);
      await tester.tap(find.text('Открыть чат'));
      await settle(tester);
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(AquaChat.debugLiveCount, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('isOpen: только видимый экран, не просто смонтированный',
        (tester) async {
      phone(tester);
      await startAqua(tester);
      Widget tree({required bool tab}) => app(
            Scaffold(
              body: TickerMode(
                enabled: tab,
                child: const AquaChatView(),
              ),
            ),
          );
      await tester.pumpWidget(tree(tab: false));
      await settle(tester, 2);
      expect(AquaChat.debugLiveCount, 1);
      expect(AquaChat.isOpen, isFalse, reason: 'вкладка скрыта');
      await tester.pumpWidget(tree(tab: true));
      await settle(tester, 2);
      expect(AquaChat.isOpen, isTrue);
      // Поверх легла другая страница: чат не виден.
      unawaited(navKey.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('другой экран')))));
      await settle(tester, 4);
      expect(find.text('другой экран'), findsOneWidget);
      expect(AquaChat.isOpen, isFalse, reason: 'закрыт другим маршрутом');
      navKey.currentState!.pop();
      await settle(tester, 4);
      expect(AquaChat.isOpen, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'logout стирает все живые экраны и не зовёт tokenProvider; '
        'open() открывает заново', (tester) async {
      phone(tester);
      await startAqua(tester);
      await tester.pumpWidget(app(Scaffold(
        body: Column(children: <Widget>[
          const Expanded(child: AquaChatView()),
          const Expanded(child: AquaChatView()),
          Builder(
            builder: (ctx) => TextButton(
              onPressed: () => AquaChat.open(ctx),
              child: const Text('Открыть чат'),
            ),
          ),
        ]),
      )));
      await settle(tester);
      final ctrls = AquaChat.debugControllers;
      expect(ctrls, hasLength(2));
      expect(ctrls.every((c) => c.phase == ChatPhase.ready), isTrue);
      final before = calls[0];

      await tester.runAsync(AquaChat.logout);
      await settle(tester, 4);
      expect(ctrls.every((c) => c.phase == ChatPhase.closed), isTrue);
      expect(ctrls.every((c) => c.store.isEmpty), isTrue);
      expect(calls[0], before, reason: 'logout не вызывает tokenProvider');

      await tester.tap(find.text('Открыть чат'));
      await settle(tester);
      expect(ctrls.every((c) => c.phase == ChatPhase.ready), isTrue);
      expect(calls[0], greaterThan(before));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('скрытая вкладка после logout открывается, когда её показали',
        (tester) async {
      phone(tester);
      await startAqua(tester);
      Widget tree(bool tab) => app(Scaffold(
          body: TickerMode(enabled: tab, child: const AquaChatView())));
      await tester.pumpWidget(tree(true));
      await settle(tester);
      final c = AquaChat.debugControllers.single;
      expect(c.phase, ChatPhase.ready);
      await tester.pumpWidget(tree(false));
      await settle(tester, 2);
      await tester.runAsync(AquaChat.logout);
      await settle(tester, 2);
      expect(c.phase, ChatPhase.closed);
      final before = calls[0];
      await tester.pumpWidget(tree(true));
      await settle(tester);
      expect(c.phase, ChatPhase.ready, reason: 'вкладка не висит на заготовке');
      expect(calls[0], greaterThan(before));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'нажатие на push открывает чат, даже если прежний контекст ушёл',
        (tester) async {
      phone(tester);
      await tester.runAsync(() => AquaChat.startUp(
            channelKey: 'ck',
            serverUrl: Uri.parse('https://chat.example.test'),
            tokenProvider: () async => null,
            httpClient: mock(),
          ));
      final show = ValueNotifier<bool>(true);
      await tester.pumpWidget(MaterialApp(
        home: ValueListenableBuilder<bool>(
          valueListenable: show,
          builder: (_, on, __) => Scaffold(
            body: on
                ? Builder(
                    builder: (ctx) => TextButton(
                      onPressed: () => AquaChat.open(ctx),
                      child: const Text('Открыть чат'),
                    ),
                  )
                : const Text('пусто'),
          ),
        ),
      ));
      await tester.tap(find.text('Открыть чат'));
      await settle(tester);
      expect(find.byType(ChatScreen), findsOneWidget);
      // Закрыли чат и убрали кнопку: последний известный контекст размонтирован.
      popTop(tester);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(ChatScreen), findsNothing);
      show.value = false;
      await settle(tester, 2);
      expect(
          AquaChat.handlePushTap(<String, dynamic>{'aqua_chat': '1'}), isTrue);
      await settle(tester, 6);
      expect(find.byType(ChatScreen), findsOneWidget,
          reason: 'открытие не потеряно');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

/// Закрывает верхний маршрут (чат), открытый через `AquaChat.open`.
void popTop(WidgetTester tester) {
  final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
  nav.pop();
}

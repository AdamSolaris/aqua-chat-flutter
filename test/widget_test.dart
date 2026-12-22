import 'package:aqua_chat/src/core/chat_controller.dart';
import 'package:aqua_chat/src/core/link_handler.dart';
import 'package:aqua_chat/src/public_types.dart';
import 'package:aqua_chat/src/ui/chat_screen.dart';
import 'package:aqua_chat/src/ui/feed_widgets.dart';
import 'package:aqua_chat/src/ui/texts.dart';
import 'package:aqua_chat/src/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Map<String, dynamic> card(String id, String title) => <String, dynamic>{
      'id': id,
      'title': title,
      'subtitle': 'Вода Ниагара Премиум 19 л × 2 шт · 620 ₽',
      'badge': 'В пути',
      'payload': title,
    };

Map<String, dynamic> openAction(String label) => <String, dynamic>{
      'id': 'act',
      'type': 'deeplink',
      'label': label,
      'target': 'order',
      'params': <String, dynamic>{'order_id': 'ORD-1'},
    };

class _Setup {
  _Setup(this.h, this.controller, this.links);
  final Harness h;
  final ChatController controller;
  final List<AquaChatLink> links;
}

Future<_Setup> pumpChat(
  WidgetTester tester,
  List<Map<String, dynamic>> items, {
  bool withOnLink = true,
  List<Map<String, dynamic>> start = const [],
}) async {
  final links = <AquaChatLink>[];
  final h = Harness(handler: (req) {
    if (req.path.endsWith('/open')) {
      return jsonRes(
          openJson(mode: 'guest', guestId: 'g_1', items: items, start: start));
    }
    if (req.path.endsWith('/messages') && req.method == 'POST') {
      return jsonRes(<String, dynamic>{
        'item': feedItemJson('srv:new',
            eventId: 99,
            role: 'client',
            text: (req.json['text'] as String?) ?? 'x',
            cmid: req.json['client_message_id'] as String),
      }, 202);
    }
    return jsonRes(<String, dynamic>{'unread_count': 0});
  });
  final controller = ChatController(
    api: h.api,
    tokens: h.tokens,
    guest: h.guest,
    log: h.log,
    emit: (_) {},
    setUnread: (_) {},
  );
  final config = ChatConfig(
    theme: const AquaChatTheme(),
    texts: const AquaChatTexts(),
    links: LinkHandler(
      onLink: withOnLink
          ? (l) {
              links.add(l);
              return true;
            }
          : null,
      launcher: (_) async => true,
    ),
  );
  await tester.pumpWidget(MaterialApp(
    home: ChatScreen(controller: controller, config: config),
  ));
  await tester.pump();
  await tester.pump();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
  return _Setup(h, controller, links);
}

void main() {
  testWidgets('ответ «по какому заказу?» с карточкой и двумя кнопками рисуется',
      (tester) async {
    final s = await pumpChat(tester, <Map<String, dynamic>>[
      feedItemJson('a:1',
          eventId: 1,
          text: 'Подскажите, пожалуйста, по какому заказу вопрос?',
          cards: <Map<String, dynamic>>[
            card('ORD-984120', 'Заказ №984120 на сегодня')
          ],
          quickReplies: <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'other_order',
              'label': 'Другой заказ',
              'payload': 'Другой заказ'
            },
            <String, dynamic>{
              'id': 'no_order',
              'label': 'Не про заказ',
              'payload': 'Не про заказ'
            },
          ]),
    ]);
    expect(find.text('Подскажите, пожалуйста, по какому заказу вопрос?'),
        findsOneWidget);
    expect(find.text('Заказ №984120 на сегодня'), findsOneWidget);
    expect(find.text('В пути'), findsOneWidget);
    expect(find.text('Другой заказ'), findsOneWidget);
    expect(find.text('Не про заказ'), findsOneWidget);

    // Нажатие кнопки: реплика клиента в ленте, блок кнопок скрыт.
    await tester.tap(find.text('Другой заказ'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Не про заказ'), findsNothing);
    expect(s.h.where('POST', '/messages').single.json['reply_to']['kind'],
        'quick_reply');
  });

  testWidgets(
      'у старых сообщений кнопки скрыты, карточки неактивны, переходы живы',
      (tester) async {
    final s = await pumpChat(tester, <Map<String, dynamic>>[
      feedItemJson('a:1',
          eventId: 1,
          text: 'Старый вопрос',
          cards: <Map<String, dynamic>>[
            card('ORD-1', 'Старая карточка')
          ],
          quickReplies: <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'q',
              'label': 'Старая кнопка',
              'payload': 'p'
            },
          ],
          actions: <Map<String, dynamic>>[
            openAction('Открыть заказ')
          ]),
      feedItemJson('c:1', eventId: 2, role: 'client', text: 'Отвечаю'),
      feedItemJson('a:2', eventId: 3, text: 'Новый ответ'),
    ]);
    expect(find.text('Старая кнопка'), findsNothing);
    expect(find.text('Старая карточка'), findsOneWidget);
    await tester.tap(find.text('Старая карточка'), warnIfMissed: false);
    await tester.pump();
    expect(s.h.where('POST', '/messages'), isEmpty);
    expect(find.text('Открыть заказ'), findsOneWidget);
    await tester.tap(find.text('Открыть заказ'));
    await tester.pump();
    expect(s.links.single.target, 'order');
    expect(s.links.single.params['order_id'], 'ORD-1');
  });

  testWidgets('deeplink без onLink скрыт, phone остаётся', (tester) async {
    await pumpChat(
      tester,
      <Map<String, dynamic>>[
        feedItemJson('a:1', actions: <Map<String, dynamic>>[
          openAction('Открыть заказ'),
          <String, dynamic>{
            'id': 'p',
            'type': 'phone',
            'label': 'Позвонить',
            'target': '+78001234567'
          },
          <String, dynamic>{
            'id': 'z',
            'type': 'hologram',
            'label': 'Неизвестное',
            'target': 'x'
          },
        ]),
      ],
      withOnLink: false,
    );
    expect(find.text('Открыть заказ'), findsNothing);
    expect(find.text('Неизвестное'), findsNothing);
    expect(find.text('Позвонить'), findsOneWidget);
  });

  testWidgets('HTML показан текстом, не исполняется', (tester) async {
    await pumpChat(tester, <Map<String, dynamic>>[
      feedItemJson('a:1',
          text: '<b>Привет</b> <a href="javascript:x">ссылка</a>'),
    ]);
    expect(find.text('<b>Привет</b> <a href="javascript:x">ссылка</a>'),
        findsOneWidget);
  });

  testWidgets(
      'плашка статуса, неизвестный вид плашки игнорируется, передача специалисту',
      (tester) async {
    final banner = feedItemJson('b:1', text: '')
      ..['message'] = null
      ..['status_banner'] = <String, dynamic>{
        'type': 'warning',
        'text': 'Курьер задерживается'
      };
    final unknown = feedItemJson('b:2', text: '')
      ..['message'] = null
      ..['status_banner'] = <String, dynamic>{
        'type': 'sparkle',
        'text': 'Не рисуется'
      };
    await pumpChat(tester, <Map<String, dynamic>>[
      banner,
      unknown,
      feedItemJson('a:1', eventId: 5, text: 'Ок')
    ]);
    expect(find.text('Курьер задерживается'), findsOneWidget);
    expect(find.text('Не рисуется'), findsNothing);
  });

  testWidgets(
      'состояние «Чат временно недоступен» с контактами и без технических кодов',
      (tester) async {
    final h = Harness(handler: (req) => errorRes('SERVICE_UNAVAILABLE', 503));
    final c = ChatController(
      api: h.api,
      tokens: h.tokens,
      guest: h.guest,
      log: h.log,
      emit: (_) {},
      setUnread: (_) {},
      reconnectBase: const Duration(hours: 1),
    );
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        controller: c,
        config: ChatConfig(
          theme: const AquaChatTheme(),
          texts: const AquaChatTexts(supportContacts: '8 800 000-00-00'),
          links: LinkHandler(),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('Чат временно недоступен'), findsOneWidget);
    expect(find.text('8 800 000-00-00'), findsOneWidget);
    expect(find.textContaining('503'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });

  testWidgets('426: «Обновите приложение», кнопка только с onLink',
      (tester) async {
    final h = Harness(handler: (req) => errorRes('SDK_UNSUPPORTED', 426));
    final c = ChatController(
      api: h.api,
      tokens: h.tokens,
      guest: h.guest,
      log: h.log,
      emit: (_) {},
      setUnread: (_) {},
    );
    final links = <AquaChatLink>[];
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        controller: c,
        config: ChatConfig(
          theme: const AquaChatTheme(),
          texts: const AquaChatTexts(),
          links: LinkHandler(onLink: (l) {
            links.add(l);
            return true;
          }),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('Обновите приложение'), findsOneWidget);
    await tester.tap(find.text('Обновить'));
    await tester.pump();
    expect(links.single.target, 'app_update');
    expect(h.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });

  testWidgets(
      'поле ввода: отправка по кнопке, без источника фото «Прикрепить» скрыта',
      (tester) async {
    final s = await pumpChat(
        tester, <Map<String, dynamic>>[feedItemJson('a:1', eventId: 1)]);
    expect(find.byIcon(Icons.attach_file), findsNothing);
    await tester.enterText(find.byType(TextField), 'Где мой заказ?');
    await tester.pump();
    await tester.tap(find.byTooltip('Отправить'));
    await tester.pump();
    await tester.pump();
    final post = s.h.where('POST', '/messages').single.json;
    expect(post['text'], 'Где мой заказ?');
    expect(post['reply_to'], isNull);
    expect(find.text('Где мой заказ?'), findsOneWidget);
  });

  testWidgets('у интерактивных элементов есть семантические подписи',
      (tester) async {
    final handle = tester.ensureSemantics();
    await pumpChat(tester, <Map<String, dynamic>>[
      feedItemJson('a:1', eventId: 1, cards: <Map<String, dynamic>>[
        card('ORD-1', 'Заказ №1')
      ], quickReplies: <Map<String, dynamic>>[
        <String, dynamic>{'id': 'q', 'label': 'Другой заказ', 'payload': 'p'},
      ], actions: <Map<String, dynamic>>[
        openAction('Открыть заказ')
      ]),
    ]);
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });
}

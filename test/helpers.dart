import 'dart:async';
import 'dart:convert';

import 'package:aqua_chat/src/api/chat_api.dart';
import 'package:aqua_chat/src/api/transport.dart';
import 'package:aqua_chat/src/core/basics.dart';
import 'package:aqua_chat/src/core/token_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Фейковые часы.
class FakeClock extends Clock {
  FakeClock(this.t);
  DateTime t;

  @override
  DateTime now() => t;

  void advance(Duration d) => t = t.add(d);
}

String _b64(Object o) =>
    base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');

/// JWT без настоящей подписи: пакет читает только `exp`.
String makeJwt(DateTime exp, {String tag = 'a', String? id}) =>
    '${_b64({'alg': 'ES256'})}.${_b64({
          'exp': exp.millisecondsSinceEpoch ~/ 1000,
          'tag': tag,
          if (id != null) 'id': id,
        })}.sig$tag';

/// Запрос, как его увидел сервер.
class Req {
  Req(this.method, this.url, this.headers, this.body,
      [this.bodyBytes = const <int>[]]);
  final String method;
  final Uri url;
  final Map<String, String> headers;
  final String body;
  final List<int> bodyBytes;

  String get path => url.path;
  Map<String, dynamic> get json => body.isEmpty
      ? <String, dynamic>{}
      : jsonDecode(body) as Map<String, dynamic>;
}

http.StreamedResponse jsonRes(Object body,
    [int status = 200, Map<String, String>? headers]) {
  return http.StreamedResponse(
    Stream<List<int>>.value(utf8.encode(jsonEncode(body))),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
      ...?headers,
    },
  );
}

http.StreamedResponse errorRes(String code, int status,
        [Map<String, String>? headers]) =>
    jsonRes(<String, dynamic>{
      'error': <String, dynamic>{
        'code': code,
        'message': 'm',
        'request_id': 'r'
      },
    }, status, headers);

Map<String, dynamic> feedItemJson(
  String id, {
  int eventId = 1,
  String role = 'assistant',
  String text = 'Привет',
  String? cmid,
  List<Map<String, dynamic>> cards = const [],
  List<Map<String, dynamic>> quickReplies = const [],
  List<Map<String, dynamic>> actions = const [],
  String createdAt = '2026-12-21T10:00:00+03:00',
}) =>
    <String, dynamic>{
      'id': id,
      'event_id': eventId,
      'conversation_id': 'conv',
      'client_message_id': cmid,
      'message': <String, dynamic>{
        'id': id,
        'sender_role': role,
        'sender_label': null,
        'text': text,
        'created_at': createdAt,
      },
      'status_banner': null,
      'cards': cards,
      'quick_replies': quickReplies,
      'actions': actions,
      'attachments': <dynamic>[],
    };

Map<String, dynamic> openJson({
  String mode = 'client',
  String? guestId,
  bool merged = false,
  List<Map<String, dynamic>> items = const [],
  int lastEventId = 10,
  int unread = 0,
  Map<String, dynamic>? handoff,
  List<Map<String, dynamic>> start = const [],
  String? nextCursor,
  int textMax = 4000,
}) =>
    <String, dynamic>{
      'mode': mode,
      'guest_id': guestId,
      'merged': merged,
      'feed': <String, dynamic>{'items': items, 'next_cursor': nextCursor},
      'last_event_id': lastEventId,
      'unread_count': unread,
      'handoff': handoff,
      'start': <String, dynamic>{'quick_replies': start},
      'limits': <String, dynamic>{'text_max_length': textMax},
      'token_refresh_hint_s': 300,
    };

/// Стенд: MockClient, транспорт, токены, гостевой id.
class Harness {
  Harness({
    required this.handler,
    Future<String?> Function()? tokenProvider,
    Clock? clock,
    this.logLines,
    AquaChatStorage? storage,
  })  : storage = storage ?? InMemoryAquaChatStorage(),
        log = AquaLog(enabled: logLines != null, sink: logLines?.add) {
    client = MockClient.streaming((request, bodyStream) async {
      final bytes = await bodyStream.toBytes();
      final body = utf8.decode(bytes, allowMalformed: true);
      final req = Req(request.method, request.url,
          Map<String, String>.from(request.headers), body, bytes);
      requests.add(req);
      return handler(req);
    });
    tokens = TokenManager(
      provider: tokenProvider ?? () async => null,
      clock: clock ?? const SystemClock(),
      log: log,
    );
    guest = GuestIdHolder(this.storage, log);
    transport = Transport(
      client: client,
      baseUrl: Uri.parse('https://chat.example.test'),
      channelKey: 'ck_test_key',
      tokens: tokens,
      guest: guest,
      log: log,
      appVersion: '2.14.0+512',
      platform: 'android',
    );
    api = ChatApi(transport);
  }

  final FutureOr<http.StreamedResponse> Function(Req req) handler;
  final List<String>? logLines;
  final AquaChatStorage storage;
  final AquaLog log;
  final List<Req> requests = <Req>[];
  late final http.Client client;
  late final TokenManager tokens;
  late final GuestIdHolder guest;
  late final Transport transport;
  late final ChatApi api;

  Iterable<Req> where(String method, String path) =>
      requests.where((r) => r.method == method && r.path.endsWith(path));
}

Future<void> waitFor(bool Function() cond,
    {Duration timeout = const Duration(seconds: 5)}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > timeout) throw TimeoutException('waitFor timed out');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

// Модели ответов сервера (контракт 4.2). Разбор терпим к незнакомым полям и
// значениям: плохое поле превращается в значение по умолчанию, а не в ошибку.

String? _s(Object? v) => v == null ? null : (v is String ? v : v.toString());

int? _i(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

bool _b(Object? v, [bool def = false]) => v is bool ? v : def;

Map<String, dynamic>? _m(Object? v) {
  if (v is Map) {
    return v.map((k, val) => MapEntry(k.toString(), val));
  }
  return null;
}

List<Map<String, dynamic>> _ml(Object? v) {
  if (v is! List) return const <Map<String, dynamic>>[];
  final out = <Map<String, dynamic>>[];
  for (final e in v) {
    final m = _m(e);
    if (m != null) out.add(m);
  }
  return out;
}

/// Разбор объекта из JSON, безопасный для публичного использования.
Map<String, dynamic>? asJsonMap(Object? v) => _m(v);

/// Роль отправителя.
enum SenderRole { client, assistant, specialist, system }

SenderRole _role(String? s) {
  switch (s) {
    case 'client':
      return SenderRole.client;
    case 'specialist':
      return SenderRole.specialist;
    case 'system':
      return SenderRole.system;
    default:
      return SenderRole.assistant;
  }
}

class FeedMessage {
  const FeedMessage({
    required this.id,
    required this.role,
    required this.text,
    this.senderLabel,
    this.createdAt,
  });

  final String id;
  final SenderRole role;
  final String? senderLabel;
  final String text;
  final DateTime? createdAt;

  static FeedMessage? fromJson(Object? json) {
    final m = _m(json);
    if (m == null) return null;
    return FeedMessage(
      id: _s(m['id']) ?? '',
      role: _role(_s(m['sender_role'])),
      senderLabel: _s(m['sender_label']),
      text: _s(m['text']) ?? '',
      createdAt: DateTime.tryParse(_s(m['created_at']) ?? ''),
    );
  }
}

enum BannerKind { info, success, warning }

class StatusBanner {
  const StatusBanner(this.kind, this.text);
  final BannerKind kind;
  final String text;

  /// `null` для незнакомого вида плашки (по контракту — игнорируется).
  static StatusBanner? fromJson(Object? json) {
    final m = _m(json);
    if (m == null) return null;
    BannerKind? kind;
    switch (_s(m['type'])) {
      case 'info':
        kind = BannerKind.info;
        break;
      case 'success':
        kind = BannerKind.success;
        break;
      case 'warning':
        kind = BannerKind.warning;
        break;
    }
    if (kind == null) return null;
    return StatusBanner(kind, _s(m['text']) ?? '');
  }
}

class CardItem {
  const CardItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.badge,
    required this.payload,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? badge;
  final String payload;

  static CardItem? fromJson(Map<String, dynamic> m) {
    final id = _s(m['id']);
    if (id == null) return null;
    final title = _s(m['title']) ?? '';
    return CardItem(
      id: id,
      title: title,
      subtitle: _s(m['subtitle']),
      badge: _s(m['badge']),
      payload: _s(m['payload']) ?? title,
    );
  }
}

class QuickReply {
  const QuickReply(
      {required this.id, required this.label, required this.payload});
  final String id;
  final String label;
  final String payload;

  static QuickReply? fromJson(Map<String, dynamic> m) {
    final id = _s(m['id']);
    if (id == null) return null;
    final label = _s(m['label']) ?? '';
    return QuickReply(id: id, label: label, payload: _s(m['payload']) ?? label);
  }
}

class ChatAction {
  const ChatAction({
    required this.id,
    required this.type,
    required this.label,
    required this.target,
    this.params = const <String, String>{},
  });

  final String id;

  /// `deeplink` | `phone` | `url`; другие значения пакет не рисует.
  final String type;
  final String label;
  final String target;
  final Map<String, String> params;

  static ChatAction? fromJson(Map<String, dynamic> m) {
    final type = _s(m['type']);
    if (type == null) return null;
    final params = <String, String>{};
    final p = _m(m['params']);
    if (p != null) {
      p.forEach((k, v) {
        if (v != null) params[k] = v.toString();
      });
    }
    return ChatAction(
      id: _s(m['id']) ?? '',
      type: type,
      label: _s(m['label']) ?? '',
      target: _s(m['target']) ?? '',
      params: params,
    );
  }
}

class ChatAttachment {
  const ChatAttachment({
    required this.id,
    required this.type,
    required this.url,
    this.previewUrl,
    this.width,
    this.height,
    this.sizeBytes,
    this.expiresAt,
  });

  final String id;
  final String type;
  final String url;
  final String? previewUrl;
  final int? width;
  final int? height;
  final int? sizeBytes;

  /// Когда истекают подписанные ссылки; новые — `GET /attachments/{id}`.
  final DateTime? expiresAt;

  /// Вложение без `url`, но с `id` остаётся в ленте: ссылки приходят
  /// отдельным запросом `GET /attachments/{id}` ([hasUrl] — `false`).
  bool get hasUrl => url.isNotEmpty;

  static ChatAttachment? fromJson(Map<String, dynamic> m) {
    final url = _s(m['url']);
    final id = _s(m['id']) ?? '';
    if ((url == null || url.isEmpty) && id.isEmpty) return null;
    return ChatAttachment(
      id: id,
      type: _s(m['type']) ?? 'image',
      url: url ?? '',
      previewUrl: _s(m['preview_url']),
      width: _i(m['width']),
      height: _i(m['height']),
      sizeBytes: _i(m['size_bytes']),
      expiresAt: DateTime.tryParse(_s(m['expires_at']) ?? ''),
    );
  }

  /// Ответ `POST /attachments` и `GET /attachments/{id}`: `{attachment: {...}}`.
  static ChatAttachment? fromEnvelope(Map<String, dynamic> json) {
    final m = _m(json['attachment']);
    return m == null ? null : fromJson(m);
  }
}

enum SendState { sending, sent, failed }

List<T> _mapList<T>(Object? v, T? Function(Map<String, dynamic>) f) {
  final out = <T>[];
  for (final m in _ml(v)) {
    final x = f(m);
    if (x != null) out.add(x);
  }
  return out;
}

/// Элемент ленты. Шесть видов содержимого живут в одном объекте.
class FeedItem {
  FeedItem({
    required this.id,
    this.eventId,
    this.conversationId,
    this.clientMessageId,
    this.message,
    this.statusBanner,
    this.cards = const <CardItem>[],
    this.quickReplies = const <QuickReply>[],
    this.actions = const <ChatAction>[],
    this.attachments = const <ChatAttachment>[],
    this.isLocal = false,
    this.sendState = SendState.sent,
  });

  final String id;
  final int? eventId;
  final String? conversationId;
  final String? clientMessageId;
  final FeedMessage? message;
  final StatusBanner? statusBanner;
  final List<CardItem> cards;
  final List<QuickReply> quickReplies;
  final List<ChatAction> actions;
  final List<ChatAttachment> attachments;

  /// Реплика клиента, ещё не подтверждённая сервером.
  final bool isLocal;
  SendState sendState;

  /// Локальная реплика держится внизу ленты. Не уходящая сама (ошибка без
  /// повтора) отпускается и встаёт по времени среди серверных.
  bool pinned = true;

  /// Порядок вставки в ленту, назначает FeedStore.
  int seq = 0;

  bool get isClient => message?.role == SenderRole.client;

  static FeedItem? fromJson(Object? json) {
    final m = _m(json);
    if (m == null) return null;
    final id = _s(m['id']);
    if (id == null || id.isEmpty) return null;
    return FeedItem(
      id: id,
      eventId: _i(m['event_id']),
      conversationId: _s(m['conversation_id']),
      clientMessageId: _s(m['client_message_id']),
      message: FeedMessage.fromJson(m['message']),
      statusBanner: StatusBanner.fromJson(m['status_banner']),
      cards: _mapList(m['cards'], CardItem.fromJson),
      quickReplies: _mapList(m['quick_replies'], QuickReply.fromJson),
      actions: _mapList(m['actions'], ChatAction.fromJson),
      attachments: _mapList(m['attachments'], ChatAttachment.fromJson),
    );
  }

  static List<FeedItem> listFromJson(Object? json) {
    final out = <FeedItem>[];
    if (json is List) {
      for (final e in json) {
        try {
          final it = FeedItem.fromJson(e);
          if (it != null) out.add(it);
        } catch (_) {
          // Плохой элемент пропускаем, остальные рисуем.
        }
      }
    }
    return out;
  }
}

class HandoffState {
  const HandoffState(
      {required this.status, this.afterHours = false, this.opensAt});

  /// `waiting` | `in_progress` | `returned` | `resolved`
  final String status;
  final bool afterHours;
  final String? opensAt;

  bool get isActive => status == 'waiting' || status == 'in_progress';

  static HandoffState? fromJson(Object? json) {
    final m = _m(json);
    if (m == null) return null;
    return HandoffState(
      status: _s(m['status']) ?? 'resolved',
      afterHours: _b(m['after_hours']),
      opensAt: _s(m['opens_at']),
    );
  }
}

List<String> _types(Object? v) {
  if (v is! List) return ChatLimits.defaultAttachmentTypes;
  final out = <String>[
    for (final e in v)
      if (e is String && e.isNotEmpty) e.toLowerCase(),
  ];
  return out.isEmpty ? ChatLimits.defaultAttachmentTypes : out;
}

class ChatLimits {
  const ChatLimits({
    this.textMaxLength = 4000,
    this.attachmentsMaxCount = 5,
    this.attachmentMaxBytes = 10485760,
    this.attachmentTypes = defaultAttachmentTypes,
    this.guestAttachmentsMaxCount,
  });

  static const List<String> defaultAttachmentTypes = <String>[
    'image/jpeg',
    'image/png',
    'image/heic',
  ];

  final int textMaxLength;
  final int attachmentsMaxCount;
  final int attachmentMaxBytes;
  final List<String> attachmentTypes;

  /// Предел фото в сообщении для гостя; `null` — сервер не прислал (берём 2).
  final int? guestAttachmentsMaxCount;

  static ChatLimits fromJson(Object? json) {
    final m = _m(json);
    if (m == null) return const ChatLimits();
    return ChatLimits(
      textMaxLength: _i(m['text_max_length']) ?? 4000,
      attachmentsMaxCount: _i(m['attachments_max_count']) ?? 5,
      attachmentMaxBytes: _i(m['attachment_max_bytes']) ?? 10485760,
      attachmentTypes: _types(m['attachment_types']),
      guestAttachmentsMaxCount: _i(m['guest_attachments_max_count']),
    );
  }
}

class OpenResponse {
  const OpenResponse({
    required this.mode,
    this.guestId,
    this.merged = false,
    this.items = const <FeedItem>[],
    this.nextCursor,
    this.lastEventId = 0,
    this.unreadCount = 0,
    this.handoff,
    this.startQuickReplies = const <QuickReply>[],
    this.limits = const ChatLimits(),
    this.tokenRefreshHintS = 300,
  });

  final String mode;
  final String? guestId;
  final bool merged;
  final List<FeedItem> items;
  final String? nextCursor;
  final int lastEventId;
  final int unreadCount;
  final HandoffState? handoff;
  final List<QuickReply> startQuickReplies;
  final ChatLimits limits;
  final int tokenRefreshHintS;

  bool get isGuest => mode == 'guest';

  static OpenResponse fromJson(Map<String, dynamic> m) {
    final feed = _m(m['feed']);
    final start = _m(m['start']);
    return OpenResponse(
      mode: _s(m['mode']) ?? 'client',
      guestId: _s(m['guest_id']),
      merged: _b(m['merged']),
      items: FeedItem.listFromJson(feed?['items']),
      nextCursor: _s(feed?['next_cursor']),
      lastEventId: _i(m['last_event_id']) ?? 0,
      unreadCount: _i(m['unread_count']) ?? 0,
      handoff: HandoffState.fromJson(m['handoff']),
      startQuickReplies: _mapList(start?['quick_replies'], QuickReply.fromJson),
      limits: ChatLimits.fromJson(m['limits']),
      tokenRefreshHintS: _i(m['token_refresh_hint_s']) ?? 300,
    );
  }
}

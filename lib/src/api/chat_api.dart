import 'dart:typed_data';

import '../core/basics.dart';
import '../core/photos.dart';
import '../models.dart';
import 'transport.dart';

/// Типизированные вызовы ручек канала (раздел 4.4).
class ChatApi {
  ChatApi(this.transport);

  final Transport transport;

  /// Сервер ответил `403 NOT_AVAILABLE`: клиент вне пилота, `GET /unread`
  /// больше не зовём до следующего `startUp` (новый `ChatApi`).
  bool _unreadBlocked = false;

  bool get unreadBlocked => _unreadBlocked;

  /// Новый `startUp`: клиент мог войти в пилот, спрашиваем снова.
  void resetUnreadBlock() => _unreadBlocked = false;

  Future<bool> availability() async {
    final r = await transport.send(
      'GET',
      '/availability',
      retryOnToken: false,
      timeout: const Duration(seconds: 3),
    );
    return r['available'] == true;
  }

  Future<OpenResponse> open({
    String? orderId,
    String? mergeGuestId,
    String? locale,
  }) async {
    final r = await transport.send('POST', '/open', body: <String, dynamic>{
      'order_id': orderId,
      'merge_guest_id': mergeGuestId,
      'locale': locale,
    });
    return OpenResponse.fromJson(r);
  }

  /// Страница истории: элементы от новых к старым и курсор следующей.
  Future<({List<FeedItem> items, String? next})> messages(
      {String? before}) async {
    final r = await transport.send('GET', '/messages', query: <String, String>{
      'limit': '50',
      if (before != null) 'before': before,
    });
    final next = r['next_cursor'];
    return (
      items: FeedItem.listFromJson(r['items']),
      next: next is String ? next : null,
    );
  }

  /// Отправка реплики. Повтор с тем же [clientMessageId] сервер не задваивает.
  Future<FeedItem?> postMessage({
    required String clientMessageId,
    required String text,
    Map<String, String>? replyTo,
    List<String> attachmentIds = const <String>[],
  }) async {
    final r = await transport.send('POST', '/messages', body: <String, dynamic>{
      'client_message_id': clientMessageId,
      'text': text,
      'reply_to': replyTo,
      'attachment_ids': attachmentIds,
    });
    return FeedItem.fromJson(r['item']);
  }

  Future<int?> read(String lastReadId) async {
    final r = await transport.send('POST', '/read',
        body: <String, dynamic>{'last_read_id': lastReadId});
    final v = r['unread_count'];
    return v is num ? v.toInt() : null;
  }

  Future<int?> unread() async {
    if (_unreadBlocked) return null;
    final Map<String, dynamic> r;
    try {
      r = await transport.send('GET', '/unread');
    } on AquaChatApiException catch (e) {
      if (e.status == 403 && e.code == 'NOT_AVAILABLE') _unreadBlocked = true;
      rethrow;
    }
    final v = r['unread_count'];
    return v is num ? v.toInt() : null;
  }

  /// Загрузка одного фото. Файл уже проверен на тип и размер.
  Future<ChatAttachment> uploadAttachment({
    required Uint8List bytes,
    required String mime,
    void Function(int sent, int total)? onProgress,
    UploadCancelToken? cancel,
  }) async {
    final ext = mime == 'image/png'
        ? 'png'
        : mime == 'image/heic'
            ? 'heic'
            : 'jpg';
    final r = await transport.upload(
      '/attachments',
      bytes: bytes,
      contentType: mime,
      filename: 'photo.$ext',
      onProgress: onProgress,
      cancel: cancel,
    );
    return _attachment(r);
  }

  /// Вложение со свежими подписанными ссылками.
  Future<ChatAttachment> attachment(String id) async {
    final r =
        await transport.send('GET', '/attachments/${Uri.encodeComponent(id)}');
    return _attachment(r);
  }

  ChatAttachment _attachment(Map<String, dynamic> r) {
    final a = ChatAttachment.fromEnvelope(r);
    if (a == null) throw const AquaChatApiException('BAD_RESPONSE', 0);
    return a;
  }
}

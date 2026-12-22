import '../models.dart';
import 'transport.dart';

/// Типизированные вызовы ручек канала (раздел 4.4).
class ChatApi {
  ChatApi(this.transport);

  final Transport transport;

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
  }) async {
    final r = await transport.send('POST', '/messages', body: <String, dynamic>{
      'client_message_id': clientMessageId,
      'text': text,
      'reply_to': replyTo,
      'attachment_ids': const <String>[],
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
    final r = await transport.send('GET', '/unread');
    final v = r['unread_count'];
    return v is num ? v.toInt() : null;
  }
}

import '../models.dart';

/// Лента в памяти: дедуп по `id`, порядок, локальные реплики клиента.
class FeedStore {
  final List<FeedItem> _items = <FeedItem>[];
  int _seq = 0;

  /// Элементы от старых к новым.
  List<FeedItem> get items => List<FeedItem>.unmodifiable(_items);

  int get length => _items.length;
  bool get isEmpty => _items.isEmpty;

  void clear() {
    _items.clear();
  }

  static int _compare(FeedItem a, FeedItem b) {
    if (a.isLocal != b.isLocal) return a.isLocal ? 1 : -1;
    if (!a.isLocal) {
      final ea = a.eventId;
      final eb = b.eventId;
      if (ea != null && eb != null && ea != eb) return ea.compareTo(eb);
      final ta = a.message?.createdAt;
      final tb = b.message?.createdAt;
      if (ta != null && tb != null && ta != tb) return ta.compareTo(tb);
    }
    return a.seq.compareTo(b.seq);
  }

  /// Добавляет или заменяет элемент. Возвращает true, если лента изменилась.
  bool upsert(FeedItem item) => addAll(<FeedItem>[item]);

  bool addAll(Iterable<FeedItem> incoming) {
    var changed = false;
    for (final item in incoming) {
      // Подтверждённая реплика заменяет локальную с тем же client_message_id.
      final cmid = item.clientMessageId;
      if (cmid != null && !item.isLocal) {
        final before = _items.length;
        _items.removeWhere((e) => e.isLocal && e.clientMessageId == cmid);
        if (_items.length != before) changed = true;
      }
      final idx = _items.indexWhere((e) => e.id == item.id);
      if (idx >= 0) {
        item.seq = _items[idx].seq;
        _items[idx] = item;
      } else {
        item.seq = ++_seq;
        _items.add(item);
      }
      changed = true;
    }
    if (changed) _items.sort(_compare);
    return changed;
  }

  void removeLocal(String clientMessageId) {
    _items
        .removeWhere((e) => e.isLocal && e.clientMessageId == clientMessageId);
  }

  FeedItem? byClientMessageId(String cmid) {
    for (final e in _items) {
      if (e.clientMessageId == cmid) return e;
    }
    return null;
  }

  /// Идентификатор последнего элемента (для отметки прочтения).
  FeedItem? get last => _items.isEmpty ? null : _items.last;

  /// Элемент ассистента с активными кнопками: последний элемент ассистента,
  /// если после него нет реплики клиента. Иначе `null`.
  FeedItem? get activeInteractive {
    for (var i = _items.length - 1; i >= 0; i--) {
      final it = _items[i];
      final role = it.message?.role;
      if (role == SenderRole.client) return null;
      if (role == SenderRole.assistant) return it;
    }
    return null;
  }
}

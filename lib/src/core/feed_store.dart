import '../models.dart';

/// Лента в памяти: дедуп по `id`, порядок, локальные реплики клиента.
class FeedStore {
  final List<FeedItem> _items = <FeedItem>[];
  int _seq = 0;

  /// Счётчик для старых страниц: идёт вниз, чтобы они стояли раньше всего,
  /// что уже есть в ленте.
  int _lowSeq = 0;

  /// Элементы от старых к новым.
  List<FeedItem> get items => List<FeedItem>.unmodifiable(_items);

  int get length => _items.length;
  bool get isEmpty => _items.isEmpty;

  void clear() {
    _items.clear();
  }

  static int _compare(FeedItem a, FeedItem b) {
    final pa = a.isLocal && a.pinned;
    final pb = b.isLocal && b.pinned;
    if (pa != pb) return pa ? 1 : -1;
    if (!pa) {
      // Серверные и «отпущенные» локальные реплики: по номеру события
      // (у локальных его нет), затем по времени, затем по порядку вставки.
      final ea = a.isLocal ? null : a.eventId;
      final eb = b.isLocal ? null : b.eventId;
      if (ea != null && eb != null && ea != eb) return ea.compareTo(eb);
      final ta = a.message?.createdAt;
      final tb = b.message?.createdAt;
      if (ta != null && tb != null && ta != tb) return ta.compareTo(tb);
    }
    return a.seq.compareTo(b.seq);
  }

  /// Страница истории: элементы в порядке сервера, от новых к старым
  /// (у истории `event_id` равен 0, порядок задаёт только он).
  ///
  /// [older] — страница старше всего, что уже в ленте (`loadOlder`): она
  /// получает убывающие номера. Иначе — страница при открытии: номера
  /// растут от самого старого её элемента к самому новому.
  bool addPage(List<FeedItem> newestFirst, {required bool older}) {
    var changed = false;
    final fresh = <FeedItem>[];
    for (final item in newestFirst) {
      final idx = _items.indexWhere((e) => e.id == item.id);
      if (idx >= 0) {
        item.seq = _items[idx].seq;
        _items[idx] = item;
        changed = true;
      } else {
        fresh.add(item);
      }
    }
    if (older) {
      for (final item in fresh) {
        item.seq = --_lowSeq;
        _items.add(item);
      }
    } else {
      for (final item in fresh.reversed) {
        item.seq = ++_seq;
        _items.add(item);
      }
    }
    if (fresh.isNotEmpty) changed = true;
    if (changed) _items.sort(_compare);
    return changed;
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

  /// Локальная реплика больше не держится внизу ленты (не уйдёт сама):
  /// встаёт по времени среди серверных. [pinned] `true` возвращает вниз.
  void setPinned(String clientMessageId, bool pinned) {
    var changed = false;
    for (final e in _items) {
      if (e.isLocal && e.clientMessageId == clientMessageId) {
        if (e.pinned != pinned) {
          e.pinned = pinned;
          changed = true;
        }
      }
    }
    if (changed) _items.sort(_compare);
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

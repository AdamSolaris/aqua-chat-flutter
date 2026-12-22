import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../api/chat_api.dart';
import '../api/sse_client.dart';
import '../models.dart';
import '../public_types.dart';
import 'attachment_cache.dart';
import 'basics.dart';
import 'feed_store.dart';
import 'photos.dart';
import 'token_manager.dart';

enum ChatPhase { loading, ready, unavailable, updateRequired }

class _Outgoing {
  _Outgoing(this.cmid, this.text, this.kind, this.replyTo,
      [this.attachments = const <ChatAttachment>[]]);
  String cmid;
  final String text;

  /// `text` | `quick_reply` | `card` | `photo`
  final String kind;
  final Map<String, String>? replyTo;

  /// Загруженные фото: их `id` уходят в `attachment_ids` при каждом повторе.
  final List<ChatAttachment> attachments;
  bool reported = false;
}

enum PendingState { uploading, uploaded, failed }

/// Фото, выбранное для отправки: миниатюра, прогресс загрузки, итог.
class PendingPhoto {
  PendingPhoto(this.id, this.photo, this.mime, this.preview);

  final String id;
  final PickedPhoto photo;
  final String mime;

  /// Содержимое для миниатюры над полем ввода.
  final Uint8List preview;
  PendingState state = PendingState.uploading;

  /// Доля загруженного, 0..1.
  double progress = 0;
  AttachIssue? issue;
  ChatAttachment? attachment;
  UploadCancelToken cancel = UploadCancelToken();
}

int _pow2(int n) => 1 << (n < 1 ? 0 : (n > 5 ? 4 : n - 1));

typedef ChannelFactory = RealtimeChannel Function(
  void Function(RealtimeEvent event) onEvent,
  void Function(AquaChatApiException error) onError,
);

/// Логика одного открытого экрана чата: открытие, лента, отправка, поток.
class ChatController extends ChangeNotifier {
  ChatController({
    required this.api,
    required this.tokens,
    required this.guest,
    required this.log,
    required this.emit,
    required this.setUnread,
    this.orderId,
    this.source = 'button',
    this.localeCode,
    this.channelFactory,
    this.photoPicker,
    AttachmentCache? attachmentCache,
    this.sendRetryBase = const Duration(seconds: 3),
    this.reconnectBase = const Duration(seconds: 5),
    this.typingTimeout = const Duration(seconds: 60),
  }) : attachmentCache = attachmentCache ?? AttachmentCache();

  final ChatApi api;
  final TokenManager tokens;
  final GuestIdHolder guest;
  final AquaLog log;
  final void Function(AquaChatEvent event) emit;
  final void Function(int count) setUnread;
  final String? localeCode;
  final ChannelFactory? channelFactory;

  /// Источник фото; `null` — кнопка «Прикрепить фото» скрыта.
  final PhotoPicker? photoPicker;
  final AttachmentCache attachmentCache;
  final Duration sendRetryBase;
  final Duration reconnectBase;
  final Duration typingTimeout;

  String? orderId;
  String source;

  final FeedStore store = FeedStore();
  ChatPhase phase = ChatPhase.loading;
  bool typing = false;
  bool isGuestMode = false;
  HandoffState? handoff;
  ChatLimits limits = const ChatLimits();
  List<QuickReply> startReplies = const <QuickReply>[];
  String? nextCursor;
  bool loadingOlder = false;

  /// Счётчик «ошибок открытия подряд» для нарастающей паузы.
  int _openFailures = 0;
  int _openGen = 0;
  bool _disposed = false;
  RealtimeChannel? _channel;
  Timer? _retryTimer;
  Timer? _typingTimer;
  Timer? _tokenTimer;
  Timer? _readTimer;
  Timer? _pumpTimer;
  DateTime? _lastReadAt;
  String? _lastReadSent;
  bool _pumping = false;
  int _pumpFails = 0;
  int _localCounter = 0;
  final List<_Outgoing> _queue = <_Outgoing>[];
  final Map<String, _Outgoing> _outgoing = <String, _Outgoing>{};

  /// Фото к отправке, в порядке добавления.
  final List<PendingPhoto> pending = <PendingPhoto>[];

  /// Последняя причина отказа для показа над полем ввода.
  AttachIssue? attachIssue;
  Future<void> _uploadChain = Future<void>.value();
  int _pendingCounter = 0;

  bool get disposed => _disposed;
  RealtimeChannel? get channel => _channel;

  bool _alive(int gen) => !_disposed && gen == _openGen;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ---------------------------------------------------------------- открытие

  Future<void> open({bool silent = false}) async {
    final gen = ++_openGen;
    _retryTimer?.cancel();
    _channel?.stop();
    if (phase != ChatPhase.ready) {
      phase = ChatPhase.loading;
      _notify();
    }
    var dropMerge = false;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final tr = await tokens.acquire();
        if (!_alive(gen)) return;
        if (tr.unavailable) {
          _fail(gen, const AquaChatApiException('TOKEN_UNAVAILABLE', 0));
          return;
        }
        final merge = (!dropMerge && tr.token != null) ? guest.value : null;
        final r = await api.open(
          orderId: orderId,
          mergeGuestId: merge,
          locale: localeCode,
        );
        if (!_alive(gen)) return;
        await _apply(r, silent);
        return;
      } on AquaChatApiException catch (e) {
        if (!_alive(gen)) return;
        if (e.code == 'GUEST_INVALID') {
          await guest.clear();
          continue;
        }
        if (e.code == 'GUEST_MERGED_ELSEWHERE') {
          await guest.clear();
          dropMerge = true;
          continue;
        }
        _fail(gen, e);
        return;
      }
    }
    _fail(gen, const AquaChatApiException('GUEST_INVALID', 403));
  }

  Future<void> _apply(OpenResponse r, bool silent) async {
    if (r.merged) {
      await guest.clear();
    } else if (r.isGuest && r.guestId != null && r.guestId != guest.value) {
      await guest.set(r.guestId!);
    }
    tokens.refreshHintSeconds = r.tokenRefreshHintS;
    final locals = store.items.where((e) => e.isLocal).toList();
    store.clear();
    store.addAll(r.items);
    store.addAll(locals);
    nextCursor = r.nextCursor;
    handoff = r.handoff;
    limits = r.limits;
    startReplies = r.startQuickReplies;
    isGuestMode = r.isGuest;
    typing = false;
    _openFailures = 0;
    phase = ChatPhase.ready;
    setUnread(r.unreadCount);
    if (!silent) {
      emit(AquaChatEvent('chat_opened', <String, String>{
        'source': source,
        'mode': r.isGuest ? 'guest' : 'client',
      }));
    }
    _startChannel(r.lastEventId);
    _scheduleTokenRefresh();
    _notify();
    if (_queue.isNotEmpty) unawaited(_pump());
  }

  void _fail(int gen, AquaChatApiException e) {
    if (!_alive(gen)) return;
    log.d('open failed: ${e.code} ${e.status}');
    _handleError(e);
  }

  void _handleError(AquaChatApiException e) {
    if (e.status == 426) {
      phase = ChatPhase.updateRequired;
      _channel?.stop();
      _retryTimer?.cancel();
      _notify();
      return;
    }
    phase = ChatPhase.unavailable;
    _channel?.stop();
    _openFailures++;
    final secs = reconnectBase.inMilliseconds * _pow2(_openFailures);
    final delay =
        e.retryAfter ?? Duration(milliseconds: secs > 60000 ? 60000 : secs);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (!_disposed) unawaited(open(silent: true));
    });
    _notify();
  }

  /// Ручной повтор из состояния «недоступен».
  Future<void> retryNow() => open(silent: true);

  Future<void> changeOrder(String? newOrderId) async {
    orderId = newOrderId;
    source = newOrderId != null ? 'order' : source;
    await open();
  }

  /// Повторный `startUp` или `logout()`: открыть заново без перезапуска экрана.
  Future<void> restart({bool wipe = false}) async {
    if (wipe) {
      store.clear();
      _queue.clear();
      _outgoing.clear();
      _dropPending();
      attachmentCache.clear();
      handoff = null;
      startReplies = const <QuickReply>[];
      nextCursor = null;
      _lastReadSent = null;
    }
    phase = ChatPhase.loading;
    _notify();
    await open(silent: true);
  }

  // ------------------------------------------------------------ реальное время

  void _startChannel(int lastEventId) {
    final f = channelFactory;
    if (f == null) return;
    _channel ??= f(_onRealtime, _onChannelError);
    _channel!.start(lastEventId);
  }

  void _onChannelError(AquaChatApiException e) {
    if (_disposed) return;
    if (e.status == 426) {
      _handleError(e);
    } else if (e.code == 'CHANNEL_KEY_INVALID') {
      _handleError(e);
    } else if (e.code == 'TOKEN_UNAVAILABLE' || e.isTokenError) {
      // Повторный отказ токена: «временно недоступен» и повтор позже.
      if (phase == ChatPhase.ready) _handleError(e);
    }
  }

  void _onRealtime(RealtimeEvent e) {
    if (_disposed) return;
    try {
      switch (e.event) {
        case 'message.created':
          final item = FeedItem.fromJson(e.data['item']);
          if (item == null) return;
          store.upsert(item);
          if (item.message != null && item.message!.role != SenderRole.client) {
            _setTyping(false);
          }
          _notify();
          break;
        case 'typing':
          _setTyping(e.data['active'] == true);
          break;
        case 'handoff.changed':
          final h = HandoffState.fromJson(e.data['handoff']);
          handoff = h;
          if (h != null && h.status == 'waiting') {
            emit(const AquaChatEvent('handed_to_specialist'));
          }
          _notify();
          break;
        case 'unread.changed':
          final v = e.data['unread_count'];
          if (v is num) setUnread(v.toInt());
          break;
        case 'session.ended':
          unawaited(_onSessionEnded('${e.data['reason']}'));
          break;
        case 'reset':
          unawaited(open(silent: true));
          break;
        default:
          break; // незнакомое событие игнорируем
      }
    } catch (err) {
      log.d('event handling failed: ${err.runtimeType}');
    }
  }

  Future<void> _onSessionEnded(String reason) async {
    final ch = _channel;
    if (ch == null || _disposed) return;
    final last = ch.lastEventId;
    if (reason == 'guest_merged') {
      await guest.clear();
      if (tokens.hasToken) {
        ch.start(last);
      } else {
        await open(silent: true);
      }
      return;
    }
    if (reason == 'token_expired' || reason == 'token_revoked') {
      final r = await tokens.refreshAfterRejection(null);
      if (_disposed) return;
      if (r.unavailable) {
        _handleError(const AquaChatApiException('TOKEN_UNAVAILABLE', 0));
      } else {
        ch.start(last);
      }
      return;
    }
    Timer(const Duration(seconds: 3), () {
      if (!_disposed) ch.start(last);
    });
  }

  void _setTyping(bool on) {
    _typingTimer?.cancel();
    if (on) {
      _typingTimer = Timer(typingTimeout, () {
        typing = false;
        _notify();
      });
    }
    if (typing != on) {
      typing = on;
      _notify();
    }
  }

  /// Жизненный цикл приложения: в фоне поток закрыт, при возврате — с последним номером.
  void onLifecycle(AppLifecycleState state) {
    final ch = _channel;
    if (ch == null || _disposed) return;
    if (state == AppLifecycleState.paused) {
      ch.stop();
    } else if (state == AppLifecycleState.resumed && phase == ChatPhase.ready) {
      ch.start(ch.lastEventId);
      unawaited(refreshUnread());
    }
  }

  Future<void> refreshUnread() async {
    try {
      final n = await api.unread();
      if (n != null) setUnread(n);
    } catch (_) {
      // Счётчик не критичен.
    }
  }

  void _scheduleTokenRefresh() {
    _tokenTimer?.cancel();
    final d = tokens.timeUntilRefresh();
    if (d == null) return;
    _tokenTimer = Timer(d + const Duration(seconds: 1), () async {
      if (_disposed) return;
      await tokens.acquire();
      _scheduleTokenRefresh();
    });
  }

  // --------------------------------------------------------------- история

  Future<void> loadOlder() async {
    final cursor = nextCursor;
    if (cursor == null || loadingOlder || phase != ChatPhase.ready) return;
    loadingOlder = true;
    _notify();
    try {
      final page = await api.messages(before: cursor);
      if (_disposed) return;
      store.addAll(page.items);
      nextCursor = page.next;
    } on AquaChatApiException catch (e) {
      log.d('history failed: ${e.code}');
    } finally {
      loadingOlder = false;
      _notify();
    }
  }

  // --------------------------------------------------------------- отправка

  void sendText(String text) {
    final t = text.trim();
    if (t.isEmpty || t.length > limits.textMaxLength) return;
    _enqueue(_Outgoing(uuidV4(), t, 'text', null), t);
  }

  // ------------------------------------------------------------------ фото

  /// Сколько фото можно приложить к одному сообщению.
  int get maxAttachments {
    final n = limits.attachmentsMaxCount;
    if (!isGuestMode) return n;
    final g = limits.guestAttachmentsMaxCount ?? 2;
    return g < n ? g : n;
  }

  /// Кнопка «Прикрепить фото» показывается, если есть источник и сервер разрешает.
  bool get canAttach =>
      photoPicker != null && phase == ChatPhase.ready && maxAttachments > 0;

  bool get hasPending => pending.isNotEmpty;

  /// Все выбранные фото загружены: можно отправлять.
  bool get pendingReady =>
      pending.isNotEmpty &&
      pending.every((p) => p.state == PendingState.uploaded);

  /// Есть загрузка в процессе или неудачная: отправка закрыта.
  bool get pendingBlocking =>
      pending.any((p) => p.state != PendingState.uploaded);

  void clearAttachIssue() {
    if (attachIssue != null) {
      attachIssue = null;
      _notify();
    }
  }

  void _issue(AttachIssue i) {
    attachIssue = i;
    _notify();
  }

  /// Выбор фото из камеры или галереи, проверка и загрузка каждого файла.
  Future<void> pickPhotos(PhotoSourceKind kind) async {
    final picker = photoPicker;
    if (picker == null || _disposed) return;
    attachIssue = null;
    final room = maxAttachments - pending.length;
    if (room <= 0) {
      _issue(AttachIssue.limit);
      return;
    }
    final List<PickedPhoto> picked;
    try {
      picked = await picker.pick(kind, limit: room);
    } on PhotoPermissionDenied {
      if (!_disposed) _issue(AttachIssue.permissionDenied);
      return;
    } catch (e) {
      log.d('photo pick failed: ${e.runtimeType}');
      if (!_disposed) _issue(AttachIssue.pickFailed);
      return;
    }
    if (_disposed || picked.isEmpty) return;
    AttachIssue? first;
    var free = maxAttachments - pending.length;
    for (final f in picked) {
      if (free <= 0) {
        first ??= AttachIssue.limit;
        break;
      }
      final check = await checkPhoto(f, limits);
      if (_disposed) return;
      if (!check.ok) {
        first ??= check.issue;
        continue;
      }
      final Uint8List bytes;
      try {
        bytes = await f.readAll();
      } catch (_) {
        first ??= AttachIssue.invalid;
        continue;
      }
      if (_disposed) return;
      // Размер перепроверяем по факту прочитанного.
      if (bytes.length > limits.attachmentMaxBytes) {
        first ??= AttachIssue.tooLarge;
        continue;
      }
      final p = PendingPhoto('p${++_pendingCounter}', f, check.mime!, bytes);
      pending.add(p);
      free--;
      _startUpload(p);
    }
    attachIssue = first;
    _notify();
  }

  void _startUpload(PendingPhoto p) {
    p.state = PendingState.uploading;
    p.progress = 0;
    p.issue = null;
    p.cancel = UploadCancelToken();
    _notify();
    // Файлы грузятся по одному, каждый отдельным запросом.
    _uploadChain = _uploadChain.then((_) => _upload(p));
  }

  Future<void> _upload(PendingPhoto p) async {
    if (_disposed || p.cancel.isCancelled || !pending.contains(p)) return;
    try {
      final a = await api.uploadAttachment(
        bytes: p.preview,
        mime: p.mime,
        cancel: p.cancel,
        onProgress: (sent, total) {
          if (_disposed || p.cancel.isCancelled || total <= 0) return;
          p.progress = sent / total;
          _notify();
        },
      );
      if (_disposed || p.cancel.isCancelled) return;
      p.attachment = a;
      p.progress = 1;
      p.state = PendingState.uploaded;
      _notify();
    } on UploadCancelled {
      // Пользователь убрал фото: ничего показывать не нужно.
    } on AquaChatApiException catch (e) {
      if (_disposed || p.cancel.isCancelled) return;
      p.state = PendingState.failed;
      p.issue = attachIssueFor(e);
      if (e.status == 426) _handleError(e);
      _notify();
    } catch (e) {
      log.d('upload failed: ${e.runtimeType}');
      if (_disposed || p.cancel.isCancelled) return;
      p.state = PendingState.failed;
      p.issue = AttachIssue.failed;
      _notify();
    }
  }

  /// Понятная причина по ответу сервера на загрузку.
  static AttachIssue attachIssueFor(AquaChatApiException e) {
    switch (e.status) {
      case 413:
        return AttachIssue.tooLarge;
      case 415:
        return AttachIssue.badType;
      case 422:
        return AttachIssue.invalid;
      case 429:
        return AttachIssue.rateLimited;
      case 501:
        return AttachIssue.notAvailable;
    }
    if (e.isNetwork || e.status == 0 || e.status >= 500) {
      return AttachIssue.network;
    }
    return AttachIssue.failed;
  }

  /// Убрать фото из набора; идущая загрузка отменяется.
  void removePending(String id) {
    final i = pending.indexWhere((p) => p.id == id);
    if (i < 0) return;
    pending[i].cancel.cancel();
    pending.removeAt(i);
    attachIssue = null;
    _notify();
  }

  /// Повторить загрузку фото, которое не загрузилось.
  void retryUpload(String id) {
    for (final p in pending) {
      if (p.id == id && p.state == PendingState.failed) {
        attachIssue = null;
        _startUpload(p);
        return;
      }
    }
  }

  void _dropPending() {
    for (final p in pending) {
      p.cancel.cancel();
    }
    pending.clear();
    attachIssue = null;
  }

  /// Отправка из поля ввода: текст и/или загруженные фото.
  /// Возвращает `false`, если отправлять пока нечего или фото ещё грузятся.
  bool submit(String text) {
    final t = text.trim();
    if (pending.isEmpty) {
      if (t.isEmpty || t.length > limits.textMaxLength) return false;
      sendText(t);
      return true;
    }
    if (!pendingReady || t.length > limits.textMaxLength) return false;
    final atts = <ChatAttachment>[for (final p in pending) p.attachment!];
    pending.clear();
    attachIssue = null;
    _enqueue(_Outgoing(uuidV4(), t, 'photo', null, atts), t);
    return true;
  }

  /// Нажатие кнопки быстрого ответа или карточки: `reply_to` и текст = payload.
  void sendReply({
    required String kind,
    required String id,
    required String payload,
  }) {
    _enqueue(
      _Outgoing(uuidV4(), '', kind, <String, String>{
        'kind': kind,
        'id': id,
        'payload': payload,
      }),
      payload,
    );
  }

  void _enqueue(_Outgoing o, String shownText) {
    _outgoing[o.cmid] = o;
    _queue.add(o);
    _addLocal(o, shownText);
    _notify();
    unawaited(_pump());
  }

  void _addLocal(_Outgoing o, String shownText) {
    store.upsert(FeedItem(
      id: 'local:${++_localCounter}:${o.cmid}',
      clientMessageId: o.cmid,
      isLocal: true,
      sendState: SendState.sending,
      message: FeedMessage(
        id: 'local:${o.cmid}',
        role: SenderRole.client,
        text: shownText,
        createdAt: DateTime.now(),
      ),
      attachments: o.attachments,
    ));
  }

  FeedItem? _localFor(String cmid) {
    for (final e in store.items) {
      if (e.isLocal && e.clientMessageId == cmid) return e;
    }
    return null;
  }

  void _setState(String cmid, SendState s) {
    final it = _localFor(cmid);
    if (it != null && it.sendState != s) {
      it.sendState = s;
      _notify();
    }
  }

  /// Кнопка «Повторить» у реплики с ошибкой: тот же `client_message_id`.
  void retrySend(String clientMessageId) {
    final o = _outgoing[clientMessageId];
    if (o == null) return;
    if (!_queue.contains(o)) _queue.add(o);
    _setState(clientMessageId, SendState.sending);
    unawaited(_pump());
  }

  Future<void> _pump() async {
    if (_pumping || _disposed || phase == ChatPhase.updateRequired) return;
    _pumping = true;
    _pumpTimer?.cancel();
    try {
      while (_queue.isNotEmpty && !_disposed) {
        final o = _queue.first;
        _setState(o.cmid, SendState.sending);
        try {
          final item = await api.postMessage(
            clientMessageId: o.cmid,
            text: o.text,
            replyTo: o.replyTo,
            attachmentIds: <String>[for (final a in o.attachments) a.id],
          );
          if (_disposed) return;
          _queue.remove(o);
          _outgoing.remove(o.cmid);
          _pumpFails = 0;
          if (item != null) {
            store.upsert(item);
          } else {
            _setState(o.cmid, SendState.sent);
          }
          if (!o.reported) {
            o.reported = true;
            emit(AquaChatEvent(
                'message_sent', <String, String>{'kind': o.kind}));
          }
          _setTyping(false);
          _notify();
        } on AquaChatApiException catch (e) {
          if (_disposed) return;
          if (e.status == 426) {
            _handleError(e);
            _setState(o.cmid, SendState.failed);
            return;
          }
          if (e.code == 'IDEMPOTENCY_CONFLICT') {
            _queue.remove(o);
            _outgoing.remove(o.cmid);
            final old = _localFor(o.cmid);
            final shown = old?.message?.text ?? o.text;
            final fresh =
                _Outgoing(uuidV4(), o.text, o.kind, o.replyTo, o.attachments);
            if (old != null) {
              // Убираем старую локальную реплику, добавляем новую с новым id.
              store.removeLocal(o.cmid);
            }
            _outgoing[fresh.cmid] = fresh;
            _queue.add(fresh);
            _addLocal(fresh, shown);
            _notify();
            continue;
          }
          final retryable = e.isNetwork ||
              e.status == 0 ||
              e.status >= 500 ||
              e.status == 429 ||
              e.status == 408 ||
              e.isTokenError;
          _setState(o.cmid, SendState.failed);
          if (!retryable) {
            // Эта реплика не уйдёт; следующие не блокируем.
            _queue.remove(o);
            continue;
          }
          _pumpFails++;
          final base = sendRetryBase.inMilliseconds * _pow2(_pumpFails);
          final delay = e.retryAfter ??
              Duration(milliseconds: base > 30000 ? 30000 : base);
          _pumpTimer = Timer(delay, () {
            if (!_disposed) unawaited(_pump());
          });
          return;
        }
      }
    } finally {
      _pumping = false;
    }
  }

  // --------------------------------------------------------------- прочтение

  /// Последний элемент ленты виден на экране: отметить прочтение, не чаще раза в 2 с.
  void noteLastVisible() {
    if (_disposed || phase != ChatPhase.ready) return;
    final last = _lastServerItem();
    if (last == null || last.isClient || last.id == _lastReadSent) return;
    if (_readTimer != null) return;
    final at = _lastReadAt;
    final wait = at == null
        ? Duration.zero
        : const Duration(seconds: 2) - DateTime.now().difference(at);
    if (wait <= Duration.zero) {
      unawaited(_sendRead());
    } else {
      _readTimer = Timer(wait, () {
        _readTimer = null;
        unawaited(_sendRead());
      });
    }
  }

  FeedItem? _lastServerItem() {
    final items = store.items;
    for (var i = items.length - 1; i >= 0; i--) {
      if (!items[i].isLocal) return items[i];
    }
    return null;
  }

  Future<void> _sendRead() async {
    final last = _lastServerItem();
    if (last == null || _disposed || last.id == _lastReadSent) return;
    _lastReadAt = DateTime.now();
    _lastReadSent = last.id;
    try {
      final n = await api.read(last.id);
      if (n != null) setUnread(n);
    } on AquaChatApiException catch (e) {
      log.d('read failed: ${e.code}');
      _lastReadSent = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _openGen++;
    _retryTimer?.cancel();
    _typingTimer?.cancel();
    _tokenTimer?.cancel();
    _readTimer?.cancel();
    _pumpTimer?.cancel();
    _channel?.stop();
    _dropPending();
    super.dispose();
  }
}

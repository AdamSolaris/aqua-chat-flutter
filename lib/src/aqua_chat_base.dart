import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'api/chat_api.dart';
import 'api/sse_client.dart';
import 'api/transport.dart';
import 'core/basics.dart';
import 'core/attachment_cache.dart';
import 'core/chat_controller.dart';
import 'core/image_picker_adapter.dart';
import 'core/photos.dart';
import 'core/link_handler.dart';
import 'core/token_manager.dart';
import 'public_types.dart';
import 'ui/chat_screen.dart';
import 'ui/feed_widgets.dart';
import 'ui/texts.dart';
import 'ui/theme.dart';

/// Публичный вход пакета. Состояние одно на приложение.
abstract final class AquaChat {
  static bool _started = false;
  static AquaLog _log = AquaLog();
  static http.Client? _client;
  static Transport? _transport;
  static ChatApi? _api;
  static PhotoPicker? _photoPicker;
  static PhotoPicker? _defaultPicker;
  static final AttachmentCache _attachmentCache = AttachmentCache();
  static TokenManager? _tokens;
  static GuestIdHolder? _guest;
  static AquaChatStorage _storage = InMemoryAquaChatStorage();
  static AquaChatTheme _theme = const AquaChatTheme();
  static AquaChatTexts _texts = const AquaChatTexts();
  static LinkHandler _links = LinkHandler();
  static GlobalKey<NavigatorState>? _navigatorKey;
  static BuildContext? _lastContext;

  static final ValueNotifier<int> _unread = ValueNotifier<int>(0);
  static final StreamController<AquaChatEvent> _events =
      StreamController<AquaChatEvent>.broadcast();

  /// Все живые экраны чата (маршрут `open()` и `AquaChatView`). Экран один,
  /// но вкладка и маршрут могут оказаться вместе: `logout()` и новый `startUp`
  /// касаются каждого.
  static final Set<_ChatHostState> _hosts = <_ChatHostState>{};
  static bool _routeOpen = false;
  static Clock _clock = const SystemClock();
  static DateTime? _firstStartUpAt;
  static int _pushOpenAttempts = 0;
  static bool? _debugFirstFrameRasterized;

  // Доступность (SDK-27)
  static bool? _availability;
  static DateTime? _availabilityAt;
  static Future<bool>? _availabilityInflight;

  // Push: данные, пришедшие до startUp, и токен устройства
  // (пока только запоминается, регистрации устройства нет).
  static String? _pushToken;
  static AquaPushTokenType _pushTokenType = AquaPushTokenType.fcm;
  static bool _pendingOpenFromPush = false;
  static final Set<String> _seenPushIds = <String>{};
  static DateTime? _resumedAt;

  // ------------------------------------------------------------ жизненный цикл

  /// Инициализация. Повторный вызов (например, после входа клиента) обновляет
  /// параметры и переводит открытый гостевой чат в режим клиента.
  ///
  /// [serverUrl] обязателен: боевого адреса сервера пока нет, для проверки
  /// интеграции есть песочница `https://assistant-sandbox.service.appsol.ru`.
  /// [appVersion] пакет не определяет сам (нет зависимости от
  /// `package_info_plus`): передавайте версию своего приложения, иначе сервер
  /// видит `unknown`.
  static Future<void> startUp({
    required String channelKey,
    required Future<String?> Function() tokenProvider,
    required Uri serverUrl,
    AquaChatTheme? theme,
    AquaChatTexts? texts,
    bool Function(AquaChatLink link)? onLink,
    GlobalKey<NavigatorState>? navigatorKey,
    String? appVersion,
    AquaChatStorage? storage,
    PhotoPicker? photoPicker,
    bool debugLog = false,
    @visibleForTesting http.Client? httpClient,
    @visibleForTesting void Function(String line)? logSink,
    @visibleForTesting Clock clock = const SystemClock(),
  }) async {
    try {
      _log = AquaLog(enabled: debugLog, sink: logSink);
      _theme = theme ?? const AquaChatTheme();
      _texts = texts ?? const AquaChatTexts();
      _navigatorKey = navigatorKey;
      _links = LinkHandler(onLink: onLink, log: _log);
      if (onLink == null) {
        _log.d(
            'onLink is not set: deeplink buttons (e.g. "open order") are hidden');
      }
      if (serverUrl.scheme != 'https') {
        _log.d('serverUrl is not https: allowed only for local tests');
      }
      if (storage != null) _storage = storage;
      if (photoPicker != null) _photoPicker = photoPicker;
      final av =
          (appVersion == null || appVersion.isEmpty) ? 'unknown' : appVersion;

      _clock = clock;
      _firstStartUpAt ??= clock.now();
      final wasStarted = _started;
      var guest = _guest;
      if (guest == null) {
        guest = GuestIdHolder(_storage, _log);
      } else {
        guest.useStorage(_storage);
      }
      _guest = guest;
      await guest.load();

      final prevTokens = _tokens;
      if (prevTokens != null) {
        prevTokens.replaceProvider(tokenProvider);
      } else {
        _tokens =
            TokenManager(provider: tokenProvider, clock: clock, log: _log);
      }
      final tokens = _tokens!;

      if (httpClient != null) _client = httpClient;
      _client ??= http.Client();
      final old = _transport;
      if (old != null) {
        old
          ..client = _client!
          ..baseUrl = serverUrl
          ..channelKey = channelKey
          ..appVersion = av;
      } else {
        _transport = Transport(
          client: _client!,
          baseUrl: serverUrl,
          channelKey: channelKey,
          tokens: tokens,
          guest: guest,
          log: _log,
          appVersion: av,
        );
      }
      // Один ChatApi на процесс: экраны, созданные раньше, держат тот же объект,
      // и сброс «клиент вне пилота» касается и их.
      (_api ??= ChatApi(_transport!)).resetUnreadBlock();
      _availability = null;
      _availabilityAt = null;
      _started = true;

      // device_id для будущей регистрации push (в следующей версии).
      try {
        if (await _storage.read(kDeviceIdKey) == null) {
          await _storage.write(kDeviceIdKey, uuidV4());
        }
      } catch (e) {
        _log.d('device id storage failed: ${e.runtimeType}');
      }

      if (wasStarted) {
        // Новый клиент или провайдер: каждый открытый экран открывается заново.
        for (final c in _liveControllers()) {
          unawaited(c.restart());
        }
      }
      unawaited(_refreshUnread());
      _watchLifecycle();
      if (_pendingOpenFromPush) _scheduleOpenFromPush();
    } catch (e) {
      // startUp не должен ронять запуск приложения.
      _log.d('startUp failed: ${e.runtimeType}');
    }
  }

  static bool _lifecycleWatched = false;

  static void _watchLifecycle() {
    if (_lifecycleWatched) return;
    try {
      WidgetsBinding.instance.addObserver(_LifecycleObserver());
      _lifecycleWatched = true;
    } catch (_) {
      // Движок ещё не готов: наблюдатель добавится при следующем вызове.
    }
  }

  static void _requireStarted() {
    if (!_started) {
      throw StateError(
        'AquaChat.startUp() не вызван. Вызовите его при запуске приложения '
        '(AquaChat.startUp(channelKey:..., tokenProvider:..., serverUrl:...)).',
      );
    }
  }

  // ------------------------------------------------------------------ экран

  /// Открывает чат поверх приложения.
  static Future<void> open(BuildContext context, {String? orderId}) {
    _requireStarted();
    return _openInternal(context,
        orderId: orderId, source: orderId != null ? 'order' : 'button');
  }

  static Future<void> _openInternal(
    BuildContext context, {
    String? orderId,
    required String source,
  }) async {
    if (context.mounted) _lastContext = context;
    final live = _liveControllers();
    if (live.isNotEmpty || _routeOpen) {
      // Второй экземпляр не открываем: уже открытому передаётся заказ, а
      // закрытый `logout()` открывается заново. Вкладку с `AquaChatView`
      // переключает приложение.
      for (final a in live) {
        if (orderId != null && orderId != a.orderId) {
          unawaited(a.changeOrder(orderId));
        } else {
          unawaited(a.ensureOpen());
        }
      }
      return;
    }
    final nav = _navigatorFor(context);
    if (nav == null) {
      _log.d('no Navigator found for open()');
      return;
    }
    await _pushRoute(nav, orderId: orderId, source: source);
  }

  static Future<void> _pushRoute(
    NavigatorState nav, {
    String? orderId,
    required String source,
  }) async {
    _routeOpen = true;
    try {
      await nav.push(MaterialPageRoute<void>(
        builder: (_) =>
            ChatScreenHost(orderId: orderId, source: source, showAppBar: true),
      ));
    } finally {
      _routeOpen = false;
    }
  }

  /// Навигатор для маршрута: контекст вызова, затем `navigatorKey`, последний
  /// известный контекст и поиск по дереву. Размонтированные контексты
  /// пропускаются.
  static NavigatorState? _navigatorFor(BuildContext? context) {
    NavigatorState? of(BuildContext? c) {
      if (c == null || !c.mounted) return null;
      try {
        return Navigator.maybeOf(c, rootNavigator: true);
      } catch (_) {
        return null;
      }
    }

    return of(context) ??
        _navigatorKey?.currentState ??
        of(_lastContext) ??
        of(_findRootNavigatorContext());
  }

  static List<ChatController> _liveControllers() => <ChatController>[
        for (final h in _hosts)
          if (h._controller != null && !h._controller!.disposed) h._controller!,
      ];

  /// Чат виден на экране: маршрут сверху и вкладка не скрыта. Один лишь
  /// смонтированный экран (скрытая вкладка, закрытый другим маршрутом) не в счёт.
  static bool get isOpen => _hosts.any((h) => h._visible);

  static ValueListenable<int> get unreadCount => _unread;

  static Stream<AquaChatEvent> get events => _events.stream;

  static void _emit(AquaChatEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  // Используется ChatScreenHost.
  static ChatController _createController(
      {String? orderId, required String source}) {
    _requireStarted();
    final c = ChatController(
      api: _api!,
      tokens: _tokens!,
      guest: _guest!,
      log: _log,
      emit: _emit,
      setUnread: (n) => _unread.value = n,
      orderId: orderId,
      source: source,
      localeCode: _localeCode(),
      photoPicker:
          _photoPicker ?? (_defaultPicker ??= ImagePickerPhotoPicker()),
      attachmentCache: _attachmentCache,
      channelFactory: (onEvent, onError) => RealtimeChannel(
        transport: _transport!,
        log: _log,
        onEvent: onEvent,
        onError: onError,
      ),
    );
    return c;
  }

  static String? _localeCode() {
    try {
      final l = ui.PlatformDispatcher.instance.locale.languageCode;
      return l.isEmpty ? null : l;
    } catch (_) {
      return null;
    }
  }

  static ChatConfig _config() {
    var warned = false;
    return ChatConfig(
      theme: _theme,
      texts: _texts,
      links: _links,
      onUnsupportedDeeplink: () {
        if (!warned) {
          warned = true;
          _log.d('deeplink button hidden: onLink is not set');
        }
      },
    );
  }

  /// Выход: токен, лента, счётчик, гостевой id. Открытые экраны стираются и
  /// остаются закрытыми: tokenProvider не вызывается, пока приложение снова не
  /// вызовет `open()` или `startUp()`.
  static Future<void> logout() async {
    _requireStarted();
    _tokens?.logout();
    _unread.value = 0;
    _attachmentCache.clear();
    _availability = null;
    _availabilityAt = null;
    _availabilityInflight = null;
    // Сначала экраны (их открытие в пути устаревает), потом гостевой id: так
    // запись `guest.set` из старого открытия не переживёт выход.
    for (final c in _liveControllers()) {
      await c.restart(wipe: true);
    }
    await _guest?.clear();
    // TODO(когда сервер включит push): отвязка push-устройства
    // DELETE /channel/v1/push-devices/{device_id}.
  }

  // ----------------------------------------------------------- доступность

  /// Доступен ли ассистент клиенту (SDK-27). Любая ошибка — `false`.
  static Future<bool> isAvailable() {
    _requireStarted();
    final cached = _availability;
    final at = _availabilityAt;
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 10)) {
      return Future<bool>.value(cached);
    }
    final running = _availabilityInflight;
    if (running != null) return running;
    final f = _checkAvailability();
    _availabilityInflight = f;
    f.whenComplete(() => _availabilityInflight = null);
    return f;
  }

  static Future<bool> _checkAvailability() async {
    try {
      final r = await _api!.availability().timeout(const Duration(seconds: 3));
      _availability = r;
      _availabilityAt = DateTime.now();
      return r;
    } catch (e) {
      _log.d('availability failed: ${e.runtimeType}');
      return false;
    }
  }

  // ------------------------------------------------------------------- push

  /// Запоминает push-токен. Регистрации устройства на сервере пока нет.
  static void setPushToken(String? token,
      {AquaPushTokenType type = AquaPushTokenType.fcm}) {
    try {
      _pushToken = (token == null || token.isEmpty) ? null : token;
      _pushTokenType = type;
      // TODO(когда сервер включит push): PUT /channel/v1/push-devices
      // с токеном чата, device_id и app_id; при null — отвязка устройства.
    } catch (_) {}
  }

  /// `true`, если уведомление наше (поле `aqua_chat`). Обновляет счётчик
  /// непрочитанных; нажатие на уведомление открывает чат.
  static bool handlePush(Object message) {
    try {
      final data = _pushData(message);
      if (data == null) return false;
      final id = _pushMessageId(message);
      final repeated = id != null && !_seenPushIds.add(id);
      if (_seenPushIds.length > 50) _seenPushIds.remove(_seenPushIds.first);
      _applyPushUnread(data);
      var tap = false;
      try {
        tap = !isOpen && _looksLikeTap(repeated);
      } catch (_) {
        // Привязка Flutter недоступна (фоновый изолят): без побочных действий.
      }
      if (tap) _tapOpen();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Явное «нажали на уведомление»: открывает чат.
  static bool handlePushTap(Object message) {
    try {
      final data = _pushData(message);
      if (data == null) return false;
      _applyPushUnread(data);
      if (!isOpen) _tapOpen();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Map<dynamic, dynamic>? _pushData(Object message) {
    Map<dynamic, dynamic>? map;
    if (message is Map) {
      map = message;
    } else {
      try {
        final d = (message as dynamic).data;
        if (d is Map) map = d;
      } catch (_) {
        return null;
      }
    }
    if (map == null) return null;
    if (_isOurs(map['aqua_chat'])) return map;
    final inner = map['data'];
    if (inner is Map && _isOurs(inner['aqua_chat'])) return inner;
    return null;
  }

  static bool _isOurs(Object? v) {
    if (v == null) return false;
    final s = v.toString().toLowerCase();
    return s == '1' || s == 'true';
  }

  static String? _pushMessageId(Object message) {
    try {
      final v = (message as dynamic).messageId;
      return v is String ? v : null;
    } catch (_) {
      return null;
    }
  }

  static void _applyPushUnread(Map<dynamic, dynamic> data) {
    final raw = data['unread_count'];
    final n = raw is num ? raw.toInt() : int.tryParse('$raw');
    if (n != null && n >= 0) _unread.value = n;
    if (_started) unawaited(_refreshUnread());
  }

  /// Нажатие: приложение в фоне, только что вернулось (до 2 с) или то же
  /// уведомление пришло повторно. Холодный старт — до первого кадра.
  static bool _looksLikeTap(bool repeated) {
    if (repeated) return true;
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return true;
    final r = _resumedAt;
    if (r != null &&
        DateTime.now().difference(r) <= const Duration(seconds: 2)) {
      return true;
    }
    // Холодный старт: уведомление, запустившее приложение, приходит сразу
    // после первого `startUp` (иногда уже после первого кадра).
    final first = _firstStartUpAt;
    if (first != null &&
        _clock.now().difference(first) <= const Duration(seconds: 5)) {
      return true;
    }
    return !(_debugFirstFrameRasterized ??
        WidgetsBinding.instance.firstFrameRasterized);
  }

  static void _tapOpen() {
    _pendingOpenFromPush = true;
    if (_started) _scheduleOpenFromPush();
  }

  static void _scheduleOpenFromPush() {
    try {
      WidgetsBinding.instance.addPostFrameCallback((_) => _tryOpenFromPush());
      WidgetsBinding.instance.ensureVisualUpdate();
    } catch (_) {
      // Привязки ещё нет: попробуем при первом open() или AquaChatView.
    }
  }

  static void _tryOpenFromPush() {
    if (!_pendingOpenFromPush || !_started) return;
    if (_hosts.isNotEmpty || _routeOpen) {
      // Чат уже есть (виден или во вкладке): второй не открываем.
      _pendingOpenFromPush = false;
      for (final c in _liveControllers()) {
        unawaited(c.ensureOpen());
      }
      return;
    }
    final nav = _navigatorFor(null);
    if (nav == null) {
      // Навигатора ещё нет (холодный старт) или контекст ушёл: открытие не
      // теряется, повторяем на следующих кадрах.
      if (++_pushOpenAttempts <= 30) {
        _scheduleOpenFromPush();
      } else {
        _log.d('no Navigator for push tap: set navigatorKey in startUp');
      }
      return;
    }
    _pendingOpenFromPush = false;
    _pushOpenAttempts = 0;
    unawaited(_pushRoute(nav, source: 'push'));
  }

  static BuildContext? _findRootNavigatorContext() {
    BuildContext? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is NavigatorState) {
        found = e;
        return;
      }
      e.visitChildren(visit);
    }

    try {
      final root = WidgetsBinding.instance.rootElement;
      if (root != null) visit(root);
    } catch (_) {}
    return found;
  }

  static Future<void> _refreshUnread() async {
    final api = _api;
    if (api == null) return;
    try {
      final n = await api.unread();
      if (n != null) _unread.value = n;
    } catch (e) {
      _log.d('unread failed: ${e.runtimeType}');
    }
  }

  // ------------------------------------------------------------------ тесты

  @visibleForTesting
  static void resetForTest() {
    for (final c in _liveControllers()) {
      c.dispose();
    }
    _hosts.clear();
    _lastContext = null;
    _firstStartUpAt = null;
    _clock = const SystemClock();
    _pushOpenAttempts = 0;
    _debugFirstFrameRasterized = null;
    _started = false;
    _tokens = null;
    _transport = null;
    _api = null;
    _guest = null;
    _client = null;
    _storage = InMemoryAquaChatStorage();
    _unread.value = 0;
    _availability = null;
    _availabilityAt = null;
    _availabilityInflight = null;
    _pushToken = null;
    _pendingOpenFromPush = false;
    _seenPushIds.clear();
    _routeOpen = false;
  }

  @visibleForTesting
  static bool debugLooksLikeTap({bool repeated = false}) =>
      _looksLikeTap(repeated);

  @visibleForTesting
  static set debugFirstFrameRasterized(bool? v) =>
      _debugFirstFrameRasterized = v;

  @visibleForTesting
  static ChatApi? get debugApi => _api;

  @visibleForTesting
  static int get debugLiveCount => _hosts.length;

  @visibleForTesting
  static List<ChatController> get debugControllers => _liveControllers();

  @visibleForTesting
  static bool get debugPendingPushOpen => _pendingOpenFromPush;

  @visibleForTesting
  static String? get debugPushToken => _pushToken;

  @visibleForTesting
  static AquaPushTokenType get debugPushTokenType => _pushTokenType;
}

class _LifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      AquaChat._resumedAt = DateTime.now();
      unawaited(AquaChat._refreshUnread());
    }
  }
}

/// Создаёт контроллер экрана и подключает его к `AquaChat`.
class ChatScreenHost extends StatefulWidget {
  const ChatScreenHost({
    super.key,
    this.orderId,
    this.source = 'button',
    this.showAppBar = true,
  });

  final String? orderId;
  final String source;
  final bool showAppBar;

  @override
  State<ChatScreenHost> createState() => _ChatScreenHostState();
}

typedef _ChatHostState = _ChatScreenHostState;

class _ChatScreenHostState extends State<ChatScreenHost> {
  ChatController? _controller;
  Object? _error;

  /// Экран виден: маршрут сверху, вкладка не скрыта. Пока не построен — нет.
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    try {
      _controller = AquaChat._createController(
          orderId: widget.orderId, source: widget.source);
      AquaChat._hosts.add(this);
      AquaChat._pendingOpenFromPush = false;
    } on StateError catch (e) {
      _error = e;
    }
  }

  @override
  void didUpdateWidget(ChatScreenHost old) {
    super.didUpdateWidget(old);
    if (widget.orderId != old.orderId && widget.orderId != null) {
      unawaited(_controller?.changeOrder(widget.orderId));
    }
  }

  @override
  void dispose() {
    AquaChat._hosts.remove(this);
    // Контекст этого экрана больше не годится для открытия маршрутов.
    if (identical(AquaChat._lastContext, context)) AquaChat._lastContext = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (c == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            '${(_error as StateError?)?.message ?? 'AquaChat.startUp() не вызван'}',
            textDirection: TextDirection.ltr,
          ),
        ),
      );
    }
    AquaChat._lastContext = context;
    return ChatScreen(
      controller: c,
      config: AquaChat._config(),
      showAppBar: widget.showAppBar,
      ownsController: true,
      onVisibilityChanged: (v) => _visible = v,
    );
  }
}

/// Чат как виджет для вставки в навигацию приложения (вкладка, маршрут).
///
/// Ставьте внутрь `Scaffold` (или вашего экрана с `SafeArea`): поле ввода
/// поднимается над клавиатурой и индикатором «домой». Одновременно живёт один
/// чат: `AquaChat.open()` при смонтированном `AquaChatView` ничего не пушит,
/// а только передаёт заказ и открывает чат после `logout()`.
class AquaChatView extends StatelessWidget {
  const AquaChatView({super.key, this.orderId});

  final String? orderId;

  @override
  Widget build(BuildContext context) {
    return ChatScreenHost(
      orderId: orderId,
      source: orderId != null ? 'order' : 'button',
      showAppBar: false,
    );
  }
}

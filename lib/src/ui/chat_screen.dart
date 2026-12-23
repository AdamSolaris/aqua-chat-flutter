import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/chat_controller.dart';
import '../core/photos.dart';
import '../models.dart';
import '../public_types.dart';
import 'attachment_widgets.dart';
import 'feed_widgets.dart';
import 'texts.dart';
import 'theme.dart';

/// Экран чата. Приложение использует его через `AquaChat.open` или `AquaChatView`.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.controller,
    required this.config,
    this.showAppBar = true,
    this.ownsController = false,
    this.onMounted,
    this.onDisposed,
    this.onVisibilityChanged,
  });

  final ChatController controller;
  final ChatConfig config;
  final bool showAppBar;

  /// Экран закрывает контроллер вместе с собой.
  final bool ownsController;
  final VoidCallback? onMounted;
  final VoidCallback? onDisposed;

  /// Экран стал виден или перестал быть видимым: маршрут не закрыт другим и
  /// вкладка не скрыта (`TickerMode`).
  final ValueChanged<bool>? onVisibilityChanged;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();
  bool _newBelow = false;
  int _lastCount = 0;
  bool _started = false;
  bool _visible = false;

  ChatController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    _c.addListener(_onController);
    _lastCount = _c.store.length;
    widget.onMounted?.call();
    if (_c.phase == ChatPhase.loading && !_started) {
      _started = true;
      unawaited(_c.open());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _c.removeListener(_onController);
    _scroll.dispose();
    _input.dispose();
    widget.onDisposed?.call();
    if (widget.ownsController) _c.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _c.onLifecycle(state);
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    if (p.pixels >= p.maxScrollExtent - 200) unawaited(_c.loadOlder());
    if (p.pixels <= 80) {
      if (_newBelow) setState(() => _newBelow = false);
      _markReadIfAtBottom();
    }
  }

  /// Отметить прочитанным можно, только когда экран виден и лента у самого
  /// низа (до 80 px): иначе новые сообщения никто не видел.
  void _markReadIfAtBottom() {
    if (!mounted || !_visible) return;
    if (_scroll.hasClients && _scroll.offset > 80) return;
    _c.noteLastVisible();
  }

  void _onController() {
    final count = _c.store.length;
    if (count > _lastCount && _scroll.hasClients && _scroll.offset > 80) {
      final last = _c.store.last;
      if (last != null && !last.isClient) _newBelow = true;
    }
    _lastCount = count;
    if (mounted) setState(() {});
  }

  void _scrollToEnd() {
    if (_scroll.hasClients) {
      _scroll.animateTo(0,
          duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
    setState(() => _newBelow = false);
  }

  void _submit() {
    if (!_c.submit(_input.text)) return;
    _input.clear();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.config;
    final colors =
        cfg.theme.colorsFor(MediaQuery.platformBrightnessOf(context));
    // TickerMode.of есть и во Flutter 3.19 (минимум пакета); в новых версиях
    // его заменил valuesOf, которого в 3.19 нет.
    // ignore: deprecated_member_use
    final tabOn = TickerMode.of(context);
    final visible = (ModalRoute.of(context)?.isCurrent ?? true) && tabOn;
    if (visible != _visible) {
      _visible = visible;
      widget.onVisibilityChanged?.call(visible);
      if (visible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          // Экран закрыт `logout()`, пока был скрыт: при показе открываем.
          if (_c.phase == ChatPhase.closed) unawaited(_c.ensureOpen());
          _markReadIfAtBottom();
        });
      }
    }
    final body = ChatScope(
      controller: _c,
      config: cfg,
      colors: colors,
      child: Builder(builder: (ctx) => _buildBody(ctx, colors)),
    );
    if (!widget.showAppBar) {
      // Чат во вкладке: поле ввода не прячется под клавиатурой и индикатором
      // «домой». Внутри Scaffold клавиатуру учитывает он сам (отступ нулевой).
      return Material(
        color: colors.background,
        child: Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(child: body),
        ),
      );
    }
    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.header ?? colors.background,
        foregroundColor: colors.headerText ?? colors.assistantText,
        surfaceTintColor: colors.header ?? colors.background,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        title: _HeaderTitle(colors: colors, theme: cfg.theme, texts: cfg.texts),
        leading: IconButton(
          tooltip: cfg.texts.back,
          icon: Icon(cfg.theme.icons.back),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(child: body),
    );
  }

  Widget _buildBody(BuildContext context, AquaChatColors colors) {
    switch (_c.phase) {
      case ChatPhase.loading:
      case ChatPhase.closed:
        return const _Skeleton();
      case ChatPhase.unavailable:
        return _Unavailable(controller: _c);
      case ChatPhase.updateRequired:
        return _UpdateRequired(controller: _c);
      case ChatPhase.ready:
        return _buildChat(context, colors);
    }
  }

  Widget _buildChat(BuildContext context, AquaChatColors colors) {
    final items = _c.store.items;
    final active = _c.store.activeInteractive;
    final reversed = items.reversed.toList();
    final now = DateTime.now();
    final loc = MaterialLocalizations.of(context);
    final handoffActive = _c.handoff?.isActive ?? false;

    // Кнопки старта — только в пустой ленте или после ответа ассистента, пока
    // вопрос не у специалиста.
    final lastAssistant = items.isNotEmpty &&
        items.last.message?.role == SenderRole.assistant &&
        // У ответа свои кнопки или карточки: общие кнопки старта не нужны.
        (active == null ||
            (active.quickReplies.isEmpty && active.cards.isEmpty));
    final showStart = !_c.typing &&
        _c.startReplies.isNotEmpty &&
        !handoffActive &&
        (items.isEmpty || lastAssistant);

    // Плашка статуса: только новейшая, пока идёт передача специалисту и пока
    // она на последнем серверном элементе; иначе о передаче говорит полоса.
    String? bannerId;
    for (final it in reversed) {
      if (it.statusBanner != null) {
        bannerId = it.id;
        break;
      }
    }
    String? lastServerId;
    for (final it in reversed) {
      if (!it.isLocal) {
        lastServerId = it.id;
        break;
      }
    }
    final bannerShown =
        handoffActive && bannerId != null && bannerId == lastServerId;

    WidgetsBinding.instance.addPostFrameCallback((_) => _markReadIfAtBottom());

    return LayoutBuilder(builder: (context, box) {
      final startCap = box.maxHeight.isFinite ? box.maxHeight * 0.3 : 160.0;
      final bottomCap = box.maxHeight.isFinite ? box.maxHeight * 0.7 : 480.0;
      return _chatColumn(context, colors, items, reversed, active, now, loc,
          showStart, bannerShown ? bannerId : null, startCap, bottomCap);
    });
  }

  Widget _chatColumn(
    BuildContext context,
    AquaChatColors colors,
    List<FeedItem> items,
    List<FeedItem> reversed,
    FeedItem? active,
    DateTime now,
    MaterialLocalizations loc,
    bool showStart,
    String? bannerId,
    double startCap,
    double bottomCap,
  ) {
    final cfg = widget.config;
    final handoffActive = _c.handoff?.isActive ?? false;
    return Column(
      children: <Widget>[
        Expanded(
          child: Stack(
            children: <Widget>[
              SelectionArea(
                child: ListView.builder(
                  controller: _scroll,
                  reverse: true,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  // +1: хвост со «Печатает…» и пустым приветствием.
                  itemCount: reversed.length + 1 + (_c.loadingOlder ? 1 : 0),
                  itemBuilder: (ctx, i) {
                    if (i == 0)
                      return _Footer(controller: _c, empty: items.isEmpty);
                    if (i > reversed.length) {
                      return Padding(
                        padding: const EdgeInsets.all(12),
                        child: Center(
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: colors.accent),
                        ),
                      );
                    }
                    final item = reversed[i - 1];
                    final older = i < reversed.length ? reversed[i] : null;
                    final day = item.message?.createdAt?.toLocal();
                    final prevDay = older?.message?.createdAt?.toLocal();
                    final showDay = day != null &&
                        (prevDay == null ||
                            prevDay.year != day.year ||
                            prevDay.month != day.month ||
                            prevDay.day != day.day);
                    return Column(
                      key: ValueKey<String>(item.id),
                      children: <Widget>[
                        if (showDay)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Text(
                              formatDay(day, cfg.texts, now, loc),
                              style: cfg.theme.smallTextStyle
                                  .copyWith(color: colors.secondaryText),
                            ),
                          ),
                        FeedItemView(
                          item: item,
                          active: identical(item, active),
                          showBanner: item.id == bannerId,
                        ),
                      ],
                    );
                  },
                ),
              ),
              if (_newBelow)
                Positioned(
                  bottom: 8,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: ActionChip(
                      avatar: Icon(Icons.arrow_downward,
                          size: 16, color: colors.accent),
                      label: Text(cfg.texts.newMessages),
                      labelStyle: cfg.theme.smallTextStyle
                          .copyWith(color: colors.accent),
                      backgroundColor: colors.cardBackground,
                      side: BorderSide(color: colors.accent),
                      onPressed: _scrollToEnd,
                    ),
                  ),
                ),
            ],
          ),
        ),
        // Нижняя часть (полоса, кнопки старта, поле ввода) занимает не больше
        // 70% высоты и при нехватке места прокручивается: лента не пропадает,
        // а поле ввода не уходит за экран при крупном шрифте и клавиатуре.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: bottomCap),
          child: SingleChildScrollView(
            reverse: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (handoffActive && bannerId == null)
                  _HandoffBar(handoff: _c.handoff!),
                if (showStart)
                  // Длинный список сам прокручивается, а не вытесняет остальное.
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: startCap),
                    child: SingleChildScrollView(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: <Widget>[
                              for (final q in _c.startReplies)
                                QuickReplyChip(reply: q),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                _InputBar(
                  controller: _input,
                  chat: _c,
                  maxLength: _c.limits.textMaxLength,
                  onSend: _submit,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Заголовок шапки: круглый логотип (если задан), заголовок и подзаголовок.
class _HeaderTitle extends StatelessWidget {
  const _HeaderTitle(
      {required this.colors, required this.theme, required this.texts});
  final AquaChatColors colors;
  final AquaChatTheme theme;
  final AquaChatTexts texts;

  @override
  Widget build(BuildContext context) {
    final fg = colors.headerText ?? colors.assistantText;
    final sub = texts.subtitle;
    final avatar = theme.headerAvatar;
    return Semantics(
      header: true,
      child: Row(
        children: <Widget>[
          if (avatar != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: ExcludeSemantics(
                child: CircleAvatar(
                  radius: 20,
                  backgroundColor: colors.background,
                  backgroundImage: avatar,
                ),
              ),
            ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(texts.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textStyle.copyWith(
                        color: fg, fontSize: 17, fontWeight: FontWeight.w500)),
                if (sub != null && sub.isNotEmpty)
                  Text(sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.smallTextStyle.copyWith(
                          color:
                              colors.headerSubtitle ?? colors.secondaryText)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Нижняя часть ленты: приветствие пустого чата и «Печатает…».
class _Footer extends StatelessWidget {
  const _Footer({required this.controller, required this.empty});
  final ChatController controller;
  final bool empty;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final t = scope.config.theme;
    final c = scope.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (empty && !controller.typing && texts.emptyGreeting.isNotEmpty)
          // Приветствие — пузырём ассистента у поля ввода, как первое
          // сообщение чата; в ленту и на сервер оно не попадает.
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * 0.8),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: c.assistantBubble,
                    borderRadius: BorderRadius.circular(t.bubbleRadius),
                  ),
                  child: Text(texts.emptyGreeting,
                      style: t.textStyle.copyWith(color: c.assistantText)),
                ),
              ),
            ),
          ),
        if (controller.typing)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Semantics(
              liveRegion: true,
              child: Text(texts.typing,
                  style: t.smallTextStyle.copyWith(color: c.secondaryText)),
            ),
          ),
      ],
    );
  }
}

class _HandoffBar extends StatelessWidget {
  const _HandoffBar({required this.handoff});
  final HandoffState handoff;

  String _time(BuildContext context, String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    final l = d.toLocal();
    final loc = MaterialLocalizations.of(context);
    final now = DateTime.now();
    final sameDay =
        l.year == now.year && l.month == now.month && l.day == now.day;
    final hm = loc.formatTimeOfDay(TimeOfDay.fromDateTime(l),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    return sameDay ? hm : '${loc.formatShortDate(l)} $hm';
  }

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final c = scope.colors;
    final opens = handoff.opensAt;
    final text = (handoff.afterHours && opens != null)
        ? texts.handoffAfterHours.replaceAll('{time}', _time(context, opens))
        : texts.handoffWaiting;
    return Container(
      width: double.infinity,
      color: c.infoBanner,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Text(text,
          style:
              scope.config.theme.smallTextStyle.copyWith(color: c.bannerText)),
    );
  }
}

/// Не даёт ввести больше [max] символов. Считает кодовые точки, как сервер,
/// а не единицы UTF-16 и не графемы.
class _RunesLimit extends TextInputFormatter {
  const _RunesLimit(this.max);
  final int max;

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    if (newValue.text.runes.length <= max) return newValue;
    final cut = String.fromCharCodes(newValue.text.runes.take(max));
    final end =
        newValue.selection.end < 0 || newValue.selection.end > cut.length
            ? cut.length
            : newValue.selection.end;
    return TextEditingValue(
      text: cut,
      selection: TextSelection.collapsed(offset: end),
    );
  }
}

class _InputBar extends StatelessWidget {
  const _InputBar({
    required this.controller,
    required this.chat,
    required this.maxLength,
    required this.onSend,
  });

  final TextEditingController controller;
  final ChatController chat;
  final int maxLength;
  final VoidCallback onSend;

  Future<void> _chooseSource(BuildContext context) async {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final c = scope.colors;
    final kind = await showModalBottomSheet<PhotoSourceKind>(
      context: context,
      backgroundColor: c.cardBackground,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              iconColor: c.secondaryText,
              textColor: c.assistantText,
              leading: const Icon(Icons.photo_camera_outlined),
              title: Text(texts.attachCamera),
              onTap: () => Navigator.of(ctx).pop(PhotoSourceKind.camera),
            ),
            ListTile(
              iconColor: c.secondaryText,
              textColor: c.assistantText,
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(texts.attachGallery),
              onTap: () => Navigator.of(ctx).pop(PhotoSourceKind.gallery),
            ),
          ],
        ),
      ),
    );
    if (kind != null) await chat.pickPhotos(kind);
  }

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final c = scope.colors;
    final t = scope.config.theme;
    final texts = scope.config.texts;
    final issue = chat.attachIssue;
    return Container(
      color: c.background,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (issue != null)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    texts.attachIssueText(
                      issue,
                      maxBytes: chat.limits.attachmentMaxBytes,
                      maxCount: chat.maxAttachments,
                      maxText: maxLength,
                    ),
                    style: t.smallTextStyle.copyWith(color: c.error),
                  ),
                ),
              ),
            ),
          if (chat.hasPending) PendingPhotosStrip(controller: chat),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 12, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                if (chat.canAttach)
                  IconButton(
                    tooltip: texts.attachPhoto,
                    icon: Icon(t.icons.attach),
                    color: c.secondaryText,
                    onPressed: () => _chooseSource(context),
                  ),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      TextField(
                        controller: controller,
                        minLines: 1,
                        maxLines: 5,
                        inputFormatters: <TextInputFormatter>[
                          _RunesLimit(maxLength),
                        ],
                        keyboardType: TextInputType.multiline,
                        textCapitalization: TextCapitalization.sentences,
                        style: t.textStyle.copyWith(color: c.assistantText),
                        decoration: InputDecoration(
                          hintText: texts.inputHint,
                          hintStyle:
                              t.textStyle.copyWith(color: c.secondaryText),
                          filled: true,
                          fillColor: c.inputBackground,
                          constraints: const BoxConstraints(minHeight: 48),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(t.inputRadius),
                            borderSide: BorderSide.none,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(t.inputRadius),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(t.inputRadius),
                            borderSide: BorderSide.none,
                          ),
                          // Кнопка отправки — внутри поля, справа.
                          suffixIcon: ValueListenableBuilder<TextEditingValue>(
                            valueListenable: controller,
                            builder: (context, value, _) {
                              final enabled = chat.hasPending
                                  ? chat.pendingReady
                                  : value.text.trim().isNotEmpty;
                              return IconButton(
                                tooltip: texts.send,
                                icon: Icon(t.icons.send),
                                color: c.accent,
                                disabledColor: c.secondaryText,
                                onPressed: enabled ? onSend : null,
                              );
                            },
                          ),
                        ),
                      ),
                      // Счётчик появляется у предела, а не мешает всё время.
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: controller,
                        builder: (context, value, _) {
                          final n = value.text.runes.length;
                          if (n < maxLength * 0.9) {
                            return const SizedBox.shrink();
                          }
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(14, 2, 14, 0),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                '$n / $maxLength',
                                textAlign: TextAlign.end,
                                style: t.smallTextStyle.copyWith(
                                    color: n >= maxLength
                                        ? c.error
                                        : c.secondaryText),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Заготовка вместо вращающегося индикатора, пока чат открывается.
class _Skeleton extends StatelessWidget {
  const _Skeleton();

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final c = scope.colors;
    final r = scope.config.theme.bubbleRadius;
    const rows = <(double, double, bool)>[
      (0.6, 44, true),
      (0.4, 36, false),
      (0.75, 72, true),
      (0.5, 40, false),
      (0.65, 56, true),
    ];
    return Semantics(
      label: scope.config.texts.loading,
      liveRegion: true,
      child: ExcludeSemantics(
        child: ListView(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            for (final (f, h, left) in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: FractionallySizedBox(
                  widthFactor: f,
                  alignment:
                      left ? Alignment.centerLeft : Alignment.centerRight,
                  child: Container(
                    height: h,
                    decoration: BoxDecoration(
                      color: c.divider,
                      borderRadius: BorderRadius.circular(r),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Состояние «на весь экран» (недоступен, нужно обновить): центрируется, а при
/// крупном шрифте или в альбомной ориентации прокручивается, не переполняя экран.
class _CenteredScroll extends StatelessWidget {
  const _CenteredScroll({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              minHeight: box.maxHeight.isFinite ? box.maxHeight : 0),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.controller});
  final ChatController controller;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final t = scope.config.theme;
    final c = scope.colors;
    return _CenteredScroll(
      children: <Widget>[
        Icon(Icons.cloud_off_outlined, size: 40, color: c.secondaryText),
        const SizedBox(height: 12),
        Text(texts.unavailableTitle,
            textAlign: TextAlign.center,
            style: t.textStyle
                .copyWith(color: c.assistantText, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(texts.unavailableBody,
            textAlign: TextAlign.center,
            style: t.textStyle.copyWith(color: c.secondaryText)),
        if (texts.supportContacts.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          SelectableText(texts.supportContacts,
              textAlign: TextAlign.center,
              style: t.textStyle.copyWith(color: c.assistantText)),
        ],
        const SizedBox(height: 16),
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.accent,
            side: BorderSide(color: c.accent),
            minimumSize: const Size(64, 48),
          ),
          onPressed: controller.retryNow,
          child: Text(texts.retry),
        ),
      ],
    );
  }
}

class _UpdateRequired extends StatelessWidget {
  const _UpdateRequired({required this.controller});
  final ChatController controller;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final t = scope.config.theme;
    final c = scope.colors;
    return _CenteredScroll(
      children: <Widget>[
        Icon(Icons.system_update_outlined, size: 40, color: c.secondaryText),
        const SizedBox(height: 12),
        Text(texts.updateTitle,
            textAlign: TextAlign.center,
            style: t.textStyle
                .copyWith(color: c.assistantText, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(texts.updateBody,
            textAlign: TextAlign.center,
            style: t.textStyle.copyWith(color: c.secondaryText)),
        if (scope.config.links.canDeeplink) ...<Widget>[
          const SizedBox(height: 16),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: c.accent,
              foregroundColor: c.onAccent,
              minimumSize: const Size(64, 48),
            ),
            onPressed: () => scope.config.links.handle(
              const AquaChatLink(type: 'deeplink', target: 'app_update'),
            ),
            child: Text(texts.updateButton),
          ),
        ],
      ],
    );
  }
}

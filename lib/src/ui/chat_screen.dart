import 'dart:async';

import 'package:flutter/material.dart';

import '../core/chat_controller.dart';
import '../core/photos.dart';
import '../models.dart';
import '../public_types.dart';
import 'attachment_widgets.dart';
import 'feed_widgets.dart';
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
  });

  final ChatController controller;
  final ChatConfig config;
  final bool showAppBar;

  /// Экран закрывает контроллер вместе с собой.
  final bool ownsController;
  final VoidCallback? onMounted;
  final VoidCallback? onDisposed;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();
  bool _newBelow = false;
  int _lastCount = 0;
  bool _started = false;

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
    if (p.pixels <= 80 && _newBelow) setState(() => _newBelow = false);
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
    final body = ChatScope(
      controller: _c,
      config: cfg,
      colors: colors,
      child: Builder(builder: (ctx) => _buildBody(ctx, colors)),
    );
    final content = Material(color: colors.background, child: body);
    if (!widget.showAppBar) return content;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.background,
        foregroundColor: colors.assistantText,
        elevation: 0,
        title: Text(cfg.texts.title),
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
        return const Center(child: CircularProgressIndicator());
      case ChatPhase.unavailable:
        return _Unavailable(controller: _c);
      case ChatPhase.updateRequired:
        return _UpdateRequired(controller: _c);
      case ChatPhase.ready:
        return _buildChat(context, colors);
    }
  }

  Widget _buildChat(BuildContext context, AquaChatColors colors) {
    final cfg = widget.config;
    final items = _c.store.items;
    final active = _c.store.activeInteractive;
    final reversed = items.reversed.toList();
    final now = DateTime.now();

    final showStart = !_c.typing &&
        _c.startReplies.isNotEmpty &&
        active == null &&
        (items.isEmpty || !items.last.isClient);

    WidgetsBinding.instance.addPostFrameCallback((_) => _c.noteLastVisible());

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
                      return const Padding(
                        padding: EdgeInsets.all(12),
                        child: Center(
                            child: CircularProgressIndicator(strokeWidth: 2)),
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
                              formatDay(day, cfg.texts, now),
                              style: cfg.theme.smallTextStyle
                                  .copyWith(color: colors.secondaryText),
                            ),
                          ),
                        FeedItemView(
                            item: item, active: identical(item, active)),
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
                      avatar: const Icon(Icons.arrow_downward, size: 16),
                      label: Text(cfg.texts.newMessages),
                      onPressed: _scrollToEnd,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (_c.handoff != null && _c.handoff!.isActive)
          _HandoffBar(handoff: _c.handoff!),
        if (showStart)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  for (final q in _c.startReplies) QuickReplyChip(reply: q),
                ],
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
        if (empty && !controller.typing)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(texts.emptyGreeting,
                style: t.textStyle.copyWith(color: c.secondaryText)),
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

  String _time(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    final l = d.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final now = DateTime.now();
    final sameDay =
        l.year == now.year && l.month == now.month && l.day == now.day;
    final hm = '${two(l.hour)}:${two(l.minute)}';
    return sameDay ? hm : '${two(l.day)}.${two(l.month)} $hm';
  }

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final c = scope.colors;
    final opens = handoff.opensAt;
    final text = (handoff.afterHours && opens != null)
        ? texts.handoffAfterHours.replaceAll('{time}', _time(opens))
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
    final texts = ChatScope.of(context).config.texts;
    final kind = await showModalBottomSheet<PhotoSourceKind>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: Text(texts.attachCamera),
              onTap: () => Navigator.of(ctx).pop(PhotoSourceKind.camera),
            ),
            ListTile(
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
                    ),
                    style: t.smallTextStyle.copyWith(color: c.error),
                  ),
                ),
              ),
            ),
          if (chat.hasPending) PendingPhotosStrip(controller: chat),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 8),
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
                  child: TextField(
                    controller: controller,
                    minLines: 1,
                    maxLines: 5,
                    maxLength: maxLength,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    style: t.textStyle.copyWith(color: c.assistantText),
                    buildCounter: (context,
                            {required currentLength,
                            required isFocused,
                            maxLength}) =>
                        null,
                    decoration: InputDecoration(
                      hintText: texts.inputHint,
                      hintStyle: t.textStyle.copyWith(color: c.secondaryText),
                      filled: true,
                      fillColor: c.inputBackground,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(t.inputRadius),
                        borderSide: BorderSide(color: c.divider),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(t.inputRadius),
                        borderSide: BorderSide(color: c.divider),
                      ),
                    ),
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (context, value, _) {
                    final enabled = chat.hasPending
                        ? chat.pendingReady
                        : value.text.trim().isNotEmpty;
                    return IconButton(
                      tooltip: texts.send,
                      icon: Icon(t.icons.send),
                      color: c.accent,
                      onPressed: enabled ? onSend : null,
                    );
                  },
                ),
              ],
            ),
          ),
        ],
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.cloud_off_outlined, size: 40, color: c.secondaryText),
            const SizedBox(height: 12),
            Text(texts.unavailableTitle,
                textAlign: TextAlign.center,
                style: t.textStyle.copyWith(
                    color: c.assistantText, fontWeight: FontWeight.w600)),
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
              onPressed: controller.retryNow,
              child: Text(texts.retry),
            ),
          ],
        ),
      ),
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.system_update_outlined,
                size: 40, color: c.secondaryText),
            const SizedBox(height: 12),
            Text(texts.updateTitle,
                textAlign: TextAlign.center,
                style: t.textStyle.copyWith(
                    color: c.assistantText, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(texts.updateBody,
                textAlign: TextAlign.center,
                style: t.textStyle.copyWith(color: c.secondaryText)),
            if (scope.config.links.canDeeplink) ...<Widget>[
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => scope.config.links.handle(
                  const AquaChatLink(type: 'deeplink', target: 'app_update'),
                ),
                child: Text(texts.updateButton),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

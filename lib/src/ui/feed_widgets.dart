import 'package:flutter/material.dart';

import '../core/chat_controller.dart';
import '../core/link_handler.dart';
import '../models.dart';
import '../public_types.dart';
import 'markdown.dart';
import 'texts.dart';
import 'theme.dart';

/// Всё, что нужно виджетам ленты: тема, тексты, переходы, контроллер.
class ChatConfig {
  const ChatConfig({
    required this.theme,
    required this.texts,
    required this.links,
    this.onUnsupportedDeeplink,
  });

  final AquaChatTheme theme;
  final AquaChatTexts texts;
  final LinkHandler links;
  final void Function()? onUnsupportedDeeplink;
}

class ChatScope extends InheritedWidget {
  const ChatScope({
    super.key,
    required this.controller,
    required this.config,
    required this.colors,
    required super.child,
  });

  final ChatController controller;
  final ChatConfig config;
  final AquaChatColors colors;

  static ChatScope of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<ChatScope>();
    assert(s != null, 'ChatScope not found');
    return s!;
  }

  @override
  bool updateShouldNotify(ChatScope old) =>
      controller != old.controller ||
      config != old.config ||
      colors != old.colors;
}

const Set<String> _knownActionTypes = <String>{'deeplink', 'phone', 'url'};

/// Один элемент ленты со всеми своими частями.
class FeedItemView extends StatelessWidget {
  const FeedItemView({super.key, required this.item, required this.active});

  final FeedItem item;

  /// Элемент ассистента с активными кнопками быстрого ответа и карточками.
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final cfg = scope.config;
    final children = <Widget>[];

    final banner = item.statusBanner;
    if (banner != null) children.add(StatusBannerView(banner: banner));

    final msg = item.message;
    if (msg != null && (msg.text.isNotEmpty || item.attachments.isNotEmpty)) {
      children.add(MessageBubble(item: item));
    } else if (item.attachments.isNotEmpty) {
      children.add(AttachmentsView(attachments: item.attachments));
    }

    if (item.cards.isNotEmpty) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final c in item.cards) CardTile(card: c, active: active),
          ],
        ),
      ));
    }

    if (active && item.quickReplies.isNotEmpty) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          children: <Widget>[
            for (final q in item.quickReplies) QuickReplyChip(reply: q),
          ],
        ),
      ));
    }

    final actions = <ChatAction>[];
    for (final a in item.actions) {
      if (!_knownActionTypes.contains(a.type)) continue;
      if (a.type == 'deeplink' && !cfg.links.canDeeplink) {
        cfg.onUnsupportedDeeplink?.call();
        continue;
      }
      actions.add(a);
    }
    if (actions.isNotEmpty) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          children: <Widget>[for (final a in actions) ActionButton(action: a)],
        ),
      ));
    }

    if (children.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment:
            item.isClient ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({super.key, required this.item});
  final FeedItem item;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final c = scope.colors;
    final t = scope.config.theme;
    final texts = scope.config.texts;
    final msg = item.message!;

    Color bg;
    Color fg;
    String? label;
    switch (msg.role) {
      case SenderRole.client:
        bg = c.clientBubble;
        fg = c.clientText;
        break;
      case SenderRole.specialist:
        bg = c.specialistBubble;
        fg = c.specialistText;
        label = msg.senderLabel ?? texts.specialist;
        break;
      case SenderRole.system:
        bg = c.infoBanner;
        fg = c.bannerText;
        break;
      case SenderRole.assistant:
        bg = c.assistantBubble;
        fg = c.assistantText;
        break;
    }
    final align = msg.role == SenderRole.client
        ? Alignment.centerRight
        : Alignment.centerLeft;
    final maxWidth = MediaQuery.sizeOf(context).width * 0.8;

    return Align(
      alignment: align,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          crossAxisAlignment: msg.role == SenderRole.client
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: <Widget>[
            if (label != null)
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 2),
                child: Text(label,
                    style: t.smallTextStyle.copyWith(color: c.secondaryText)),
              ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(t.bubbleRadius),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (msg.text.isNotEmpty)
                    MarkdownText(
                      text: msg.text,
                      style: t.textStyle.copyWith(color: fg),
                      linkColor: msg.role == SenderRole.client ? fg : c.accent,
                      onLink: (u) => scope.config.links.openTextLink(u),
                    ),
                  if (item.attachments.isNotEmpty)
                    Padding(
                      padding:
                          EdgeInsets.only(top: msg.text.isNotEmpty ? 6 : 0),
                      child: AttachmentsView(attachments: item.attachments),
                    ),
                ],
              ),
            ),
            if (msg.role == SenderRole.client && item.isLocal)
              _SendStatus(item: item),
          ],
        ),
      ),
    );
  }
}

class _SendStatus extends StatelessWidget {
  const _SendStatus({required this.item});
  final FeedItem item;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final c = scope.colors;
    final style = scope.config.theme.smallTextStyle;
    if (item.sendState == SendState.failed) {
      return Semantics(
        button: true,
        label: '${texts.sendFailed}. ${texts.retry}',
        child: InkWell(
          onTap: () => scope.controller.retrySend(item.clientMessageId!),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            child: Text(
              '${texts.sendFailed} · ${texts.retry}',
              style: style.copyWith(color: c.error),
            ),
          ),
        ),
      );
    }
    if (item.sendState == SendState.sending) {
      return Padding(
        padding: const EdgeInsets.only(top: 2, right: 4),
        child:
            Text(texts.sending, style: style.copyWith(color: c.secondaryText)),
      );
    }
    return const SizedBox.shrink();
  }
}

class StatusBannerView extends StatelessWidget {
  const StatusBannerView({super.key, required this.banner});
  final StatusBanner banner;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final c = scope.colors;
    Color bg;
    IconData icon;
    switch (banner.kind) {
      case BannerKind.success:
        bg = c.successBanner;
        icon = Icons.check_circle_outline;
        break;
      case BannerKind.warning:
        bg = c.warningBanner;
        icon = Icons.warning_amber_outlined;
        break;
      case BannerKind.info:
        bg = c.infoBanner;
        icon = Icons.info_outline;
        break;
    }
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(scope.config.theme.cardRadius),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ExcludeSemantics(child: Icon(icon, size: 18, color: c.bannerText)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              banner.text,
              style: scope.config.theme.textStyle.copyWith(color: c.bannerText),
            ),
          ),
        ],
      ),
    );
  }
}

class CardTile extends StatelessWidget {
  const CardTile({super.key, required this.card, required this.active});
  final CardItem card;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final c = scope.colors;
    final t = scope.config.theme;
    final label = <String>[
      card.title,
      if (card.subtitle != null) card.subtitle!,
      if (card.badge != null) card.badge!,
    ].join(', ');
    final body = Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.cardBackground,
        border: Border.all(color: c.cardBorder),
        borderRadius: BorderRadius.circular(t.cardRadius),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(card.title,
                    style: t.textStyle.copyWith(
                        color: c.assistantText, fontWeight: FontWeight.w600)),
                if (card.subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(card.subtitle!,
                        style:
                            t.smallTextStyle.copyWith(color: c.secondaryText)),
                  ),
              ],
            ),
          ),
          if (card.badge != null)
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: c.infoBanner,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(card.badge!,
                  style: t.smallTextStyle.copyWith(color: c.bannerText)),
            ),
        ],
      ),
    );
    if (!active) {
      return Semantics(label: label, child: Opacity(opacity: 0.5, child: body));
    }
    void choose() => scope.controller
        .sendReply(kind: 'card', id: card.id, payload: card.payload);
    return Semantics(
      button: true,
      label: label,
      onTap: choose,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(t.cardRadius),
        onTap: choose,
        child: body,
      ),
    );
  }
}

class QuickReplyChip extends StatelessWidget {
  const QuickReplyChip(
      {super.key, required this.reply, this.kind = 'quick_reply'});
  final QuickReply reply;
  final String kind;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final c = scope.colors;
    return ActionChip(
      tooltip: reply.label,
      label: Text(reply.label),
      labelStyle: scope.config.theme.textStyle.copyWith(color: c.accent),
      backgroundColor: c.cardBackground,
      side: BorderSide(color: c.accent),
      onPressed: () => scope.controller
          .sendReply(kind: kind, id: reply.id, payload: reply.payload),
    );
  }
}

class ActionButton extends StatelessWidget {
  const ActionButton({super.key, required this.action});
  final ChatAction action;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final c = scope.colors;
    IconData? icon;
    if (action.type == 'phone') icon = Icons.phone_outlined;
    if (action.type == 'url') icon = Icons.open_in_new;
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.accent,
        side: BorderSide(color: c.accent),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(scope.config.theme.buttonRadius),
        ),
      ),
      icon: icon == null ? const SizedBox.shrink() : Icon(icon, size: 18),
      label: Text(action.label),
      onPressed: () => scope.config.links.handle(AquaChatLink(
        type: action.type,
        target: action.target,
        params: action.params,
      )),
    );
  }
}

/// Миниатюры вложений (до 5) и просмотр по нажатию.
class AttachmentsView extends StatelessWidget {
  const AttachmentsView({super.key, required this.attachments});
  final List<ChatAttachment> attachments;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final shown = attachments.take(5).toList();
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: <Widget>[
        for (final a in shown)
          Semantics(
            button: true,
            label: texts.attachmentOpen,
            onTap: () => _view(context, a),
            excludeSemantics: true,
            child: GestureDetector(
              onTap: () => _view(context, a),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(
                  a.previewUrl ?? a.url,
                  width: 96,
                  height: 96,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => SizedBox(
                    width: 96,
                    height: 96,
                    child: Icon(Icons.broken_image_outlined,
                        color: scope.colors.secondaryText),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _view(BuildContext context, ChatAttachment a) {
    final texts = ChatScope.of(context).config.texts;
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (ctx) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          leading: IconButton(
            tooltip: texts.attachmentClose,
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ),
        body: Center(
          child: InteractiveViewer(
            child: Image.network(
              a.url,
              errorBuilder: (_, __, ___) => const Icon(
                  Icons.broken_image_outlined,
                  color: Colors.white54),
            ),
          ),
        ),
      ),
    ));
  }
}

/// Подпись даты-разделителя.
String formatDay(DateTime d, AquaChatTexts texts, DateTime now) {
  final a = DateTime(d.year, d.month, d.day);
  final b = DateTime(now.year, now.month, now.day);
  final diff = b.difference(a).inDays;
  if (diff == 0) return texts.today;
  if (diff == 1) return texts.yesterday;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year}';
}

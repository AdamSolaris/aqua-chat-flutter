import 'package:flutter/material.dart';

import '../core/chat_controller.dart';
import '../models.dart';
import 'feed_widgets.dart';
import 'texts.dart';

/// Картинка вложения. Если ссылка истекла и картинка не загрузилась, один раз
/// запрашивает свежие ссылки (`GET /attachments/{id}`) и повторяет загрузку.
class AttachmentImage extends StatefulWidget {
  const AttachmentImage({
    super.key,
    required this.attachment,
    this.preview = true,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
  });

  final ChatAttachment attachment;

  /// `true` — миниатюра (`preview_url`), `false` — оригинал (`url`).
  final bool preview;
  final double? width;
  final double? height;
  final BoxFit fit;

  @override
  State<AttachmentImage> createState() => _AttachmentImageState();
}

class _AttachmentImageState extends State<AttachmentImage> {
  bool _refreshStarted = false;
  bool _failed = false;

  String _url(ChatAttachment a) =>
      widget.preview ? (a.previewUrl ?? a.url) : a.url;

  void _onError(ChatScope scope, String url) {
    if (_refreshStarted) {
      // Свежая ссылка тоже не открылась: показываем значок и больше не ходим.
      if (!_failed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _failed = true);
        });
      }
      return;
    }
    _refreshStarted = true;
    final id = widget.attachment.id;
    final c = scope.controller;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (id.isEmpty) {
        setState(() => _failed = true);
        return;
      }
      final fresh = await c.attachmentCache.refresh(
        id,
        c.api.attachment,
        failedUrl: url,
        preview: widget.preview,
      );
      if (!mounted) return;
      setState(() => _failed = fresh == null || _url(fresh) == url);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final cache = scope.controller.attachmentCache;
    final w = widget.width;
    final h = widget.height;
    Widget box(Widget child) => SizedBox(width: w, height: h, child: child);
    if (_failed) {
      return box(Center(
        child: Icon(Icons.broken_image_outlined,
            color: scope.colors.secondaryText),
      ));
    }
    final url = _url(cache.current(widget.attachment));
    return Image(
      image: cache.provider(url),
      width: w,
      height: h,
      fit: widget.fit,
      errorBuilder: (ctx, _, __) {
        _onError(scope, url);
        return box(const Center(
            child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2))));
      },
    );
  }
}

/// Миниатюры вложений сообщения и просмотр по нажатию.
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
        for (var i = 0; i < shown.length; i++)
          Semantics(
            button: true,
            label: texts.attachmentOpen,
            onTap: () => _view(context, shown, i),
            excludeSemantics: true,
            child: GestureDetector(
              key: ValueKey<String>('attachment:${shown[i].id}'),
              onTap: () => _view(context, shown, i),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: AttachmentImage(
                  attachment: shown[i],
                  width: 96,
                  height: 96,
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _view(BuildContext context, List<ChatAttachment> all, int index) {
    // Маршрут живёт выше ChatScope: передаём область явно.
    final scope = ChatScope.of(context);
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (ctx) => ChatScope(
        controller: scope.controller,
        config: scope.config,
        colors: scope.colors,
        child: PhotoViewerPage(attachments: all, initialIndex: index),
      ),
    ));
  }
}

/// Полноэкранный просмотр: масштаб жестом, листание фото сообщения.
class PhotoViewerPage extends StatefulWidget {
  const PhotoViewerPage(
      {super.key, required this.attachments, this.initialIndex = 0});

  final List<ChatAttachment> attachments;
  final int initialIndex;

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<PhotoViewerPage> {
  late final PageController _pages =
      PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;
  bool _zoomed = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final texts = ChatScope.of(context).config.texts;
    final total = widget.attachments.length;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: total > 1 ? Text(_pageLabel(texts, total)) : null,
        leading: IconButton(
          tooltip: texts.attachmentClose,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: PageView.builder(
        controller: _pages,
        physics: _zoomed
            ? const NeverScrollableScrollPhysics()
            : const PageScrollPhysics(),
        itemCount: total,
        onPageChanged: (i) => setState(() {
          _index = i;
          _zoomed = false;
        }),
        itemBuilder: (ctx, i) => _ZoomablePage(
          key: ValueKey<String>('viewer:${widget.attachments[i].id}'),
          attachment: widget.attachments[i],
          onZoomChanged: (z) {
            if (z != _zoomed) setState(() => _zoomed = z);
          },
        ),
      ),
    );
  }

  String _pageLabel(AquaChatTexts t, int total) => t.attachViewerPage
      .replaceAll('{n}', '${_index + 1}')
      .replaceAll('{total}', '$total');
}

class _ZoomablePage extends StatefulWidget {
  const _ZoomablePage(
      {super.key, required this.attachment, required this.onZoomChanged});
  final ChatAttachment attachment;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomablePage> createState() => _ZoomablePageState();
}

class _ZoomablePageState extends State<_ZoomablePage> {
  final TransformationController _t = TransformationController();

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  void _check() => widget.onZoomChanged(_t.value.getMaxScaleOnAxis() > 1.02);

  @override
  Widget build(BuildContext context) {
    return InteractiveViewer(
      transformationController: _t,
      minScale: 1,
      maxScale: 5,
      onInteractionEnd: (_) => _check(),
      child: Center(
        child: AttachmentImage(
          attachment: widget.attachment,
          preview: false,
          fit: BoxFit.contain,
        ),
      ),
    );
  }
}

/// Полоса выбранных фото над полем ввода: миниатюры, прогресс, удаление.
class PendingPhotosStrip extends StatelessWidget {
  const PendingPhotosStrip({super.key, required this.controller});
  final ChatController controller;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final c = scope.colors;
    final items = controller.pending;
    return SizedBox(
      height: 76,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (ctx, i) {
          final p = items[i];
          final uploading = p.state == PendingState.uploading;
          final failed = p.state == PendingState.failed;
          return SizedBox(
            key: ValueKey<String>('pending:${p.id}'),
            width: 64,
            height: 64,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        Image.memory(
                          p.preview,
                          fit: BoxFit.cover,
                          cacheWidth: 192,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => ColoredBox(
                            color: c.inputBackground,
                            child: Icon(Icons.image_outlined,
                                color: c.secondaryText),
                          ),
                        ),
                        if (uploading)
                          ColoredBox(
                            color: Colors.black38,
                            child: Center(
                              child: Semantics(
                                label: texts.attachUploading,
                                child: SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                    value: p.progress > 0 ? p.progress : null,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (failed)
                          ColoredBox(
                            color: Colors.black54,
                            child: Center(
                              child: IconButton(
                                tooltip: texts.attachRetry,
                                icon: Icon(Icons.refresh, color: c.error),
                                onPressed: () => controller.retryUpload(p.id),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  top: -8,
                  right: -8,
                  child: IconButton(
                    tooltip:
                        uploading ? texts.attachCancel : texts.attachRemove,
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    style: IconButton.styleFrom(
                      backgroundColor: c.background,
                      foregroundColor: c.assistantText,
                    ),
                    icon: const Icon(Icons.close),
                    onPressed: () => controller.removePending(p.id),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

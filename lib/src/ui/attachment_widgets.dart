import 'package:flutter/material.dart';

import '../core/chat_controller.dart';
import '../models.dart';
import 'feed_widgets.dart';
import 'texts.dart';

/// Картинка вложения. Если ссылка истекла и картинка не загрузилась, один раз
/// запрашивает свежие ссылки (`GET /attachments/{id}`) и повторяет загрузку.
/// Вложение без ссылки (пришёл только `id`) запрашивается сразу.
class AttachmentImage extends StatefulWidget {
  const AttachmentImage({
    super.key,
    required this.attachment,
    this.preview = true,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.previewAsPlaceholder = false,
  });

  final ChatAttachment attachment;

  /// `true` — миниатюра (`preview_url`), `false` — оригинал (`url`).
  final bool preview;
  final double? width;
  final double? height;
  final BoxFit fit;

  /// Ширина декодирования в пикселях: большое фото не разворачивается в
  /// память целиком.
  final int? cacheWidth;

  /// Пока грузится оригинал, показывать миниатюру (просмотр).
  final bool previewAsPlaceholder;

  @override
  State<AttachmentImage> createState() => _AttachmentImageState();
}

class _AttachmentImageState extends State<AttachmentImage> {
  bool _refreshStarted = false;
  bool _failed = false;
  bool _fetchStarted = false;

  String _url(ChatAttachment a) =>
      widget.preview ? (a.previewUrl ?? a.url) : a.url;

  @override
  void didUpdateWidget(AttachmentImage old) {
    super.didUpdateWidget(old);
    if (old.attachment.id != widget.attachment.id ||
        old.preview != widget.preview) {
      _refreshStarted = false;
      _failed = false;
      _fetchStarted = false;
    }
  }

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
    _refresh(scope, url);
  }

  /// Один запрос свежих ссылок; [failedUrl] — ссылка, которая не открылась
  /// (пустая, если ссылки не было вовсе).
  void _refresh(ChatScope scope, String failedUrl) {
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
        failedUrl: failedUrl,
        preview: widget.preview,
      );
      if (!mounted) return;
      final now = _url(c.attachmentCache.current(widget.attachment));
      setState(() => _failed = fresh == null ||
          _url(fresh) == failedUrl ||
          now.isEmpty ||
          now == failedUrl);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final cache = scope.controller.attachmentCache;
    final colors = scope.colors;
    final w = widget.width;
    final h = widget.height;
    Widget box(Widget child) => SizedBox(width: w, height: h, child: child);
    Widget loading() => box(ColoredBox(
          color: colors.inputBackground,
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: colors.accent),
            ),
          ),
        ));
    if (_failed) {
      return box(Center(
        child: Icon(Icons.broken_image_outlined, color: colors.secondaryText),
      ));
    }
    final cur = cache.current(widget.attachment);
    final url = _url(cur);
    if (url.isEmpty) {
      // Пришёл только `id`: ссылки берём сразу, без ожидания ошибки загрузки.
      if (!_fetchStarted) {
        _fetchStarted = true;
        _refresh(scope, '');
      }
      return loading();
    }
    final base = cache.provider(url);
    final image = ResizeImage.resizeIfNeeded(widget.cacheWidth, null, base);
    final previewUrl = cur.previewUrl;
    final placeholderUrl = (widget.previewAsPlaceholder &&
            previewUrl != null &&
            previewUrl.isNotEmpty &&
            previewUrl != url)
        ? previewUrl
        : null;
    return Image(
      image: image,
      width: w,
      height: h,
      fit: widget.fit,
      frameBuilder: (ctx, child, frame, sync) {
        if (sync || frame != null) return child;
        if (placeholderUrl != null) {
          return Image(
            image: ResizeImage.resizeIfNeeded(
                widget.cacheWidth, null, cache.provider(placeholderUrl)),
            width: w,
            height: h,
            fit: widget.fit,
            errorBuilder: (_, __, ___) => loading(),
          );
        }
        return box(ColoredBox(color: colors.inputBackground));
      },
      errorBuilder: (ctx, _, __) {
        _onError(scope, url);
        return loading();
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
    final px = (96 * MediaQuery.devicePixelRatioOf(context)).round();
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
                  cacheWidth: px,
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
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final colors = scope.colors;
    final total = widget.attachments.length;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.background,
        foregroundColor: colors.assistantText,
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
    // Декодируем не больше ширины экрана в пикселях, а не весь оригинал.
    final px = (MediaQuery.sizeOf(context).width *
            MediaQuery.devicePixelRatioOf(context))
        .round();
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
          cacheWidth: px,
          previewAsPlaceholder: true,
        ),
      ),
    );
  }
}

/// Полоса выбранных фото над полем ввода: миниатюры, прогресс, удаление.
class PendingPhotosStrip extends StatelessWidget {
  const PendingPhotosStrip({super.key, required this.controller});
  final ChatController controller;

  static const double tile = 72;

  /// Запас справа и сверху: область крестика (48 × 48) центрируется на углу
  /// миниатюры и целиком остаётся в границах элемента полосы.
  static const double _gutter = 24;

  @override
  Widget build(BuildContext context) {
    final scope = ChatScope.of(context);
    final texts = scope.config.texts;
    final c = scope.colors;
    final items = controller.pending;
    final px = (tile * MediaQuery.devicePixelRatioOf(context)).round();
    return SizedBox(
      height: tile + _gutter + 12,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 0),
        itemBuilder: (ctx, i) {
          final p = items[i];
          final uploading = p.state == PendingState.uploading;
          final failed = p.state == PendingState.failed;
          return SizedBox(
            key: ValueKey<String>('pending:${p.id}'),
            width: tile + _gutter,
            height: tile + _gutter,
            child: Stack(
              children: <Widget>[
                Positioned(
                  left: 0,
                  bottom: 0,
                  width: tile,
                  height: tile,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        Image.memory(
                          p.preview,
                          fit: BoxFit.cover,
                          cacheWidth: px,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => ColoredBox(
                            color: c.inputBackground,
                            child: Icon(Icons.image_outlined,
                                color: c.secondaryText),
                          ),
                        ),
                        if (uploading)
                          ColoredBox(
                            color: c.background.withAlpha(150),
                            child: Center(
                              child: Semantics(
                                label: texts.attachUploading,
                                // Прогресс перерисовывает только эту
                                // миниатюру, не весь экран.
                                child: ValueListenableBuilder<double>(
                                  valueListenable: p.progressNotifier,
                                  builder: (_, v, __) => SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 3,
                                      value: v > 0 ? v : null,
                                      color: c.accent,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (failed)
                          ColoredBox(color: c.background.withAlpha(190)),
                      ],
                    ),
                  ),
                ),
                // «Повторить» — отдельная кнопка 48 × 48 в левом нижнем углу
                // миниатюры: не пересекается с областью крестика.
                if (failed)
                  Positioned(
                    left: 0,
                    bottom: 0,
                    width: 48,
                    height: 48,
                    child: IconButton(
                      tooltip: texts.attachRetry,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints.tightFor(width: 48, height: 48),
                      icon: Icon(Icons.refresh, color: c.error),
                      onPressed: () => controller.retryUpload(p.id),
                    ),
                  ),
                // Крестик: область 48 × 48 у правого верхнего угла элемента,
                // значок лежит на углу миниатюры.
                Positioned(
                  top: 0,
                  right: 0,
                  width: 48,
                  height: 48,
                  child: IconButton(
                    tooltip:
                        uploading ? texts.attachCancel : texts.attachRemove,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints.tightFor(width: 48, height: 48),
                    icon: DecoratedBox(
                      decoration: BoxDecoration(
                        color: c.background,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.divider),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child:
                            Icon(Icons.close, size: 14, color: c.assistantText),
                      ),
                    ),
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

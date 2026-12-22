import 'dart:async';

import 'package:flutter/painting.dart';

import '../models.dart';

/// Кэш изображений вложений только в памяти. Очищается при `logout()`.
///
/// Хранит свежие подписанные ссылки, полученные после истечения старых, и
/// следит за тем, чтобы за свежей ссылкой на одно вложение уходил один запрос.
class AttachmentCache {
  AttachmentCache({this.imageLoader});

  /// Подмена загрузчика картинок (тесты). По умолчанию `NetworkImage`.
  final ImageProvider Function(String url)? imageLoader;

  final Map<String, ChatAttachment> _fresh = <String, ChatAttachment>{};
  final Map<String, Future<ChatAttachment?>> _inflight =
      <String, Future<ChatAttachment?>>{};
  final Map<String, ImageProvider> _providers = <String, ImageProvider>{};
  int _generation = 0;

  int get freshCount => _fresh.length;
  int get imageCount => _providers.length;

  ImageProvider provider(String url) {
    return _providers.putIfAbsent(
        url, () => imageLoader != null ? imageLoader!(url) : NetworkImage(url));
  }

  /// Актуальное вложение: свежее, если ссылки уже обновлялись и не истекли.
  ChatAttachment current(ChatAttachment a) {
    final f = _fresh[a.id];
    if (f == null) return a;
    final exp = f.expiresAt;
    if (exp != null && exp.isBefore(DateTime.now())) {
      _fresh.remove(a.id);
      return a;
    }
    return f;
  }

  /// Один запрос свежих ссылок. [failedUrl] — ссылка, которая не загрузилась:
  /// если в кэше уже лежит другая, запрос не нужен. Параллельные вызовы
  /// по одному вложению делят один запрос.
  Future<ChatAttachment?> refresh(
    String id,
    Future<ChatAttachment> Function(String id) fetch, {
    String? failedUrl,
    bool preview = false,
  }) {
    final cached = _fresh[id];
    if (cached != null) {
      final u = preview ? (cached.previewUrl ?? cached.url) : cached.url;
      if (u != failedUrl) return Future<ChatAttachment?>.value(cached);
    }
    final running = _inflight[id];
    if (running != null) return running;
    final gen = _generation;
    // Запись в `_inflight` ставится до запуска: синхронный сбой `fetch` не
    // оставит запись, которую некому убрать.
    final done = Completer<ChatAttachment?>();
    final future = done.future;
    _inflight[id] = future;

    Future<void> run() async {
      try {
        final a = await fetch(id);
        if (gen == _generation) _fresh[id] = a;
        done.complete(a);
      } catch (_) {
        done.complete(null);
      } finally {
        // Только своя запись: после `clear()` там может лежать уже новая.
        _inflight.removeWhere((k, v) => k == id && identical(v, future));
      }
    }

    unawaited(run());
    return future;
  }

  /// Забыть всё: свежие ссылки и картинки в кэше изображений Flutter.
  void clear() {
    _generation++;
    _fresh.clear();
    _inflight.clear();
    for (final p in _providers.values) {
      try {
        PaintingBinding.instance.imageCache.evict(p);
      } catch (_) {
        // Движок не инициализирован: нечего чистить.
      }
    }
    _providers.clear();
  }
}

import 'dart:async';
import 'dart:typed_data';

import '../models.dart';

/// Откуда взять фото.
enum PhotoSourceKind { camera, gallery }

/// Пользователь отказал в доступе к камере или фото.
class PhotoPermissionDenied implements Exception {
  const PhotoPermissionDenied();

  @override
  String toString() => 'PhotoPermissionDenied';
}

/// Выбранный файл. Содержимое читается лениво: сначала заголовок для проверки
/// типа, целиком — только если проверка пройдена.
class PickedPhoto {
  PickedPhoto({
    required this.name,
    required this.length,
    required this.header,
    required this.readAll,
  });

  /// Файл из памяти (тесты, свои источники).
  factory PickedPhoto.memory(String name, Uint8List bytes) => PickedPhoto(
        name: name,
        length: bytes.length,
        header: () async => Uint8List.sublistView(
            bytes, 0, bytes.length < 16 ? bytes.length : 16),
        readAll: () async => bytes,
      );

  /// Имя файла на устройстве. На сервер не уходит.
  final String name;
  final int length;

  /// Первые байты файла (до 16) для проверки сигнатуры.
  final Future<Uint8List> Function() header;
  final Future<Uint8List> Function() readAll;
}

/// Источник фото. Пакет использует `image_picker`; в тестах подставляется
/// фейк, плагин не нужен.
abstract class PhotoPicker {
  /// Выбор фото. Для камеры список из одного файла; отмена — пустой список.
  /// [limit] — сколько файлов ещё можно добавить. Отказ в доступе —
  /// [PhotoPermissionDenied].
  Future<List<PickedPhoto>> pick(PhotoSourceKind kind, {required int limit});
}

/// Причина, по которой фото или текст не приняты, не загружены или не ушли.
enum AttachIssue {
  tooLarge,
  badType,
  invalid,
  empty,
  limit,
  permissionDenied,
  pickFailed,
  rateLimited,
  network,
  notAvailable,

  /// Сервер временно не принимает фото (хранилище недоступно, 503).
  unavailable,
  failed,

  /// Фото потеряны (сменился клиент или сервер отклонил вложение): прикрепить
  /// заново.
  lost,

  /// Текст длиннее предела.
  textTooLong,

  /// Сменился клиент: неотправленные сообщения прежнего удалены.
  discarded,
}

/// Тип по первым байтам файла, как проверяет сервер: JPEG `FFD8FF`,
/// PNG `89504E47`, HEIC — `ftyp` с брендом heic, heix, mif1 или msf1.
/// `null` — не распознан.
String? sniffImageType(List<int> h) {
  bool at(int i, List<int> sig) {
    if (h.length < i + sig.length) return false;
    for (var k = 0; k < sig.length; k++) {
      if (h[i + k] != sig[k]) return false;
    }
    return true;
  }

  if (at(0, const <int>[0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (at(0, const <int>[0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (at(4, const <int>[0x66, 0x74, 0x79, 0x70]) && h.length >= 12) {
    final brand = String.fromCharCodes(h.sublist(8, 12));
    if (brand == 'heic' ||
        brand == 'heix' ||
        brand == 'mif1' ||
        brand == 'msf1') {
      return 'image/heic';
    }
  }
  return null;
}

/// Результат проверки до загрузки.
class PhotoCheck {
  const PhotoCheck.ok(String this.mime) : issue = null;
  const PhotoCheck.fail(AttachIssue this.issue) : mime = null;

  final String? mime;
  final AttachIssue? issue;
  bool get ok => issue == null;
}

/// Проверка файла до загрузки: размер, затем тип по сигнатуре.
Future<PhotoCheck> checkPhoto(PickedPhoto p, ChatLimits limits) async {
  if (p.length <= 0) return const PhotoCheck.fail(AttachIssue.empty);
  if (p.length > limits.attachmentMaxBytes) {
    return const PhotoCheck.fail(AttachIssue.tooLarge);
  }
  final Uint8List head;
  try {
    head = await p.header();
  } catch (_) {
    return const PhotoCheck.fail(AttachIssue.invalid);
  }
  final mime = sniffImageType(head);
  if (mime == null || !limits.attachmentTypes.contains(mime)) {
    return const PhotoCheck.fail(AttachIssue.badType);
  }
  return PhotoCheck.ok(mime);
}

/// Отмена загрузки.
class UploadCancelToken {
  final Completer<void> _c = Completer<void>();
  bool get isCancelled => _c.isCompleted;
  Future<void> get whenCancelled => _c.future;

  void cancel() {
    if (!_c.isCompleted) _c.complete();
  }
}

/// Загрузка отменена пользователем.
class UploadCancelled implements Exception {
  const UploadCancelled();

  @override
  String toString() => 'UploadCancelled';
}

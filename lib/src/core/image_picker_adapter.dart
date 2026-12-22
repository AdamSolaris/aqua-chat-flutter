import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import 'photos.dart';

/// Выбор фото через официальный плагин `image_picker`.
class ImagePickerPhotoPicker implements PhotoPicker {
  ImagePickerPhotoPicker({
    ImagePicker? picker,
    this.maxDimension = 2560,
    this.quality = 85,
  }) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  /// Длинная сторона после сжатия, пикселей. Снимок с современного телефона
  /// иначе легко не укладывается в 10 МБ.
  final double maxDimension;
  final int quality;

  @override
  Future<List<PickedPhoto>> pick(PhotoSourceKind kind,
      {required int limit}) async {
    try {
      if (kind == PhotoSourceKind.camera) {
        final f = await _picker.pickImage(
          source: ImageSource.camera,
          maxWidth: maxDimension,
          maxHeight: maxDimension,
          imageQuality: quality,
        );
        return f == null ? <PickedPhoto>[] : <PickedPhoto>[await _wrap(f)];
      }
      final files = await _picker.pickMultiImage(
        maxWidth: maxDimension,
        maxHeight: maxDimension,
        imageQuality: quality,
        limit: limit < 2 ? 2 : limit,
      );
      final out = <PickedPhoto>[];
      for (final f in files) {
        out.add(await _wrap(f));
      }
      return out;
    } on PlatformException catch (e) {
      if (e.code == 'camera_access_denied' || e.code == 'photo_access_denied') {
        throw const PhotoPermissionDenied();
      }
      rethrow;
    }
  }

  Future<PickedPhoto> _wrap(XFile f) async {
    return PickedPhoto(
      name: f.name,
      length: await f.length(),
      header: () async {
        final b = BytesBuilder(copy: false);
        await for (final chunk in f.openRead(0, 16)) {
          b.add(chunk);
        }
        return b.takeBytes();
      },
      readAll: f.readAsBytes,
    );
  }
}

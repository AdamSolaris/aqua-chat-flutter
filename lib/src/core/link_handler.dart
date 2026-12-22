import 'package:url_launcher/url_launcher.dart';

import '../public_types.dart';
import 'basics.dart';

typedef UriLauncher = Future<bool> Function(Uri uri);

Future<bool> _defaultLauncher(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

final RegExp _phoneRe = RegExp(r'^\+?[0-9]{5,16}$');

/// Допустимы только `https:` и `tel:`.
bool isAllowedUrl(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null) return false;
  if (u.scheme == 'https') return u.host.isNotEmpty;
  if (u.scheme == 'tel') return _phoneRe.hasMatch(u.path);
  return false;
}

/// Переходы: `deeplink` — только приложению; `phone` и `url` — приложению,
/// иначе система (`tel:` и `https:`).
class LinkHandler {
  LinkHandler({this.onLink, UriLauncher? launcher, AquaLog? log})
      : _launcher = launcher ?? _defaultLauncher,
        _log = log ?? AquaLog();

  final AquaChatLinkHandler? onLink;
  final UriLauncher _launcher;
  final AquaLog _log;

  bool get canDeeplink => onLink != null;

  Future<void> handle(AquaChatLink link) async {
    try {
      final h = onLink;
      if (h != null && h(link) == true) return;
      switch (link.type) {
        case 'phone':
          final number = link.target.replaceAll(RegExp(r'[\s\-()]'), '');
          if (_phoneRe.hasMatch(number))
            await _launcher(Uri(scheme: 'tel', path: number));
          break;
        case 'url':
          if (link.target.startsWith('https://') && isAllowedUrl(link.target)) {
            await _launcher(Uri.parse(link.target));
          }
          break;
        default:
          _log.d('deeplink "${link.target}" not handled by app');
      }
    } catch (e) {
      _log.d('link failed: ${e.runtimeType}');
    }
  }

  /// Ссылка из текста сообщения: только `https:` и `tel:`.
  Future<void> openTextLink(String url) async {
    if (!isAllowedUrl(url)) return;
    try {
      await _launcher(Uri.parse(url.trim()));
    } catch (e) {
      _log.d('link failed: ${e.runtimeType}');
    }
  }
}

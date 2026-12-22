/// Переход, который пакет передаёт приложению (`onLink`).
class AquaChatLink {
  const AquaChatLink({
    required this.type,
    required this.target,
    this.params = const <String, String>{},
  });

  /// `deeplink` | `phone` | `url`.
  final String type;

  /// Код экрана (`order`, `login`, `app_update`), номер E.164 или https-адрес.
  final String target;
  final Map<String, String> params;

  @override
  String toString() => 'AquaChatLink($type, $target, $params)';
}

/// Событие аналитики. В параметрах нет текстов, токенов и идентификатора клиента.
class AquaChatEvent {
  const AquaChatEvent(this.name, [this.params = const <String, String>{}]);

  /// `chat_opened` | `message_sent` | `handed_to_specialist`.
  final String name;
  final Map<String, String> params;

  @override
  String toString() => 'AquaChatEvent($name, $params)';
}

/// Тип push-токена.
enum AquaPushTokenType { fcm, apns }

/// Обработчик переходов. Вернуть `true`, если приложение обработало переход.
typedef AquaChatLinkHandler = bool Function(AquaChatLink link);

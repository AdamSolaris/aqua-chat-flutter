/// Чат с ассистентом Aqua Delivery для мобильных приложений.
///
/// Подключение и шаги интеграции: doc/INTEGRATION.md.
library aqua_chat;

export 'src/aqua_chat_base.dart' show AquaChat, AquaChatView;
export 'src/core/basics.dart'
    show AquaChatApiException, AquaChatStorage, InMemoryAquaChatStorage;
export 'src/core/photos.dart'
    show PhotoPicker, PhotoPermissionDenied, PhotoSourceKind, PickedPhoto;
export 'src/public_types.dart'
    show AquaChatEvent, AquaChatLink, AquaChatLinkHandler, AquaPushTokenType;
export 'src/ui/texts.dart' show AquaChatTexts;
export 'src/ui/theme.dart' show AquaChatColors, AquaChatIcons, AquaChatTheme;

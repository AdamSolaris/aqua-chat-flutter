# aqua_chat

Flutter-пакет чата с ассистентом Aqua Delivery для iOS и Android.
Версия `0.2.0-dev.1` — предварительная: пакет ещё не собирался на устройствах.

```dart
await AquaChat.startUp(
  channelKey: 'ключ канала',
  serverUrl: Uri.parse('https://…'),
  appVersion: '2.14.0+512',
  tokenProvider: () async => await api.getChatToken(), // null — гость
  onLink: (link) => router.handle(link),
);
AquaChat.open(context);
```

Возможности: лента с карточками и кнопками, фото (камера и галерея, до 5 в
сообщении, у гостя до 2, проверка типа и размера, прогресс и отмена загрузки,
полноэкранный просмотр), гостевой режим, реальное время.

Зависимости: `http`, `url_launcher`, `image_picker`. Для фото нужны тексты
разрешений в `Info.plist` (см. инструкцию). Токен чата хранится только в памяти.

Полная инструкция для мобильной команды: [doc/INTEGRATION.md](doc/INTEGRATION.md).
Пример-приложение с песочницей: [example/](example/).

Пока не работает: регистрация push-устройства.
Лицензия: проприетарная, см. LICENSE.

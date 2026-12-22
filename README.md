# aqua_chat

Flutter-пакет чата с ассистентом Aqua Delivery для iOS и Android.
Версия `0.1.0-dev.1` — предварительная: пакет ещё не собирался на устройствах.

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

Зависимости: только `http` и `url_launcher`. Токен чата хранится только в памяти.

Полная инструкция для мобильной команды: [doc/INTEGRATION.md](doc/INTEGRATION.md).
Пример-приложение с песочницей: [example/](example/).

В 0.1 не работают: загрузка фото и регистрация push-устройства (с версии 0.2).
Лицензия: проприетарная, см. LICENSE.

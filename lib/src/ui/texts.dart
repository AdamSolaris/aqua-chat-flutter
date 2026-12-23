import '../core/photos.dart';

/// Все тексты экрана. По умолчанию русские.
class AquaChatTexts {
  const AquaChatTexts({
    this.title = 'Поддержка',
    this.subtitle,
    this.inputHint = 'Напишите сообщение',
    this.typing = 'Печатает…',
    this.specialist = 'Специалист',
    this.assistant = 'Ассистент',
    this.send = 'Отправить',
    this.back = 'Назад',
    this.retry = 'Повторить',
    this.sending = 'Отправляется…',
    this.sendFailed = 'Не отправлено',
    this.newMessages = 'Новые сообщения',
    this.emptyGreeting = 'Здравствуйте! Чем могу помочь?',
    this.handoffWaiting = 'Вопрос у специалиста. Ответим здесь, в чате.',
    this.handoffAfterHours = 'Специалисты сейчас не на связи. Начнём в {time}.',
    this.unavailableTitle = 'Чат временно недоступен',
    this.unavailableBody = 'Попробуем подключиться снова автоматически.',
    this.supportContacts = '',
    this.updateTitle = 'Обновите приложение',
    this.updateBody = 'Эта версия приложения больше не поддерживает чат.',
    this.updateButton = 'Обновить',
    this.cardInactive = 'Недоступно',
    this.attachmentOpen = 'Открыть изображение',
    this.attachmentClose = 'Закрыть',
    this.today = 'Сегодня',
    this.yesterday = 'Вчера',
    this.attachPhoto = 'Прикрепить фото',
    this.attachCamera = 'Камера',
    this.attachGallery = 'Галерея',
    this.attachRemove = 'Убрать фото',
    this.attachCancel = 'Отменить загрузку',
    this.attachRetry = 'Повторить загрузку',
    this.attachUploading = 'Загрузка фото',
    this.attachViewerPage = 'Фото {n} из {total}',
    this.attachTooLarge = 'Фото больше {mb} МБ. Выберите файл поменьше.',
    this.attachBadType = 'Подходят только фото JPEG, PNG и HEIC.',
    this.attachInvalid = 'Не удалось обработать файл: он повреждён или не '
        'является фото.',
    this.attachEmpty = 'Файл пустой. Выберите другое фото.',
    this.attachLimit = 'В одном сообщении не больше {count} фото.',
    this.attachPermissionDenied = 'Нет доступа к камере или фото. Разрешите '
        'доступ в настройках телефона.',
    this.attachPickFailed = 'Не удалось получить фото. Попробуйте ещё раз.',
    this.attachRateLimited = 'Слишком много загрузок. Попробуйте позже.',
    this.attachNetwork = 'Нет связи. Фото не загружено, повторите позже.',
    this.attachNotAvailable = 'Отправка фото пока недоступна.',
    this.attachFailed = 'Не удалось загрузить фото.',
    this.attachUnavailable =
        'Отправка фото временно недоступна. Попробуйте позже.',
    this.attachLost = 'Фото не отправлено. Прикрепите его заново.',
    this.textTooLong = 'Сообщение длиннее {count} символов. Сократите текст.',
    this.loading = 'Загрузка чата',
    this.outgoingDiscarded =
        'Неотправленные сообщения удалены: вы сменили аккаунт.',
  });

  final String title;

  /// Строка под заголовком («Всегда на связи!»); `null` — только заголовок.
  final String? subtitle;
  final String inputHint;
  final String typing;
  final String specialist;
  final String assistant;
  final String send;
  final String back;
  final String retry;
  final String sending;
  final String sendFailed;
  final String newMessages;
  final String emptyGreeting;
  final String handoffWaiting;

  /// В тексте `{time}` заменяется на время начала смены.
  final String handoffAfterHours;
  final String unavailableTitle;
  final String unavailableBody;

  /// Контакты поддержки для состояния «недоступен» (телефон, почта).
  final String supportContacts;
  final String updateTitle;
  final String updateBody;
  final String updateButton;
  final String cardInactive;
  final String attachmentOpen;
  final String attachmentClose;
  final String today;
  final String yesterday;

  // Фото.
  final String attachPhoto;
  final String attachCamera;
  final String attachGallery;
  final String attachRemove;
  final String attachCancel;
  final String attachRetry;
  final String attachUploading;

  /// В тексте `{n}` и `{total}` заменяются на номер и число фото.
  final String attachViewerPage;

  /// В тексте `{mb}` заменяется на предел размера в мегабайтах.
  final String attachTooLarge;
  final String attachBadType;
  final String attachInvalid;
  final String attachEmpty;

  /// В тексте `{count}` заменяется на предел числа фото.
  final String attachLimit;
  final String attachPermissionDenied;
  final String attachPickFailed;
  final String attachRateLimited;
  final String attachNetwork;
  final String attachNotAvailable;
  final String attachFailed;
  final String attachUnavailable;
  final String attachLost;

  /// В тексте `{count}` заменяется на предел длины сообщения.
  final String textTooLong;

  /// Показывается, когда при смене клиента удалены неотправленные сообщения.
  final String outgoingDiscarded;

  /// Подпись состояния «открываем чат» для чтеца экрана.
  final String loading;

  /// Сообщение об отказе в приёме фото.
  String attachIssueText(AttachIssue issue,
      {int maxBytes = 10485760, int maxCount = 5, int maxText = 4000}) {
    switch (issue) {
      case AttachIssue.tooLarge:
        return attachTooLarge.replaceAll('{mb}', '${maxBytes ~/ 1048576}');
      case AttachIssue.badType:
        return attachBadType;
      case AttachIssue.invalid:
        return attachInvalid;
      case AttachIssue.empty:
        return attachEmpty;
      case AttachIssue.limit:
        return attachLimit.replaceAll('{count}', '$maxCount');
      case AttachIssue.permissionDenied:
        return attachPermissionDenied;
      case AttachIssue.pickFailed:
        return attachPickFailed;
      case AttachIssue.rateLimited:
        return attachRateLimited;
      case AttachIssue.network:
        return attachNetwork;
      case AttachIssue.notAvailable:
        return attachNotAvailable;
      case AttachIssue.unavailable:
        return attachUnavailable;
      case AttachIssue.failed:
        return attachFailed;
      case AttachIssue.lost:
        return attachLost;
      case AttachIssue.textTooLong:
        return textTooLong.replaceAll('{count}', '$maxText');
      case AttachIssue.discarded:
        return outgoingDiscarded;
    }
  }
}

/// Все тексты экрана. По умолчанию русские.
class AquaChatTexts {
  const AquaChatTexts({
    this.title = 'Поддержка',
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
  });

  final String title;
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
}

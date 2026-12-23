import 'package:aqua_chat/aqua_chat.dart';
import 'package:flutter/material.dart';

/// Пример внешнего вида «простой чат поддержки в один экран»: тёмная шапка с
/// логотипом, заголовком и подзаголовком, серые пузыри, поле-«пилюля» с
/// кнопкой отправки внутри и скрепкой слева. Цвета и тексты — подставьте свои.
const AquaChatColors supportDark = AquaChatColors(
  background: Color(0xFF1F1F1F),
  header: Color(0xFF252C37),
  headerText: Color(0xFFFFFFFF),
  headerSubtitle: Color(0xFFB0B6BF),
  clientBubble: Color(0xFF2F9E44),
  clientText: Color(0xFFFFFFFF),
  assistantBubble: Color(0xFF333333),
  assistantText: Color(0xFFF2F2F2),
  specialistBubble: Color(0xFF333333),
  specialistText: Color(0xFFF2F2F2),
  accent: Color(0xFF3FB950),
  onAccent: Color(0xFFFFFFFF),
  secondaryText: Color(0xFF8E8E93),
  divider: Color(0xFF2C2C2C),
  inputBackground: Color(0xFF2C2C2C),
  cardBackground: Color(0xFF2C2C2C),
  cardBorder: Color(0xFF3A3A3A),
  infoBanner: Color(0xFF2A2F36),
  successBanner: Color(0xFF1E3A2A),
  warningBanner: Color(0xFF4A3A14),
  bannerText: Color(0xFFE6E8EB),
  error: Color(0xFFEF9A9A),
);

const AquaChatColors supportLight = AquaChatColors(
  background: Color(0xFFF4F5F7),
  header: Color(0xFFFFFFFF),
  headerText: Color(0xFF1B1F24),
  headerSubtitle: Color(0xFF6A737D),
  clientBubble: Color(0xFF2F9E44),
  clientText: Color(0xFFFFFFFF),
  assistantBubble: Color(0xFFFFFFFF),
  assistantText: Color(0xFF1B1F24),
  specialistBubble: Color(0xFFFFFFFF),
  specialistText: Color(0xFF1B1F24),
  accent: Color(0xFF2F9E44),
  onAccent: Color(0xFFFFFFFF),
  secondaryText: Color(0xFF6A737D),
  divider: Color(0xFFE1E4E8),
  inputBackground: Color(0xFFFFFFFF),
  cardBackground: Color(0xFFFFFFFF),
  cardBorder: Color(0xFFD0D7DE),
  infoBanner: Color(0xFFE8F0FE),
  successBanner: Color(0xFFE3F4E8),
  warningBanner: Color(0xFFFFF3D6),
  bannerText: Color(0xFF1B1F24),
  error: Color(0xFFC62828),
);

const AquaChatTheme supportTheme = AquaChatTheme(
  light: supportLight,
  dark: supportDark,
  bubbleRadius: 16,
  inputRadius: 24,
  icons: AquaChatIcons(
    send: Icons.send,
    attach: Icons.attach_file,
    back: Icons.arrow_back_ios_new,
  ),
  // headerAvatar: AssetImage('assets/logo.png'), // ваш логотип
);

const AquaChatTexts supportTexts = AquaChatTexts(
  title: 'Чат с поддержкой',
  subtitle: 'Всегда на связи!',
  inputHint: 'Введите сообщение...',
  emptyGreeting: 'С мобильным приложением что-то пошло не так или просто '
      'что-то непонятно? Пишите, мы поможем!',
);

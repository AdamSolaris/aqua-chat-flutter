import 'package:flutter/material.dart';

/// Цвета одной темы (светлой или тёмной).
class AquaChatColors {
  const AquaChatColors({
    required this.background,
    required this.clientBubble,
    required this.clientText,
    required this.assistantBubble,
    required this.assistantText,
    required this.specialistBubble,
    required this.specialistText,
    required this.accent,
    required this.onAccent,
    required this.secondaryText,
    required this.divider,
    required this.inputBackground,
    required this.cardBackground,
    required this.cardBorder,
    required this.infoBanner,
    required this.successBanner,
    required this.warningBanner,
    required this.bannerText,
    required this.error,
    this.header,
    this.headerText,
    this.headerSubtitle,
  });

  final Color background;
  final Color clientBubble;
  final Color clientText;
  final Color assistantBubble;
  final Color assistantText;
  final Color specialistBubble;
  final Color specialistText;
  final Color accent;
  final Color onAccent;
  final Color secondaryText;
  final Color divider;
  final Color inputBackground;
  final Color cardBackground;
  final Color cardBorder;
  final Color infoBanner;
  final Color successBanner;
  final Color warningBanner;
  final Color bannerText;
  final Color error;

  /// Фон шапки экрана; не задан — как фон ленты ([background]).
  final Color? header;

  /// Заголовок и кнопка «Назад» в шапке; не задан — [assistantText].
  final Color? headerText;

  /// Подзаголовок в шапке; не задан — [secondaryText].
  final Color? headerSubtitle;

  static const AquaChatColors light = AquaChatColors(
    background: Color(0xFFF5F6F8),
    clientBubble: Color(0xFF2F6FED),
    clientText: Color(0xFFFFFFFF),
    assistantBubble: Color(0xFFFFFFFF),
    assistantText: Color(0xFF1B1F24),
    specialistBubble: Color(0xFFE6F2EC),
    specialistText: Color(0xFF1B1F24),
    accent: Color(0xFF2F6FED),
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

  static const AquaChatColors dark = AquaChatColors(
    background: Color(0xFF121417),
    clientBubble: Color(0xFF3D7BFF),
    clientText: Color(0xFFFFFFFF),
    assistantBubble: Color(0xFF1F242A),
    assistantText: Color(0xFFE6E8EB),
    specialistBubble: Color(0xFF1F3A2E),
    specialistText: Color(0xFFE6E8EB),
    accent: Color(0xFF6B9BFF),
    onAccent: Color(0xFF0B0D10),
    secondaryText: Color(0xFF9BA3AD),
    divider: Color(0xFF2B3138),
    inputBackground: Color(0xFF1F242A),
    cardBackground: Color(0xFF1F242A),
    cardBorder: Color(0xFF39414A),
    infoBanner: Color(0xFF1C2A44),
    successBanner: Color(0xFF1E3A2A),
    warningBanner: Color(0xFF4A3A14),
    bannerText: Color(0xFFE6E8EB),
    error: Color(0xFFEF9A9A),
  );
}

/// Иконки экрана.
class AquaChatIcons {
  const AquaChatIcons({
    this.send = Icons.send,
    this.attach = Icons.attach_file,
    this.assistant = Icons.smart_toy_outlined,
    this.specialist = Icons.support_agent,
    this.back = Icons.arrow_back,
  });

  final IconData send;
  final IconData attach;
  final IconData assistant;
  final IconData specialist;
  final IconData back;
}

/// Внешний вид экрана: цвета, шрифт, скругления, иконки. По умолчанию
/// нейтральный, без бренда.
class AquaChatTheme {
  const AquaChatTheme({
    this.themeMode = ThemeMode.system,
    this.light = AquaChatColors.light,
    this.dark = AquaChatColors.dark,
    this.textStyle = const TextStyle(fontSize: 15, height: 1.3),
    this.smallTextStyle = const TextStyle(fontSize: 12),
    this.bubbleRadius = 16,
    this.cardRadius = 12,
    this.buttonRadius = 20,
    this.inputRadius = 22,
    this.icons = const AquaChatIcons(),
    this.headerAvatar,
  });

  final ThemeMode themeMode;
  final AquaChatColors light;
  final AquaChatColors dark;

  /// Основной шрифт (семейство, размер, начертание задаются здесь).
  final TextStyle textStyle;
  final TextStyle smallTextStyle;
  final double bubbleRadius;
  final double cardRadius;
  final double buttonRadius;
  final double inputRadius;
  final AquaChatIcons icons;

  /// Круглая картинка слева от заголовка (логотип); `null` — без картинки.
  /// Например `AssetImage('assets/logo.png')`.
  final ImageProvider? headerAvatar;

  AquaChatColors colorsFor(Brightness systemBrightness) {
    switch (themeMode) {
      case ThemeMode.light:
        return light;
      case ThemeMode.dark:
        return dark;
      case ThemeMode.system:
        return systemBrightness == Brightness.dark ? dark : light;
    }
  }
}

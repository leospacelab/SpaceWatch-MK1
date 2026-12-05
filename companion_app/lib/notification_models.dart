import 'dart:convert';

/// Configurazione delle notifiche per una specifica app
class AppNotificationConfig {
  final String packageName;
  final String appName;
  final bool enabled;
  final String hexColor; // es. "#25D366" (WhatsApp green)
  final int ledPattern; // 1: Flash Veloce, 2: Heartbeat, 3: Respiro
  final int durationSec; // 0: Finchè non premo OK, oppure 10, 20, 30
  final bool useCustomText;
  final String customText; // es. "Nuovo Messaggio", "Chiamata in arrivo"

  const AppNotificationConfig({
    required this.packageName,
    required this.appName,
    this.enabled = true,
    this.hexColor = '#00B4D8', // azzurro default moderno
    this.ledPattern = 1, // NOTIF_PAT_FAST
    this.durationSec = 10, // default 10s
    this.useCustomText = false,
    this.customText = '',
  });

  AppNotificationConfig copyWith({
    String? packageName,
    String? appName,
    bool? enabled,
    String? hexColor,
    int? ledPattern,
    int? durationSec,
    bool? useCustomText,
    String? customText,
  }) {
    return AppNotificationConfig(
      packageName: packageName ?? this.packageName,
      appName: appName ?? this.appName,
      enabled: enabled ?? this.enabled,
      hexColor: hexColor ?? this.hexColor,
      ledPattern: ledPattern ?? this.ledPattern,
      durationSec: durationSec ?? this.durationSec,
      useCustomText: useCustomText ?? this.useCustomText,
      customText: customText ?? this.customText,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'packageName': packageName,
      'appName': appName,
      'enabled': enabled,
      'hexColor': hexColor,
      'ledPattern': ledPattern,
      'durationSec': durationSec,
      'useCustomText': useCustomText,
      'customText': customText,
    };
  }

  factory AppNotificationConfig.fromMap(Map<String, dynamic> map) {
    return AppNotificationConfig(
      packageName: map['packageName'] as String? ?? '',
      appName: map['appName'] as String? ?? '',
      enabled: map['enabled'] as bool? ?? true,
      hexColor: map['hexColor'] as String? ?? '#00B4D8',
      ledPattern: (map['ledPattern'] as num?)?.toInt() ?? 1,
      durationSec: (map['durationSec'] as num?)?.toInt() ?? 10,
      useCustomText: map['useCustomText'] as bool? ?? false,
      customText: map['customText'] as String? ?? '',
    );
  }

  String toJson() => jsonEncode(toMap());

  factory AppNotificationConfig.fromJson(String source) =>
      AppNotificationConfig.fromMap(jsonDecode(source) as Map<String, dynamic>);

  /// Preset popolari pre-configurati con icone/colori ufficiali
  static AppNotificationConfig defaultFor(String packageName, String appName) {
    String color = '#00B4D8';
    int pattern = 1;
    int duration = 10;
    String custom = '';

    final lower = packageName.toLowerCase();
    if (lower.contains('whatsapp')) {
      color = '#25D366'; // WhatsApp Green
      pattern = 2; // Heartbeat
    } else if (lower.contains('telegram')) {
      color = '#229ED9'; // Telegram Blue
      pattern = 1;
    } else if (lower.contains('dialer') || lower.contains('phone') || lower.contains('call')) {
      color = '#E63946'; // Red Alert
      pattern = 1; // Flash fast
      duration = 0; // Fino a OK
      custom = 'Chiamata in arrivo';
    } else if (lower.contains('gmail') || lower.contains('mail')) {
      color = '#EA4335'; // Gmail Red
      pattern = 3; // Breathe
    } else if (lower.contains('instagram')) {
      color = '#E1306C'; // Instagram Pink
      pattern = 1;
    } else if (lower.contains('facebook') || lower.contains('messenger')) {
      color = '#1877F2'; // Meta Blue
      pattern = 1;
    }

    return AppNotificationConfig(
      packageName: packageName,
      appName: appName,
      enabled: true,
      hexColor: color,
      ledPattern: pattern,
      durationSec: duration,
      useCustomText: custom.isNotEmpty,
      customText: custom,
    );
  }
}

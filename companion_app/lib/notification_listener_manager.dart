import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';

/// Modello dati di una notifica intercettata a livello di sistema operativo
class InterceptedNotification {
  final String packageName;
  final String title;
  final String text;
  final String subText;
  final int timestamp;
  final bool isOngoing;

  InterceptedNotification({
    required this.packageName,
    required this.title,
    required this.text,
    this.subText = '',
    required this.timestamp,
    this.isOngoing = false,
  });

  factory InterceptedNotification.fromMap(Map<dynamic, dynamic> map) {
    return InterceptedNotification(
      packageName: map['packageName'] as String? ?? '',
      title: map['title'] as String? ?? '',
      text: map['text'] as String? ?? '',
      subText: map['subText'] as String? ?? '',
      timestamp: (map['timestamp'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
      isOngoing: map['isOngoing'] as bool? ?? false,
    );
  }

  @override
  String toString() =>
      'InterceptedNotification(pkg: $packageName, title: $title, text: $text)';
}

/// Gestore del servizio nativo di ascolto notifiche Android
class NotificationListenerManager {
  static const MethodChannel _methodChannel =
      MethodChannel('io.github.leospacelab.spacelink/notifications_method');
  static const EventChannel _eventChannel =
      EventChannel('io.github.leospacelab.spacelink/notifications_stream');

  static Stream<InterceptedNotification>? _notificationStream;

  /// Verifica se l'utente ha concesso il permesso di "Accesso alle notifiche" (NotificationListenerService)
  static Future<bool> isPermissionGranted() async {
    if (!Platform.isAndroid) return false;
    try {
      final bool? granted =
          await _methodChannel.invokeMethod<bool>('isPermissionGranted');
      return granted ?? false;
    } on PlatformException catch (_) {
      return false;
    }
  }

  /// Apre direttamente la schermata di sistema Android per abilitare l'accesso alle notifiche
  static Future<bool> requestPermission() async {
    if (!Platform.isAndroid) return false;
    try {
      final bool? res =
          await _methodChannel.invokeMethod<bool>('requestPermission');
      return res ?? false;
    } on PlatformException catch (_) {
      return false;
    }
  }

  /// Apre la schermata delle impostazioni di ottimizzazione batteria per SpaceLink
  static Future<void> openBatteryOptimizationSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _methodChannel.invokeMethod('openBatteryOptimizationSettings');
    } catch (_) {}
  }

  /// Minimizza l'app mandandola in background (equivalente al tasto Home)
  static Future<void> minimizeApp() async {
    if (!Platform.isAndroid) return;
    try {
      await _methodChannel.invokeMethod('minimizeApp');
    } catch (_) {}
  }

  /// Apre la schermata Informazioni App (App Info) nelle impostazioni Android
  static Future<void> openAppDetailsSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _methodChannel.invokeMethod('openAppDetailsSettings');
    } catch (_) {}
  }

  /// Recupera l'elenco delle applicazioni installate sul dispositivo con interfaccia di lancio
  static Future<List<Map<String, String>>> getInstalledApps() async {
    if (!Platform.isAndroid) return [];
    try {
      final List<dynamic>? list =
          await _methodChannel.invokeMethod<List<dynamic>>('getInstalledApps');
      if (list == null) return [];
      return list.map((item) {
        final map = Map<String, dynamic>.from(item as Map);
        return {
          'packageName': map['packageName']?.toString() ?? '',
          'appName': map['appName']?.toString() ?? '',
        };
      }).toList();
    } on PlatformException catch (_) {
      return [];
    }
  }

  /// Avvia l'applicazione Tailscale tramite Intent Android nativo (package: com.tailscale.ipn) (FASE 23.3)
  static Future<bool> openTailscale() async {
    if (!Platform.isAndroid) return false;
    try {
      final bool? res = await _methodChannel.invokeMethod<bool>('openTailscale');
      return res ?? false;
    } on PlatformException catch (_) {
      return false;
    }
  }

  /// Stream continuo delle notifiche intercettate in tempo reale
  static Stream<InterceptedNotification> get onNotificationReceived {
    _notificationStream ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => InterceptedNotification.fromMap(event as Map))
        .asBroadcastStream();
    return _notificationStream!;
  }
}

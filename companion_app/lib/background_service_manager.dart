import 'dart:io';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';

@pragma('vm:entry-point')
void startForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(WatchBackgroundHandler());
}

class WatchBackgroundHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    // Task avviato in isolamento background per mantenere vivi i componenti essenziali
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Evento periodico ogni 30s per mantenere attivo il processo ed evitare kill da parte del sistema
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {}

  @override
  void onReceiveData(Object data) {}

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop') {
      FlutterForegroundTask.stopService();
    }
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp();
  }

  @override
  void onNotificationDismissed() {}
}

class BackgroundServiceManager {
  static bool _initialized = false;

  static Future<void> init() async {
    if (_initialized) return;

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'smartwatch_foreground_channel',
        channelName: 'Smartwatch Background Service',
        channelDescription:
            'Mantiene attiva la connessione con lo smartwatch e Home Assistant a basso consumo',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(30000),
        autoRunOnBoot: true,
        autoRunOnMyPackageReplaced: true,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );

    _initialized = true;
  }

  static Future<bool> isBatteryOptimizationIgnored() async {
    if (Platform.isAndroid) {
      return await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    }
    return true;
  }

  static Future<bool> requestPermissions() async {
    if (Platform.isAndroid) {
      final notificationPermission =
          await FlutterForegroundTask.checkNotificationPermission();
      if (notificationPermission != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }

      try {
        final status = await Permission.ignoreBatteryOptimizations.status;
        if (!status.isGranted) {
          await Permission.ignoreBatteryOptimizations.request();
        }
      } catch (_) {}

      final isIgnoringBattery =
          await FlutterForegroundTask.isIgnoringBatteryOptimizations;
      if (!isIgnoringBattery) {
        await FlutterForegroundTask.requestIgnoreBatteryOptimization();
      }
    }
    return true;
  }

  static Future<bool> startService({String statusText = 'Connesso allo smartwatch'}) async {
    await init();
    if (await FlutterForegroundTask.isRunningService) {
      await updateNotification(statusText: statusText);
      return true;
    }

    final reqResult = await FlutterForegroundTask.startService(
      serviceId: 256,
      notificationTitle: 'Smartwatch Companion',
      notificationText: statusText,
      callback: startForegroundCallback,
    );

    return reqResult is ServiceRequestSuccess;
  }

  static Future<void> updateNotification({required String statusText}) async {
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(
        notificationTitle: 'Smartwatch Companion',
        notificationText: statusText,
      );
    }
  }

  static Future<bool> stopService() async {
    final reqResult = await FlutterForegroundTask.stopService();
    return reqResult is ServiceRequestSuccess;
  }

  static Future<bool> isRunning() async {
    return await FlutterForegroundTask.isRunningService;
  }
}

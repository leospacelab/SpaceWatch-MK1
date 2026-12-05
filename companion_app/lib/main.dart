import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:provider/provider.dart';
import 'ble_manager.dart';
import 'settings_manager.dart';
import 'home_screen.dart';
import 'background_service_manager.dart';
import 'theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  await BackgroundServiceManager.init();
  runApp(const SmartwatchCompanionApp());
}

class SmartwatchCompanionApp extends StatelessWidget {
  const SmartwatchCompanionApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => BleManager()),
        ChangeNotifierProxyProvider<BleManager, SettingsManager>(
          create: (context) => SettingsManager(
            bleManager: Provider.of<BleManager>(context, listen: false)
          ),
          update: (context, bleManager, previousSettings) => previousSettings ?? SettingsManager(bleManager: bleManager),
        ),
      ],
      child: Consumer<SettingsManager>(
        builder: (context, settings, _) {
          return MaterialApp(
            title: 'SpaceLink',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: settings.appThemeMode,
            home: const HomeScreen(),
          );
        },
      ),
    );
  }
}

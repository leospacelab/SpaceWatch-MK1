import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'home_tab.dart';
import 'settings_tab.dart';
import 'layout_editor.dart';
import 'quick_settings_editor.dart';
import 'ha_screen.dart';
import 'notifications_screen.dart';
import 'notification_listener_manager.dart';
import 'settings_manager.dart';

import 'background_service_manager.dart';
import 'ble_manager.dart';
import 'strings_i18n.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _currentIndex = 0;
  StreamSubscription<Map<String, dynamic>>? _haExecutionSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final settings = Provider.of<SettingsManager>(context, listen: false);

      // Richiedi permessi per notifiche ed esenzione batteria
      await BackgroundServiceManager.requestPermissions();

      _haExecutionSub = settings.onHaExecution.listen((event) {
        if (!mounted) return;
        final bool success = event['success'] == true;
        final String message = event['message'] as String? ?? 'Comando inviato';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(
                  success ? Icons.check_circle_outline : Icons.error_outline,
                  color: Colors.white,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    message,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            backgroundColor: success ? Colors.green.shade800 : Colors.red.shade800,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(milliseconds: 2500),
          ),
        );
      });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _haExecutionSub?.cancel();
    super.dispose();
  }

  final List<Widget> _tabs = [
    const HomeTab(),
    const LayoutEditor(),
    const HaScreen(),
    const NotificationsScreen(),
    const QuickSettingsEditor(),
    const SettingsTab(),
  ];

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsManager>(context);
    final lang = settings.appLanguage;

    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) {
        if (!didPop) {
          // Minimizza l'app mandandola in background senza distruggere il processo
          NotificationListenerManager.minimizeApp();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('SpaceLink'),
          centerTitle: true,
        ),
        body: _tabs[_currentIndex],
        bottomNavigationBar: NavigationBarTheme(
        data: NavigationBarThemeData(
          height: 66,
          labelTextStyle: MaterialStateProperty.resolveWith((states) {
            if (states.contains(MaterialState.selected)) {
              return const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: Colors.blueAccent,
              );
            }
            return const TextStyle(
              fontSize: 11,
              color: Colors.grey,
            );
          }),
        ),
        child: NavigationBar(
          selectedIndex: _currentIndex,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (index) {
            setState(() {
              _currentIndex = index;
            });
          },
          destinations: [
            NavigationDestination(
              icon: const Icon(Icons.watch_outlined),
              selectedIcon: const Icon(Icons.watch, color: Colors.blueAccent),
              label: I18n.tr('nav_home', lang),
            ),
            NavigationDestination(
              icon: const Icon(Icons.grid_view_outlined),
              selectedIcon: const Icon(Icons.grid_view, color: Colors.blueAccent),
              label: I18n.tr('nav_layout', lang),
            ),
            NavigationDestination(
              icon: const Icon(Icons.lightbulb_outlined),
              selectedIcon: const Icon(Icons.lightbulb, color: Colors.blueAccent),
              label: I18n.tr('nav_ha', lang),
            ),
            NavigationDestination(
              icon: const Icon(Icons.notifications_outlined),
              selectedIcon: const Icon(Icons.notifications, color: Colors.blueAccent),
              label: I18n.tr('nav_notif', lang),
            ),
            NavigationDestination(
              icon: const Icon(Icons.flash_on_outlined),
              selectedIcon: const Icon(Icons.flash_on, color: Colors.blueAccent),
              label: I18n.tr('nav_quick', lang),
            ),
            NavigationDestination(
              icon: const Icon(Icons.settings_outlined),
              selectedIcon: const Icon(Icons.settings, color: Colors.blueAccent),
              label: I18n.tr('nav_settings', lang),
            ),
          ],
        ),
      ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final ble = Provider.of<BleManager>(context, listen: false);
    if (state == AppLifecycleState.resumed) {
      // FASE 18.1: Risveglio immediato allo sblocco schermo o accesso alla companion app
      ble.wakeUpAndReconnectImmediately();
    } else if (state == AppLifecycleState.detached) {
      ble.prepareForEngineDetach();
    }
  }
}

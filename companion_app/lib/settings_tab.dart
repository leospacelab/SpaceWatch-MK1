import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'ble_manager.dart';
import 'settings_manager.dart';
import 'background_gallery.dart';
import 'theme_colors_screen.dart';
import 'background_service_manager.dart';
import 'notification_listener_manager.dart';
import 'scrolling_text.dart';

class SettingsTab extends StatefulWidget {
  const SettingsTab({super.key});

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  bool _colorsLoaded = false;
  bool _bgLoaded = false;
  bool _isBatteryIgnored = true;
  BleManager? _bleRef;
  VoidCallback? _bleListener;

  @override
  void initState() {
    super.initState();
    _checkBatteryStatus();
    // Request colors and backgrounds on first load if connected
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ble = Provider.of<BleManager>(context, listen: false);
      _bleRef = ble;
      if (ble.connectionState == BleConnectionState.connected) {
        _loadData(ble);
      }
      _bleListener = () {
        if (!mounted) return;
        if (ble.connectionState == BleConnectionState.connected && !_colorsLoaded) {
          _loadData(ble);
        }
      };
      ble.addListener(_bleListener!);
    });
  }

  @override
  void dispose() {
    if (_bleRef != null && _bleListener != null) {
      _bleRef!.removeListener(_bleListener!);
    }
    super.dispose();
  }

  void _loadData(BleManager ble) {
    if (!_colorsLoaded) {
      ble.requestColors();
      _colorsLoaded = true;
    }
    if (!_bgLoaded) {
      ble.requestBgList();
      _bgLoaded = true;
    }
  }

  Future<void> _checkBatteryStatus() async {
    final ok = await BackgroundServiceManager.isBatteryOptimizationIgnored();
    if (mounted) {
      setState(() => _isBatteryIgnored = ok);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<SettingsManager, BleManager>(
      builder: (context, settings, ble, child) {
        if (!settings.isLoaded) {
          return const Center(child: CircularProgressIndicator());
        }

        final bool isConnected =
            ble.connectionState == BleConnectionState.connected;

        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 8.0),
          children: [
            // Connection status banner
            if (!isConnected)
              _buildBanner(
                icon: Icons.bluetooth_disabled,
                color: Colors.orange,
                text: 'Connetti lo smartwatch per sincronizzare',
              ),
            if (isConnected && settings.watchSynced)
              _buildBanner(
                icon: Icons.check_circle,
                color: Colors.green,
                text: 'Sincronizzato con lo smartwatch',
              ),

            // Gestione Energetica & Connettività BLE (FASE 38)
            _buildSection(title: 'Gestione Energetica & Bluetooth', children: [
              Padding(
                padding: const EdgeInsets.only(left: 16.0, right: 16.0, top: 12.0, bottom: 6.0),
                child: Row(
                  children: [
                    const Icon(Icons.battery_charging_full, size: 18, color: Colors.blueAccent),
                    const SizedBox(width: 8),
                    Text(
                      'Profilo Energetico Smartwatch',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              _buildPowerProfileOption(
                context: context,
                title: 'Standby Completo (Deep/Light Sleep)',
                description: 'CPU e BLE spenti a schermo disattivato; massima autonomia (giorni/settimane), risveglio tramite tasto o touch.',
                icon: Icons.nightlight_round,
                modeValue: 0,
                selectedMode: settings.pwrMode,
                onSelect: (m) => settings.setPwrMode(m),
              ),
              _buildPowerProfileOption(
                context: context,
                title: 'Bilanciato / Eco',
                isRecommended: true,
                description: 'Schermo spento, BLE sempre connesso con radio-sleep a intervalli rilassati (~500ms); notifiche sempre attive, consumo ridotto a ~15-20 mA (oltre 24-30 ore continue con batteria 1000 mAh).',
                icon: Icons.eco_rounded,
                modeValue: 1,
                selectedMode: settings.pwrMode,
                onSelect: (m) => settings.setPwrMode(m),
              ),
              _buildPowerProfileOption(
                context: context,
                title: 'Prestazioni / Always-On',
                description: 'BLE sempre attivo a frequenza massima e latenza minima senza alcun radio-sleep.',
                icon: Icons.bolt_rounded,
                modeValue: 2,
                selectedMode: settings.pwrMode,
                onSelect: (m) => settings.setPwrMode(m),
              ),
              const Divider(height: 16, indent: 16, endIndent: 16),
              SwitchListTile(
                title: const Text('Servizio Smartphone in Background'),
                subtitle: const Text('Mantiene la companion app sempre in ascolto per Home Assistant e comandi anche con smartphone bloccato'),
                secondary: const Icon(Icons.bolt),
                value: settings.backgroundServiceEnabled,
                onChanged: (v) async {
                  await settings.setBackgroundServiceEnabled(v);
                  if (v) {
                    await BackgroundServiceManager.requestPermissions();
                    if (ble.connectionState == BleConnectionState.connected) {
                      await BackgroundServiceManager.startService(
                        statusText: 'Connesso allo smartwatch (Background attivo)',
                      );
                    }
                  } else {
                    await BackgroundServiceManager.stopService();
                  }
                },
              ),
              ListTile(
                title: const Text('Esenzione Batteria Android'),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: _isBatteryIgnored ? Colors.green.withOpacity(0.2) : Colors.orange.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _isBatteryIgnored ? 'Senza Restrizioni' : 'Da Ottimizzare',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: _isBatteryIgnored ? Colors.greenAccent : Colors.orangeAccent,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text('Seleziona "Senza Restrizioni" / "Non ottimizzare" per mantenere BLE e notifiche attivi ad app chiusa'),
                  ],
                ),
                leading: Icon(
                  _isBatteryIgnored ? Icons.battery_charging_full : Icons.battery_alert,
                  color: _isBatteryIgnored ? Colors.greenAccent : Colors.orangeAccent,
                ),
                trailing: const Icon(Icons.open_in_new),
                onTap: () async {
                  await NotificationListenerManager.openBatteryOptimizationSettings();
                  if (context.mounted) {
                    showDialog(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Row(
                          children: [
                            Icon(Icons.battery_saver, color: Colors.green),
                            SizedBox(width: 8),
                            Text('Esenzione Batteria'),
                          ],
                        ),
                        content: const Text(
                          'Per mantenere attiva la connessione BLE e ricevere le notifiche ad app chiusa:\n\n'
                          '1. Cerca "SpaceLink" o vai nella sezione "Batteria".\n'
                          '2. Seleziona "Senza restrizioni" (o "Non ottimizzare").\n\n'
                          'Se non vedi la schermata specifica, puoi aprirla direttamente dalle Informazioni App.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              NotificationListenerManager.openAppDetailsSettings();
                            },
                            child: const Text('Apri Info App'),
                          ),
                          FilledButton(
                            onPressed: () async {
                              Navigator.pop(ctx);
                              await Future.delayed(const Duration(milliseconds: 500));
                              await _checkBatteryStatus();
                            },
                            child: const Text('Ho Capito'),
                          ),
                        ],
                      ),
                    );
                  }
                },
              ),
              ListTile(
                title: const Text('Informazioni App (Impostazioni di Sistema)'),
                subtitle: const Text('Apre la pagina di sistema di SpaceLink per gestire permessi, avvio automatico e batteria'),
                leading: const Icon(Icons.app_settings_alt, color: Colors.cyanAccent),
                trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () async {
                  await NotificationListenerManager.openAppDetailsSettings();
                },
              ),
            ]),

            // Appearance & Theme (Fase 24 & 25)
            _buildSection(
              title: settings.appLanguage == 'it' ? 'Aspetto & Lingua' : 'Appearance & Language',
              children: [
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.palette_outlined, color: Colors.blueAccent),
                          const SizedBox(width: 10),
                          Text(
                            settings.appLanguage == 'it' ? 'Tema Applicazione' : 'App Theme',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const Spacer(),
                          Text(
                            settings.appThemeMode == ThemeMode.dark
                                ? (settings.appLanguage == 'it' ? 'Scuro (OLED)' : 'Dark (OLED)')
                                : settings.appThemeMode == ThemeMode.light
                                    ? (settings.appLanguage == 'it' ? 'Chiaro' : 'Light')
                                    : (settings.appLanguage == 'it' ? 'Segui Sistema' : 'System Default'),
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<ThemeMode>(
                          segments: [
                            ButtonSegment<ThemeMode>(
                              value: ThemeMode.dark,
                              icon: const Icon(Icons.dark_mode, size: 16),
                              label: Text(settings.appLanguage == 'it' ? 'Scuro' : 'Dark'),
                            ),
                            ButtonSegment<ThemeMode>(
                              value: ThemeMode.light,
                              icon: const Icon(Icons.light_mode, size: 16),
                              label: Text(settings.appLanguage == 'it' ? 'Chiaro' : 'Light'),
                            ),
                            ButtonSegment<ThemeMode>(
                              value: ThemeMode.system,
                              icon: const Icon(Icons.brightness_auto, size: 16),
                              label: Text(settings.appLanguage == 'it' ? 'Auto' : 'Auto'),
                            ),
                          ],
                          selected: {settings.appThemeMode},
                          onSelectionChanged: (Set<ThemeMode> newSelection) {
                            settings.setThemeMode(newSelection.first);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.language, color: Colors.blueAccent),
                          const SizedBox(width: 10),
                          Text(
                            settings.appLanguage == 'it' ? 'Lingua Globale' : 'Global Language',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const Spacer(),
                          Text(
                            settings.appLanguage == 'it'
                                ? 'Italiano (Sincronizzato)'
                                : 'English (Synced)',
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<String>(
                          segments: const [
                            ButtonSegment<String>(
                              value: 'it',
                              label: Text('Italiano (IT)'),
                              icon: Icon(Icons.check, size: 16),
                            ),
                            ButtonSegment<String>(
                              value: 'en',
                              label: Text('English (EN)'),
                              icon: Icon(Icons.check, size: 16),
                            ),
                          ],
                          selected: {settings.appLanguage},
                          onSelectionChanged: (Set<String> newSelection) {
                            final lang = newSelection.first;
                            settings.setLanguage(lang);
                            settings.setLang(lang == 'it' ? 1 : 0);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // Clock settings
            _buildSection(title: settings.appLanguage == 'it' ? 'Orologio' : 'Clock', children: [
              SwitchListTile(
                title: Text(settings.appLanguage == 'it' ? 'Formato 24 Ore' : '24-Hour Format'),
                subtitle: Text(settings.appLanguage == 'it' ? 'Mostra 24h al posto di AM/PM' : 'Display 24h instead of AM/PM'),
                secondary: const Icon(Icons.access_time),
                value: settings.is24h,
                onChanged: (v) => settings.setIs24h(v),
              ),
              ListTile(
                leading: const Icon(Icons.public),
                title: Text(settings.appLanguage == 'it' ? 'Fuso Orario' : 'Time Zone'),
                trailing: _buildDropdown<int>(
                  value: settings.tzIdx,
                  items: const {
                    0: 'UTC', 1: 'Italy (CET)', 2: 'New York (EST)',
                    3: 'London (GMT)', 4: 'Tokyo (JST)', 5: 'Sydney (AEST)',
                  },
                  onChanged: (v) => settings.setTzIdx(v!),
                ),
              ),
            ]),

            // Display settings
            _buildSection(title: 'Display', children: [
              ListTile(
                leading: const Icon(Icons.timer),
                title: Text(settings.appLanguage == 'it' ? 'Timeout Schermo' : 'Screen Timeout'),
                trailing: _buildDropdown<int>(
                  value: settings.timeout,
                  items: {
                    15000: '15 sec', 25000: '25 sec',
                    60000: '1 min', 0: settings.appLanguage == 'it' ? 'Sempre On' : 'Always On',
                  },
                  onChanged: (v) => settings.setTimeout(v!),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.touch_app),
                title: Text(settings.appLanguage == 'it' ? 'Modalità Risveglio Schermo' : 'Screen Wake Mode'),
                subtitle: Text(
                  settings.wakeMode == 1
                      ? (settings.appLanguage == 'it'
                          ? 'Solo Pulsante (Touch I2C spento in standby, zero falsi risvegli)'
                          : 'Button Only (Touch I2C off in standby)')
                      : settings.wakeMode == 2
                          ? (settings.appLanguage == 'it' ? 'Solo Touch Screen' : 'Touch Only')
                          : (settings.appLanguage == 'it' ? 'Entrambi (Pulsante + Touch)' : 'Both (Button + Touch)'),
                ),
                trailing: _buildDropdown<int>(
                  value: settings.wakeMode,
                  items: {
                    0: settings.appLanguage == 'it' ? 'Entrambi' : 'Both',
                    1: settings.appLanguage == 'it' ? 'Solo Pulsante' : 'Button Only',
                    2: settings.appLanguage == 'it' ? 'Solo Touch' : 'Touch Only',
                  },
                  onChanged: (v) => settings.setWakeMode(v!),
                ),
              ),
              SwitchListTile(
                title: Text(settings.appLanguage == 'it' ? 'Orientamento Schermo' : 'Screen Orientation'),
                subtitle: Text(settings.screenDx
                    ? (settings.appLanguage == 'it' ? 'Destro (DX)' : 'Right (DX)')
                    : (settings.appLanguage == 'it' ? 'Sinistro (SX)' : 'Left (SX)')),
                secondary: const Icon(Icons.screen_rotation),
                value: settings.screenDx,
                onChanged: (v) => settings.setScreenDx(v),
              ),
            ]),

            // Dedicated Colors Menu (Fase 27.5)
            _buildSection(
              title: settings.appLanguage == 'it' ? 'Colori Tema Smartwatch' : 'Smartwatch Theme Colors',
              children: [
                ListTile(
                  leading: const Icon(Icons.palette_outlined, color: Colors.cyanAccent),
                  title: Text(settings.appLanguage == 'it' ? 'Gestisci Colori Tema' : 'Manage Theme Colors'),
                  subtitle: Text(
                    ble.availableColors.isNotEmpty
                        ? (settings.appLanguage == 'it'
                            ? '${ble.availableColors.length} colori disponibili (palette e custom)'
                            : '${ble.availableColors.length} colors available')
                        : (settings.appLanguage == 'it'
                            ? 'Personalizza colori linea, sfondo e testo'
                            : 'Customize line, background & text colors'),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ThemeColorsScreen()),
                  ),
                ),
              ],
            ),

            // Backgrounds - navigate to gallery
            _buildSection(title: 'Sfondi', children: [
              ListTile(
                leading: const Icon(Icons.photo_library, color: Colors.blueAccent),
                title: const Text('Gestisci Sfondi'),
                subtitle: Text(
                  isConnected
                      ? '${ble.backgroundFiles.length} sfondi sullo smartwatch'
                      : 'Connetti lo smartwatch',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: isConnected
                    ? () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const BackgroundGallery()),
                      )
                    : null,
              ),
            ]),

            const SizedBox(height: 32),
          ],
        );
      },
    );
  }

  Widget _buildBanner({required IconData icon, required Color color, required String text}) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.4)),
      ),
      child: Row(children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Expanded(child: ScrollingText(text, style: TextStyle(color: color, fontSize: 13))),
      ]),
    );
  }

  Widget _buildSection({required String title, required List<Widget> children}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 24.0, top: 16.0, bottom: 8.0),
          child: Text(title, style: const TextStyle(
            color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 14)),
        ),
        Card(
          margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
          child: Column(children: children),
        ),
      ],
    );
  }

  Widget _buildDropdown<T>({
    required T value,
    required Map<T, String> items,
    required ValueChanged<T?> onChanged,
  }) {
    return DropdownButton<T>(
      value: items.containsKey(value) ? value : items.keys.first,
      underline: const SizedBox(),
      items: items.entries.map((e) =>
        DropdownMenuItem<T>(value: e.key, child: Text(e.value))).toList(),
      onChanged: onChanged,
    );
  }

  Widget _buildPowerProfileOption({
    required BuildContext context,
    required String title,
    required String description,
    required IconData icon,
    required int modeValue,
    required int selectedMode,
    required ValueChanged<int> onSelect,
    bool isRecommended = false,
  }) {
    final isSelected = (selectedMode == modeValue);
    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;

    return InkWell(
      onTap: () => onSelect(modeValue),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected ? primaryColor.withOpacity(0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? primaryColor : Colors.white12,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2.0),
              child: Icon(
                icon,
                color: isSelected ? primaryColor : Colors.grey,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                            color: isSelected ? primaryColor : null,
                          ),
                        ),
                      ),
                      if (isRecommended) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.green.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.greenAccent, width: 0.8),
                          ),
                          child: const Text(
                            'Consigliata',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: Colors.greenAccent,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 12,
                      color: isSelected ? theme.textTheme.bodyMedium?.color : Colors.grey,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              isSelected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: isSelected ? primaryColor : Colors.grey,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

}

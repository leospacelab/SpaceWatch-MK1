import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'notification_models.dart';
import 'notification_listener_manager.dart';
import 'settings_manager.dart';
import 'background_service_manager.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  bool _permissionGranted = false;
  bool _batteryExemptionGranted = true;
  bool _loadingApps = false;
  List<Map<String, String>> _installedApps = [];
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _checkPermission();
    _loadInstalledApps();
  }

  Future<void> _checkPermission() async {
    final granted = await NotificationListenerManager.isPermissionGranted();
    final isIgnored = await BackgroundServiceManager.isBatteryOptimizationIgnored();
    if (mounted) {
      setState(() {
        _permissionGranted = granted;
        _batteryExemptionGranted = isIgnored;
      });
    }
  }

  Future<void> _loadInstalledApps() async {
    setState(() => _loadingApps = true);
    final apps = await NotificationListenerManager.getInstalledApps();
    if (mounted) {
      setState(() {
        _installedApps = apps;
        _loadingApps = false;
      });
    }
  }

  Color _parseHex(String hex) {
    try {
      final clean = hex.replaceAll('#', '');
      return Color(int.parse('FF$clean', radix: 16));
    } catch (_) {
      return const Color(0xFF00B4D8);
    }
  }

  String _colorToHex(Color color) {
    return '#${color.red.toRadixString(16).padLeft(2, '0')}${color.green.toRadixString(16).padLeft(2, '0')}${color.blue.toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<SettingsManager>(
      builder: (context, settings, child) {
        final configs = settings.notificationConfigs;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Notifiche Smartwatch'),
            actions: [
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Aggiorna Elenco App',
                onPressed: () {
                  _checkPermission();
                  _loadInstalledApps();
                },
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Banner Permesso di Sistema
              _buildPermissionCard(),
              if (!_batteryExemptionGranted) ...[
                const SizedBox(height: 12),
                _buildBatteryCard(),
              ],
              const SizedBox(height: 16),

              // Header Sezione Notifiche
              Card(
                elevation: 0,
                color: Theme.of(context).colorScheme.surfaceVariant.withOpacity(0.5),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primaryContainer,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.notifications_active,
                              color: Theme.of(context).colorScheme.onPrimaryContainer,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'App Abilitate allo Smartwatch',
                                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${configs.values.where((c) => c.enabled).length} app attive su ${configs.length} configurate',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _showAddAppModal(context, settings),
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('Aggiungi App'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () async {
                              final sent = await settings.sendTestNotification();
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      sent
                                          ? 'Notifica di prova inviata allo smartwatch!'
                                          : 'Orologio in standby/disconnesso: notifica in coda per il risveglio!',
                                    ),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              }
                            },
                            icon: const Icon(Icons.send_to_mobile, size: 18),
                            label: const Text('Prova Notifica'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 16),

              // Lista App Configurate
              if (configs.isEmpty)
                _buildEmptyState(context, settings)
              else
                ...configs.values.map((cfg) => _buildAppConfigTile(context, cfg, settings)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPermissionCard() {
    return Card(
      elevation: 0,
      color: _permissionGranted
          ? Colors.green.withOpacity(0.12)
          : Colors.amber.withOpacity(0.12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: _permissionGranted ? Colors.green.shade400 : Colors.amber.shade700,
          width: 1.2,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(
              _permissionGranted ? Icons.check_circle : Icons.warning_amber_rounded,
              color: _permissionGranted ? Colors.green.shade600 : Colors.amber.shade800,
              size: 28,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _permissionGranted
                        ? 'Accesso Notifiche Android Attivo'
                        : 'Accesso Notifiche Richiesto',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: _permissionGranted
                          ? Colors.green.shade800
                          : Colors.amber.shade900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _permissionGranted
                        ? 'La Companion App può intercettare e sincronizzare gli avvisi con l\'orologio.'
                        : 'È necessario autorizzare SpaceLink nelle impostazioni di Android.',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
            if (!_permissionGranted)
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.amber.shade800,
                ),
                onPressed: () async {
                  await NotificationListenerManager.requestPermission();
                  await Future.delayed(const Duration(seconds: 1));
                  _checkPermission();
                },
                child: const Text('Autorizza'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBatteryCard() {
    return Card(
      elevation: 0,
      color: Colors.orange.withOpacity(0.12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: Colors.orange.shade700,
          width: 1.2,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(
              Icons.battery_alert_rounded,
              color: Colors.orange.shade800,
              size: 28,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Risparmio Batteria Android Attivo',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: Colors.orange.shade900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'SpaceLink potrebbe essere sospeso a schermo spento. Imposta "Senza Restrizioni" per ricevere sempre le notifiche.',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.orange.shade800,
              ),
              onPressed: () async {
                await NotificationListenerManager.openBatteryOptimizationSettings();
                if (mounted) {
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
                        'Per ricevere notifiche in tempo reale anche a telefono spento o in tasca da ore:\n\n'
                        '1. Trova "SpaceLink" o la sezione "Batteria".\n'
                        '2. Seleziona "Senza restrizioni" (o "Non ottimizzare").\n\n'
                        'Nota: su telefoni Samsung, Xiaomi o Huawei, consenti anche l\'avvio automatico e l\'attività in background nelle impostazioni dell\'app.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            NotificationListenerManager.openAppDetailsSettings();
                          },
                          child: const Text('Info App'),
                        ),
                        FilledButton(
                          onPressed: () async {
                            Navigator.pop(ctx);
                            await Future.delayed(const Duration(milliseconds: 500));
                            await _checkPermission();
                          },
                          child: const Text('Fatto'),
                        ),
                      ],
                    ),
                  );
                }
              },
              child: const Text('Risolvi'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, SettingsManager settings) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
      alignment: Alignment.center,
      child: Column(
        children: [
          Icon(Icons.notifications_off_outlined, size: 56, color: Colors.grey.shade400),
          const SizedBox(height: 12),
          const Text(
            'Nessuna app ancora configurata',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          const Text(
            'Tocca "Aggiungi App" in alto per scegliere le app (WhatsApp, Chiamate, Telegram, ecc.) da visualizzare sullo smartwatch.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => _showAddAppModal(context, settings),
            icon: const Icon(Icons.add),
            label: const Text('Scegli le tue App'),
          ),
        ],
      ),
    );
  }

  Widget _buildAppConfigTile(
    BuildContext context,
    AppNotificationConfig cfg,
    SettingsManager settings,
  ) {
    final borderColor = _parseHex(cfg.hexColor);

    String patternLabel = 'Flash Veloce';
    if (cfg.ledPattern == 2) patternLabel = 'Heartbeat (Doppio)';
    if (cfg.ledPattern == 3) patternLabel = 'Respiro (Soft)';

    String durationLabel = 'Finché non premo OK';
    if (cfg.durationSec > 0) durationLabel = '${cfg.durationSec} secondi';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: cfg.enabled ? borderColor.withOpacity(0.6) : Colors.grey.shade300,
          width: 1.5,
        ),
      ),
      child: ExpansionTile(
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: borderColor,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: borderColor.withOpacity(0.4),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: const Icon(Icons.notifications, color: Colors.white, size: 20),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                cfg.appName,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  color: cfg.enabled ? null : Colors.grey,
                ),
              ),
            ),
            Switch(
              value: cfg.enabled,
              onChanged: (val) {
                settings.toggleNotificationConfig(cfg.packageName, val);
              },
            ),
          ],
        ),
        subtitle: Text(
          cfg.enabled
              ? '${cfg.hexColor} • $patternLabel • $durationLabel'
              : 'Disattivata',
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Divider(),

                // 1. Selezione Colore Bordo
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Colore Bordo Smartwatch:',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => _showColorPickerDialog(context, cfg, settings),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: borderColor.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: borderColor, width: 1.5),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(
                                color: borderColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              cfg.hexColor,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                                color: borderColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 2. Pattern LED Torcia
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Pattern LED Torcia:',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                    ),
                    DropdownButton<int>(
                      value: cfg.ledPattern,
                      underline: const SizedBox(),
                      items: const [
                        DropdownMenuItem(value: 1, child: Text('⚡ Flash Veloce')),
                        DropdownMenuItem(value: 2, child: Text('💓 Heartbeat (Doppio)')),
                        DropdownMenuItem(value: 3, child: Text('🌊 Respiro (Soft)')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          settings.saveNotificationConfig(cfg.copyWith(ledPattern: val));
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 3. Durata Avviso
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Durata Display / Torcia:',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                    ),
                    DropdownButton<int>(
                      value: cfg.durationSec,
                      underline: const SizedBox(),
                      items: const [
                        DropdownMenuItem(value: 0, child: Text('Finché non premo OK')),
                        DropdownMenuItem(value: 10, child: Text('10 Secondi')),
                        DropdownMenuItem(value: 20, child: Text('20 Secondi')),
                        DropdownMenuItem(value: 30, child: Text('30 Secondi')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          settings.saveNotificationConfig(cfg.copyWith(durationSec: val));
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 4. Testo Personalizzato vs Originale
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Usa Testo Personalizzato fisso',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  subtitle: const Text(
                    'Es. "Nuovo messaggio WhatsApp" o "Chiamata in arrivo" invece del corpo del messaggio',
                    style: TextStyle(fontSize: 11),
                  ),
                  value: cfg.useCustomText,
                  onChanged: (val) {
                    settings.saveNotificationConfig(cfg.copyWith(useCustomText: val));
                  },
                ),
                if (cfg.useCustomText) ...[
                  TextField(
                    controller: TextEditingController(text: cfg.customText),
                    decoration: InputDecoration(
                      labelText: 'Testo fisso visualizzato',
                      hintText: 'Es. Nuovo Messaggio WhatsApp',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onSubmitted: (text) {
                      settings.saveNotificationConfig(cfg.copyWith(customText: text.trim()));
                    },
                  ),
                  const SizedBox(height: 8),
                ],

                // 5. Pulsanti Prova Notifica ed Elimina
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        final sent = await settings.sendTestNotification(config: cfg);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                sent
                                    ? 'Test "${cfg.appName}" inviato allo smartwatch!'
                                    : 'Orologio in standby: test "${cfg.appName}" in coda al risveglio!',
                              ),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.notifications_active_outlined, size: 18),
                      label: const Text('Prova su Orologio'),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: Colors.red),
                      onPressed: () {
                        settings.removeNotificationConfig(cfg.packageName);
                      },
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Rimuovi App'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showColorPickerDialog(
    BuildContext context,
    AppNotificationConfig cfg,
    SettingsManager settings,
  ) {
    Color tempColor = _parseHex(cfg.hexColor);

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            return AlertDialog(
              title: Text('Colore Bordo per ${cfg.appName}'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ColorPicker(
                      pickerColor: tempColor,
                      onColorChanged: (c) {
                        setDialogState(() => tempColor = c);
                      },
                      enableAlpha: false,
                      hexInputBar: true,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _buildPresetChip('WhatsApp', '#25D366', (c) => setDialogState(() => tempColor = c)),
                        _buildPresetChip('Telegram', '#229ED9', (c) => setDialogState(() => tempColor = c)),
                        _buildPresetChip('Chiamate', '#E63946', (c) => setDialogState(() => tempColor = c)),
                        _buildPresetChip('Gmail', '#EA4335', (c) => setDialogState(() => tempColor = c)),
                        _buildPresetChip('Instagram', '#E1306C', (c) => setDialogState(() => tempColor = c)),
                        _buildPresetChip('Azzurro', '#00B4D8', (c) => setDialogState(() => tempColor = c)),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Annulla'),
                ),
                FilledButton(
                  onPressed: () {
                    final hex = _colorToHex(tempColor);
                    settings.saveNotificationConfig(cfg.copyWith(hexColor: hex));
                    Navigator.pop(ctx);
                  },
                  child: const Text('Salva Colore'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildPresetChip(String label, String hex, Function(Color) onSelect) {
    final color = _parseHex(hex);
    return ActionChip(
      avatar: CircleAvatar(backgroundColor: color, radius: 6),
      label: Text(label, style: const TextStyle(fontSize: 11)),
      onPressed: () => onSelect(color),
    );
  }

  void _showAddAppModal(BuildContext context, SettingsManager settings) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (modalCtx, setModalState) {
            final filtered = _installedApps.where((app) {
              final name = app['appName']?.toLowerCase() ?? '';
              final pkg = app['packageName']?.toLowerCase() ?? '';
              final q = _searchQuery.toLowerCase();
              return name.contains(q) || pkg.contains(q);
            }).toList();

            return Container(
              height: MediaQuery.of(context).size.height * 0.75,
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.apps, size: 24),
                      const SizedBox(width: 8),
                      const Text(
                        'Seleziona un\'Applicazione',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: 'Cerca per nome o pacchetto...',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onChanged: (text) {
                      setModalState(() {
                        _searchQuery = text;
                      });
                    },
                  ),
                  const SizedBox(height: 12),
                  if (_loadingApps)
                    const Expanded(
                      child: Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            CircularProgressIndicator(),
                            SizedBox(height: 12),
                            Text('Caricamento elenco applicazioni...'),
                          ],
                        ),
                      ),
                    )
                  else if (filtered.isEmpty)
                    const Expanded(
                      child: Center(
                        child: Text('Nessuna applicazione trovata.'),
                      ),
                    )
                  else
                    Expanded(
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (itemCtx, index) {
                          final app = filtered[index];
                          final pkg = app['packageName']!;
                          final name = app['appName']!;
                          final isConfigured = settings.notificationConfigs.containsKey(pkg);

                          return ListTile(
                            leading: CircleAvatar(
                              backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                              child: Text(
                                name.isNotEmpty ? name[0].toUpperCase() : '?',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                            title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text(pkg, style: const TextStyle(fontSize: 11)),
                            trailing: isConfigured
                                ? const Chip(
                                    label: Text('Aggiunta', style: TextStyle(fontSize: 11)),
                                    backgroundColor: Colors.greenAccent,
                                  )
                                : FilledButton.tonal(
                                    onPressed: () {
                                      final newCfg = AppNotificationConfig.defaultFor(pkg, name);
                                      settings.saveNotificationConfig(newCfg);
                                      Navigator.pop(ctx);
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text('App "$name" aggiunta alle notifiche!'),
                                          behavior: SnackBarBehavior.floating,
                                        ),
                                      );
                                    },
                                    child: const Text('Aggiungi'),
                                  ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

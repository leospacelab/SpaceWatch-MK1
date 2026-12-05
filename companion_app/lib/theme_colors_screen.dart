import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'ble_manager.dart';
import 'settings_manager.dart';

/// FASE 27.5 & 42.3: Pagina Dedicata Gestione Colori Tema & Palette Smartwatch
class ThemeColorsScreen extends StatefulWidget {
  const ThemeColorsScreen({super.key});

  @override
  State<ThemeColorsScreen> createState() => _ThemeColorsScreenState();
}

class _ThemeColorsScreenState extends State<ThemeColorsScreen> {
  // Ruolo attualmente selezionato per l'assegnazione:
  // 't_line_v2' = Linea, 't_bg_v2' = Sfondo Blocchi, 't_sbg_v2' = Sfondo Schermo, 't_text_v2' = Testo
  String _selectedRole = 't_line_v2';

  static const List<Map<String, String>> _defaultPalette = [
    {'name': 'Turquoise', 'hex': '#00FCD0'},
    {'name': 'Gold', 'hex': '#F8C400'},
    {'name': 'White', 'hex': '#F8FCF8'},
    {'name': 'Red', 'hex': '#C02030'},
    {'name': 'Dark Grey', 'hex': '#202420'},
    {'name': 'Coral', 'hex': '#F85848'},
  ];

  /// Sincronizzazione bidirezionale e reattiva dei colori ruolo attivi
  String _getActiveColorForRole(BleManager ble, SettingsManager settings, String role) {
    if (ble.activeColors.containsKey(role) && ble.activeColors[role]!.isNotEmpty) {
      return BleManager.normalizeRgb565Hex(ble.activeColors[role]!);
    }
    switch (role) {
      case 't_line_v2':
        return BleManager.normalizeRgb565Hex(settings.tLineV2);
      case 't_bg_v2':
        return BleManager.normalizeRgb565Hex(settings.tBgV2);
      case 't_sbg_v2':
        return BleManager.normalizeRgb565Hex(settings.tSbgV2);
      case 't_text_v2':
        return BleManager.normalizeRgb565Hex(settings.tTextV2);
      default:
        return '#F8FCF8';
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final ble = Provider.of<BleManager>(context, listen: false);
      if (ble.connectionState == BleConnectionState.connected) {
        // Richiesta pulita dei colori attivi e della palette dallo smartwatch
        await ble.requestColors();
      }
    });
  }

  Color _parseHex(String hex) {
    try {
      final clean = hex.replaceAll('#', '').trim();
      if (clean.length == 6) {
        return Color(int.parse('FF$clean', radix: 16));
      } else if (clean.length == 8) {
        return Color(int.parse(clean, radix: 16));
      }
    } catch (_) {}
    return Colors.white;
  }

  String _getRoleName(String role, String lang) {
    switch (role) {
      case 't_line_v2': return lang == 'it' ? 'Bordo Linea' : 'Line Border';
      case 't_bg_v2': return lang == 'it' ? 'Sfondo Blocchi' : 'Block Background';
      case 't_sbg_v2': return lang == 'it' ? 'Sfondo Schermo' : 'Screen Background';
      case 't_text_v2': return lang == 'it' ? 'Testo' : 'Text';
      default: return role;
    }
  }

  void _applyColorToRole(BleManager ble, SettingsManager settings, String hex) {
    final role = _selectedRole;
    final normHex = BleManager.normalizeRgb565Hex(hex);
    final rName = _getRoleName(role, settings.appLanguage);

    // 1. Aggiornamento atomico immediato dello stato locale
    setState(() {
      ble.activeColors[role] = normHex;
      ble.watchSettings[role] = normHex;
    });

    // 2. Persistenza locale e invio NVS allo smartwatch
    settings.setColorSetting(role, normHex);
    ble.updateActiveColor(role, normHex);

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$rName impostato su $normHex'),
        duration: const Duration(milliseconds: 900),
        backgroundColor: const Color(0xFF008060),
      ),
    );
  }

  void _resetToDefaultTheme(BleManager ble, SettingsManager settings, String lang) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: Text(lang == 'it' ? 'Ripristina Tema di Fabbrica' : 'Reset Factory Theme'),
        content: Text(lang == 'it'
            ? 'Vuoi ripristinare i colori ufficiali dello smartwatch (Turchese, Grigio Scuro, Nero, Bianco)?'
            : 'Reset official smartwatch theme colors (Turquoise, Dark Grey, Black, White)?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(lang == 'it' ? 'Annulla' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() {
                _applyColorToRole(ble, settings, '#00FCD0'); // Bordo linea
                _selectedRole = 't_bg_v2';
                _applyColorToRole(ble, settings, '#202420'); // Sfondo blocchi
                _selectedRole = 't_sbg_v2';
                _applyColorToRole(ble, settings, '#000000'); // Sfondo schermo
                _selectedRole = 't_text_v2';
                _applyColorToRole(ble, settings, '#F8FCF8'); // Testo
                _selectedRole = 't_line_v2';
              });
            },
            child: Text(lang == 'it' ? 'Ripristina' : 'Reset'),
          ),
        ],
      ),
    );
  }

  void _showAddColorDialog(BuildContext context, BleManager ble, String lang) {
    Color pickerColor = const Color(0xFF00FFD0);
    final nameController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(lang == 'it' ? 'Nuovo Colore Personalizzato' : 'New Custom Color'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: InputDecoration(
                    labelText: lang == 'it' ? 'Nome del colore' : 'Color Name',
                    hintText: 'Es. Blu Notte, Oro',
                  ),
                ),
                const SizedBox(height: 16),
                ColorPicker(
                  pickerColor: pickerColor,
                  onColorChanged: (c) => pickerColor = c,
                  pickerAreaHeightPercent: 0.7,
                  enableAlpha: false,
                  displayThumbColor: true,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(lang == 'it' ? 'Annulla' : 'Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final name = nameController.text.trim().isEmpty
                    ? (lang == 'it' ? 'Personalizzato' : 'Custom')
                    : nameController.text.trim();
                final hex = '#${pickerColor.value.toRadixString(16).substring(2).toUpperCase()}';
                ble.sendCommand("ADD_COLOR:$name:$hex");
                Navigator.pop(ctx);
              },
              child: Text(lang == 'it' ? 'Aggiungi' : 'Add'),
            ),
          ],
        );
      },
    );
  }

  void _showRenameColorDialog(BuildContext context, BleManager ble, String oldName, String lang) {
    final ctrl = TextEditingController(text: oldName);
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(lang == 'it' ? 'Rinomina Colore' : 'Rename Color'),
          content: TextField(
            controller: ctrl,
            decoration: InputDecoration(
              labelText: lang == 'it' ? 'Nuovo nome' : 'New name',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(lang == 'it' ? 'Annulla' : 'Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final newName = ctrl.text.trim();
                if (newName.isNotEmpty) {
                  ble.renameColor(oldName, newName);
                }
                Navigator.pop(ctx);
              },
              child: Text(lang == 'it' ? 'Salva' : 'Save'),
            ),
          ],
        );
      },
    );
  }

  void _confirmDeleteColor(BuildContext context, BleManager ble, String name, String lang) {
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(lang == 'it' ? 'Elimina Colore' : 'Delete Color'),
          content: Text(lang == 'it'
              ? 'Vuoi eliminare il colore "$name"?'
              : 'Do you want to delete color "$name"?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(lang == 'it' ? 'Annulla' : 'Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () {
                ble.deleteColor(name);
                Navigator.pop(ctx);
              },
              child: Text(lang == 'it' ? 'Elimina' : 'Delete'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ble = Provider.of<BleManager>(context);
    final settings = Provider.of<SettingsManager>(context);
    final lang = settings.appLanguage;

    final roles = [
      {'key': 't_line_v2', 'label': lang == 'it' ? 'Bordo Linea' : 'Line Border'},
      {'key': 't_bg_v2', 'label': lang == 'it' ? 'Sfondo Blocco' : 'Block BG'},
      {'key': 't_sbg_v2', 'label': lang == 'it' ? 'Sfondo Schermo' : 'Screen BG'},
      {'key': 't_text_v2', 'label': lang == 'it' ? 'Testo' : 'Text'},
    ];

    return Scaffold(
      appBar: AppBar(
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(lang == 'it' ? 'Colori Tema & Palette' : 'Theme Colors & Palette'),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.orangeAccent),
            tooltip: lang == 'it' ? 'Sincronizza dallo Smartwatch' : 'Sync from Smartwatch',
            onPressed: () async {
              if (ble.connectionState == BleConnectionState.connected) {
                await ble.requestColors();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(lang == 'it' ? 'Colori sincronizzati dallo smartwatch' : 'Colors synced from watch'),
                    duration: const Duration(seconds: 1),
                  ),
                );
              }
            },
          ),
          IconButton(
            icon: const Icon(Icons.restore, color: Colors.amberAccent),
            tooltip: lang == 'it' ? 'Ripristina Default' : 'Reset Defaults',
            onPressed: () => _resetToDefaultTheme(ble, settings, lang),
          ),
          IconButton(
            icon: const Icon(Icons.add_circle_outline, color: Color(0xFF00FFD0)),
            tooltip: lang == 'it' ? 'Nuovo Colore' : 'New Color',
            onPressed: () => _showAddColorDialog(context, ble, lang),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Sezione 1: Selezione del Ruolo Bersaglio
            Text(
              lang == 'it' ? '1. Scegli quale elemento modificare:' : '1. Choose element to customize:',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.grey),
            ),
            const SizedBox(height: 10),
            Row(
              children: roles.map((r) {
                final isSel = (_selectedRole == r['key']);
                final currentHex = _getActiveColorForRole(ble, settings, r['key']!);
                final c = _parseHex(currentHex);

                return Expanded(
                  child: GestureDetector(
                    onTap: () => setState(() => _selectedRole = r['key']!),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                      decoration: BoxDecoration(
                        color: isSel ? const Color(0xFF2A2A2A) : const Color(0xFF1A1A1A),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isSel ? const Color(0xFF00FFD0) : Colors.white12,
                          width: isSel ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: c,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white30, width: 1),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            r['label']!,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                              color: isSel ? Colors.white : Colors.grey,
                            ),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),

            const SizedBox(height: 24),

            // Sezione 2: Griglia Palette Colori con Swatch Grandi, Nome e HEX
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  lang == 'it' ? '2. Tocca un colore per assegnarlo:' : '2. Tap a color to apply:',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.grey),
                ),
                TextButton.icon(
                  onPressed: () => _showAddColorDialog(context, ble, lang),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(lang == 'it' ? 'Nuovo' : 'New', style: const TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 12),

            Builder(
              builder: (context) {
                final palette = ble.availableColors.isNotEmpty ? ble.availableColors : _defaultPalette;
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 16,
                    childAspectRatio: 0.85,
                  ),
                  itemCount: palette.length,
                  itemBuilder: (context, index) {
                    final item = palette[index];
                    final name = item['name'] ?? '';
                    final hex = item['hex'] ?? '#FFFFFF';
                    final color = _parseHex(hex);
                    final isCustom = index >= 6; // Primi 6 sono preset di fabbrica

                    final activeHex = _getActiveColorForRole(ble, settings, _selectedRole);
                    final isActiveForRole = (BleManager.normalizeRgb565Hex(activeHex) == BleManager.normalizeRgb565Hex(hex));

                    return GestureDetector(
                      onTap: () => _applyColorToRole(ble, settings, hex),
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E1E1E),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isActiveForRole ? const Color(0xFF00FFD0) : Colors.white12,
                            width: isActiveForRole ? 2.5 : 1,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Blocco superiore colorato con eventuale icona di check
                            Expanded(
                              flex: 5,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: color,
                                  borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
                                ),
                                child: Stack(
                                  children: [
                                    if (isActiveForRole)
                                      Center(
                                        child: Container(
                                          padding: const EdgeInsets.all(4),
                                          decoration: BoxDecoration(
                                            color: Colors.black.withOpacity(0.45),
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Icon(Icons.check, color: Color(0xFF00FFD0), size: 20),
                                        ),
                                      ),
                                    if (isCustom)
                                      Positioned(
                                        top: 2,
                                        right: 2,
                                        child: PopupMenuButton<String>(
                                          padding: EdgeInsets.zero,
                                          icon: Container(
                                            padding: const EdgeInsets.all(2),
                                            decoration: BoxDecoration(
                                              color: Colors.black45,
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(Icons.more_vert, size: 16, color: Colors.white70),
                                          ),
                                          color: const Color(0xFF2A2A2A),
                                          onSelected: (val) {
                                            if (val == 'rename') {
                                              _showRenameColorDialog(context, ble, name, lang);
                                            } else if (val == 'delete') {
                                              _confirmDeleteColor(context, ble, name, lang);
                                            }
                                          },
                                          itemBuilder: (ctx) => [
                                            PopupMenuItem(
                                              value: 'rename',
                                              child: Row(
                                                children: [
                                                  const Icon(Icons.edit, size: 16, color: Colors.white70),
                                                  const SizedBox(width: 8),
                                                  Text(lang == 'it' ? 'Rinomina' : 'Rename'),
                                                ],
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'delete',
                                              child: Row(
                                                children: [
                                                  const Icon(Icons.delete, size: 16, color: Colors.redAccent),
                                                  const SizedBox(width: 8),
                                                  Text(lang == 'it' ? 'Elimina' : 'Delete', style: const TextStyle(color: Colors.redAccent)),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            // Dati descrittivi del colore (Nome ed HEX)
                            Expanded(
                              flex: 4,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 4.0),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      name,
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      BleManager.normalizeRgb565Hex(hex),
                                      style: TextStyle(fontSize: 9, color: Colors.grey.shade400, fontFamily: 'monospace'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

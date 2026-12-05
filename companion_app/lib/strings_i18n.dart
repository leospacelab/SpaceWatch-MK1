/// Sistema di Internazionalizzazione Globale Italiano / English (FASE 24.2)
class I18n {
  static const Map<String, Map<String, String>> _localizedValues = {
    'it': {
      // Navigazione
      'nav_home': 'Home',
      'nav_layout': 'Layout',
      'nav_ha': 'Domotica',
      'nav_notif': 'Notifiche',
      'nav_quick': 'Rapidi',
      'nav_settings': 'Opzioni',

      // Impostazioni Generali
      'settings_title': 'Impostazioni SpaceLink',
      'settings_theme': 'Tema Applicazione',
      'theme_dark': 'Scuro',
      'theme_light': 'Chiaro',
      'theme_system': 'Sistema',
      'settings_lang': 'Lingua / Language',
      'lang_it': 'Italiano',
      'lang_en': 'English',

      // Quick Settings & Display
      'qs_flashlight_on': 'Torcia ON',
      'qs_flashlight_off': 'Torcia OFF',
      'qs_ble_always': 'BLE: Sempre',
      'qs_ble_sleep': 'BLE: Sleep',
      'screen_orientation': 'Orientamento Schermo',
      'screen_dx': 'Destro (DX)',
      'screen_sx': 'Sinistro (SX)',

      // Colori
      'theme_colors': 'Colori Tema',
      'color_line': 'Colore Linea',
      'color_bg': 'Sfondo Blocchi',
      'color_sbg': 'Sfondo Schermo',
      'color_text': 'Colore Testo',
      'add_color': 'Aggiungi Colore',
      'palette_colors': 'Palette Colori Personalizzati',
      'rename_color': 'Rinomina',
      'delete_color': 'Elimina',
      'delete_color_confirm_title': 'Elimina Colore',
      'delete_color_confirm_msg': 'Eliminare definitivamente il colore dalla palette?',
      'rename_color_title': 'Rinomina Colore',
      'new_color_name': 'Nuovo nome colore',

      // Sfondi
      'bg_manage': 'Gestisci Sfondi',
      'bg_count': 'sfondi sullo smartwatch',
      'connect_watch': 'Connetti lo smartwatch',

      // Home Assistant & Tailscale
      'ha_title': 'Connessione Home Assistant',
      'ha_subtitle': 'Inserisci l\'URL CasaOS / Tailscale e il Token',
      'ha_url_label': 'URL Server Home Assistant',
      'ha_token_label': 'Token di Accesso a Lungo Termine',
      'ha_test_btn': 'Test Connessione',
      'ha_save_btn': 'Salva',
      'ha_success': 'Connesso con successo a Home Assistant! ✅',
      'ha_fail_tailscale': 'Home Assistant non risponde su Tailscale. La VPN è attiva?',
      'ha_fail_generic': 'Connessione fallita. Verifica URL o Token. ❌',
      'open_tailscale': 'Apri Tailscale',
      'auto_tailscale_title': 'Avvio Automatico Tailscale',
      'auto_tailscale_sub': 'Se Home Assistant non risponde su Tailscale, avvia automaticamente l\'app VPN.',

      // Bottoni e Azioni Comuni
      'btn_cancel': 'Annulla',
      'btn_save': 'Salva',
      'btn_delete': 'Elimina',
      'btn_ok': 'OK',
      'btn_add': 'Aggiungi',
      'btn_remove': 'Rimuovi',
      'search': 'Cerca...',
    },
    'en': {
      // Navigation
      'nav_home': 'Home',
      'nav_layout': 'Layout',
      'nav_ha': 'Smart Home',
      'nav_notif': 'Alerts',
      'nav_quick': 'Quick',
      'nav_settings': 'Settings',

      // General Settings
      'settings_title': 'SpaceLink Settings',
      'settings_theme': 'App Theme',
      'theme_dark': 'Dark',
      'theme_light': 'Light',
      'theme_system': 'System',
      'settings_lang': 'Language / Lingua',
      'lang_it': 'Italiano',
      'lang_en': 'English',

      // Quick Settings & Display
      'qs_flashlight_on': 'Torch ON',
      'qs_flashlight_off': 'Torch OFF',
      'qs_ble_always': 'BLE: Always',
      'qs_ble_sleep': 'BLE: Sleep',
      'screen_orientation': 'Screen Orientation',
      'screen_dx': 'Right (DX)',
      'screen_sx': 'Left (SX)',

      // Colors
      'theme_colors': 'Theme Colors',
      'color_line': 'Line Color',
      'color_bg': 'Block Background',
      'color_sbg': 'Screen Background',
      'color_text': 'Text Color',
      'add_color': 'Add Color',
      'palette_colors': 'Custom Color Palette',
      'rename_color': 'Rename',
      'delete_color': 'Delete',
      'delete_color_confirm_title': 'Delete Color',
      'delete_color_confirm_msg': 'Permanently delete this color from palette?',
      'rename_color_title': 'Rename Color',
      'new_color_name': 'New color name',

      // Backgrounds
      'bg_manage': 'Manage Wallpapers',
      'bg_count': 'wallpapers on smartwatch',
      'connect_watch': 'Connect smartwatch',

      // Home Assistant & Tailscale
      'ha_title': 'Home Assistant Connection',
      'ha_subtitle': 'Enter CasaOS / Tailscale URL and Token',
      'ha_url_label': 'Home Assistant Server URL',
      'ha_token_label': 'Long-Lived Access Token',
      'ha_test_btn': 'Test Connection',
      'ha_save_btn': 'Save',
      'ha_success': 'Successfully connected to Home Assistant! ✅',
      'ha_fail_tailscale': 'Home Assistant unreachable on Tailscale. Is VPN active?',
      'ha_fail_generic': 'Connection failed. Check URL or Token. ❌',
      'open_tailscale': 'Open Tailscale',
      'auto_tailscale_title': 'Auto-Launch Tailscale',
      'auto_tailscale_sub': 'If Home Assistant is unreachable via Tailscale, auto-launch VPN app.',

      // Buttons & Common Actions
      'btn_cancel': 'Cancel',
      'btn_save': 'Save',
      'btn_delete': 'Delete',
      'btn_ok': 'OK',
      'btn_add': 'Add',
      'btn_remove': 'Remove',
      'search': 'Search...',
    },
  };

  /// Recupera la stringa localizzata in base alla lingua attiva ('it' o 'en')
  static String tr(String key, [String lang = 'it']) {
    final languageKey = (lang == 'en') ? 'en' : 'it';
    return _localizedValues[languageKey]?[key] ?? _localizedValues['it']?[key] ?? key;
  }
}

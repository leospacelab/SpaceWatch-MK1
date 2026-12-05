import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class BackgroundCacheManager {
  static const String _folderName = 'bg_cache';

  static Future<Directory> _getCacheDirectory() async {
    final appDir = await getApplicationDocumentsDirectory();
    final cacheDir = Directory('${appDir.path}/$_folderName');
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return cacheDir;
  }

  /// Salva i byte PNG di uno sfondo associati al suo nome bin (es: bg_12345.bin -> bg_12345.bin.png)
  static Future<String> saveLocalBg(String filename, Uint8List pngBytes) async {
    try {
      final cacheDir = await _getCacheDirectory();
      final cleanName = filename.replaceAll('/', '').trim();
      final file = File('${cacheDir.path}/$cleanName.png');
      await file.writeAsBytes(pngBytes, flush: true);
      debugPrint('[BgCache] Salvato sfondo locale: ${file.path} (${pngBytes.length} bytes)');
      return file.path;
    } catch (e) {
      debugPrint('[BgCache] Errore salvataggio locale: $e');
      return '';
    }
  }

  /// Restituisce il percorso del file PNG locale se presente in cache, altrimenti null
  static Future<String?> getLocalBgPath(String filename) async {
    try {
      final cacheDir = await _getCacheDirectory();
      final cleanName = filename.replaceAll('/', '').trim();
      final file = File('${cacheDir.path}/$cleanName.png');
      if (await file.exists() && (await file.length()) > 0) {
        return file.path;
      }
    } catch (_) {}
    return null;
  }

  /// Verifica se uno sfondo è già memorizzato in locale
  static Future<bool> hasLocalBg(String filename) async {
    final path = await getLocalBgPath(filename);
    return path != null;
  }

  /// Elimina dalla cache locale il file PNG associato allo sfondo
  static Future<void> deleteLocalBg(String filename) async {
    try {
      final cacheDir = await _getCacheDirectory();
      final cleanName = filename.replaceAll('/', '').trim();
      final file = File('${cacheDir.path}/$cleanName.png');
      if (await file.exists()) {
        await file.delete();
        debugPrint('[BgCache] Eliminato sfondo locale dalla cache: ${file.path}');
      }
    } catch (e) {
      debugPrint('[BgCache] Errore eliminazione locale: $e');
    }
  }
}


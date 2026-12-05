import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'ha_service_executor.dart';

/// Condizioni meteo unificate con ID compatto (1..8) per il protocollo BLE
class WeatherCondition {
  static const int unknown = 0;
  static const int sunny = 1;
  static const int partlyCloudy = 2;
  static const int cloudy = 3;
  static const int rainy = 4;
  static const int stormy = 5;
  static const int snowy = 6;
  static const int foggy = 7;
  static const int windy = 8;

  static String getName(int conditionId) {
    switch (conditionId) {
      case sunny:
        return 'Sereno';
      case partlyCloudy:
        return 'P. Nuvoloso';
      case cloudy:
        return 'Nuvoloso';
      case rainy:
        return 'Pioggia';
      case stormy:
        return 'Temporale';
      case snowy:
        return 'Neve';
      case foggy:
        return 'Nebbia';
      case windy:
        return 'Vento';
      default:
        return 'Variabile';
    }
  }

  /// Mappa lo stato testuale di Home Assistant (es. 'sunny', 'partlycloudy', 'rainy')
  static int fromHaState(String state) {
    final s = state.toLowerCase().trim();
    if (s.contains('sun') || s.contains('clear')) return sunny;
    if (s.contains('partly')) return partlyCloudy;
    if (s.contains('cloud') || s.contains('overcast')) return cloudy;
    if (s.contains('rain') || s.contains('pour')) return rainy;
    if (s.contains('lightning') || s.contains('storm')) return stormy;
    if (s.contains('snow') || s.contains('hail')) return snowy;
    if (s.contains('fog') || s.contains('mist') || s.contains('haze')) return foggy;
    if (s.contains('wind')) return windy;
    return sunny;
  }

  /// Mappa il codice WMO restituito da Open-Meteo
  static int fromWmoCode(int code) {
    if (code == 0) return sunny;
    if (code == 1 || code == 2) return partlyCloudy;
    if (code == 3) return cloudy;
    if (code == 45 || code == 48) return foggy;
    if ((code >= 51 && code <= 67) || (code >= 80 && code <= 82)) return rainy;
    if (code >= 71 && code <= 77 || code == 85 || code == 86) return snowy;
    if (code >= 95 && code <= 99) return stormy;
    return sunny;
  }
}

/// Modello dati del meteo unificato
class WeatherData {
  final double temp;
  final double tempMin;
  final double tempMax;
  final int conditionId;
  final String conditionText;
  final String city;
  final DateTime timestamp;
  final String source; // "Home Assistant" o "Open-Meteo"

  const WeatherData({
    required this.temp,
    required this.tempMin,
    required this.tempMax,
    required this.conditionId,
    required this.conditionText,
    required this.city,
    required this.timestamp,
    required this.source,
  });

  Map<String, dynamic> toMap() {
    return {
      'temp': temp,
      'tempMin': tempMin,
      'tempMax': tempMax,
      'conditionId': conditionId,
      'conditionText': conditionText,
      'city': city,
      'timestamp': timestamp.toIso8601String(),
      'source': source,
    };
  }

  factory WeatherData.fromMap(Map<String, dynamic> map) {
    return WeatherData(
      temp: (map['temp'] as num?)?.toDouble() ?? 20.0,
      tempMin: (map['tempMin'] as num?)?.toDouble() ?? 15.0,
      tempMax: (map['tempMax'] as num?)?.toDouble() ?? 25.0,
      conditionId: map['conditionId'] as int? ?? WeatherCondition.sunny,
      conditionText: map['conditionText'] as String? ?? 'Sereno',
      city: map['city'] as String? ?? 'Roma',
      timestamp: DateTime.tryParse(map['timestamp'] ?? '') ?? DateTime.now(),
      source: map['source'] as String? ?? 'Predefinito',
    );
  }
}

/// Servizio per il recupero dati meteo con doppio canale:
/// Canale 1: Home Assistant (via Tailscale/LAN)
/// Canale 2: Fallback Open-Meteo (API pubblica standalone senza API key)
class WeatherService {
  static const Duration defaultTimeout = Duration(seconds: 8);

  /// Recupera il meteo interrogando prioritariamente Home Assistant, con fallback Open-Meteo
  static Future<WeatherData?> fetchWeather({
    required String haBaseUrl,
    required String haToken,
    double latitude = 41.9028, // Default: Roma
    double longitude = 12.4964,
    String defaultCity = 'Meteo',
  }) async {
    // 1. Canale Prioritario: Home Assistant
    if (haBaseUrl.trim().isNotEmpty && haToken.trim().isNotEmpty) {
      try {
        final haWeather = await _fetchFromHomeAssistant(
          baseUrl: haBaseUrl,
          token: haToken,
          defaultCity: defaultCity,
        );
        if (haWeather != null) {
          return haWeather;
        }
      } catch (e) {
        // Fallback silente sul canale 2
      }
    }

    // 2. Canale Fallback: Open-Meteo (standalone gratuito)
    try {
      return await _fetchFromOpenMeteo(
        latitude: latitude,
        longitude: longitude,
        city: defaultCity,
      );
    } catch (e) {
      return null;
    }
  }

  /// Interroga l'entità weather.* di Home Assistant
  static Future<WeatherData?> _fetchFromHomeAssistant({
    required String baseUrl,
    required String token,
    required String defaultCity,
  }) async {
    final client = HaServiceExecutor.createHttpClient(defaultTimeout);
    try {
      var cleanUrl = baseUrl.trim();
      while (cleanUrl.endsWith('/')) {
        cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
      }
      final uri = Uri.parse('$cleanUrl/api/states');
      final request = await client.getUrl(uri).timeout(defaultTimeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');

      final response = await request.close().timeout(defaultTimeout);
      if (response.statusCode != HttpStatus.ok) {
        return null;
      }

      final body = await response.transform(utf8.decoder).join();
      final List<dynamic> states = jsonDecode(body);

      // Cerca la prima entità weather (es. weather.home, weather.forecast_home)
      final weatherEntity = states.firstWhere(
        (s) => (s['entity_id'] as String? ?? '').startsWith('weather.'),
        orElse: () => null,
      );

      if (weatherEntity == null) return null;

      final attrs = weatherEntity['attributes'] as Map<String, dynamic>? ?? {};
      final stateStr = weatherEntity['state'] as String? ?? 'sunny';
      final temp = (attrs['temperature'] as num?)?.toDouble() ?? 20.0;
      final cityName = attrs['friendly_name'] as String? ?? defaultCity;
      final conditionId = WeatherCondition.fromHaState(stateStr);

      double minT = temp - 4;
      double maxT = temp + 4;

      // Se presente il forecast inline nelle attributes
      final forecast = attrs['forecast'] as List<dynamic>?;
      if (forecast != null && forecast.isNotEmpty) {
        final today = forecast.first as Map<String, dynamic>?;
        if (today != null) {
          if (today['templow'] != null) minT = (today['templow'] as num).toDouble();
          if (today['temperature'] != null) maxT = (today['temperature'] as num).toDouble();
        }
      }

      return WeatherData(
        temp: temp,
        tempMin: minT,
        tempMax: maxT,
        conditionId: conditionId,
        conditionText: WeatherCondition.getName(conditionId),
        city: cityName.length > 14 ? cityName.substring(0, 14) : cityName,
        timestamp: DateTime.now(),
        source: 'Home Assistant',
      );
    } finally {
      client.close();
    }
  }

  /// Interroga Open-Meteo REST API
  static Future<WeatherData?> _fetchFromOpenMeteo({
    required double latitude,
    required double longitude,
    required String city,
  }) async {
    final client = HaServiceExecutor.createHttpClient(defaultTimeout);
    try {
      final uri = Uri.parse(
        'https://api.open-meteo.com/v1/forecast'
        '?latitude=$latitude&longitude=$longitude'
        '&current=temperature_2m,weather_code'
        '&daily=weather_code,temperature_2m_max,temperature_2m_min'
        '&timezone=auto',
      );

      final request = await client.getUrl(uri).timeout(defaultTimeout);
      final response = await request.close().timeout(defaultTimeout);
      if (response.statusCode != HttpStatus.ok) return null;

      final body = await response.transform(utf8.decoder).join();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final current = data['current'] as Map<String, dynamic>? ?? {};
      final daily = data['daily'] as Map<String, dynamic>? ?? {};

      final temp = (current['temperature_2m'] as num?)?.toDouble() ?? 20.0;
      final wmoCode = (current['weather_code'] as num?)?.toInt() ?? 0;
      final conditionId = WeatherCondition.fromWmoCode(wmoCode);

      final minList = daily['temperature_2m_min'] as List<dynamic>?;
      final maxList = daily['temperature_2m_max'] as List<dynamic>?;

      final tempMin = (minList != null && minList.isNotEmpty) ? (minList.first as num).toDouble() : temp - 3;
      final tempMax = (maxList != null && maxList.isNotEmpty) ? (maxList.first as num).toDouble() : temp + 3;

      return WeatherData(
        temp: temp,
        tempMin: tempMin,
        tempMax: tempMax,
        conditionId: conditionId,
        conditionText: WeatherCondition.getName(conditionId),
        city: city,
        timestamp: DateTime.now(),
        source: 'Open-Meteo',
      );
    } finally {
      client.close();
    }
  }
}

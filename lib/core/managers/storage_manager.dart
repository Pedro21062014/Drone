import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/flight_log.dart';

class StorageManager {
  static const _logsKey = 'skyfly_flight_logs_v1';
  static const _mediaKey = 'skyfly_captured_media_v1';
  static const _lastLatKey = 'skyfly_last_drone_lat';
  static const _lastLngKey = 'skyfly_last_drone_lng';

  Future<List<FlightLogEntry>> loadFlightLogs() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_logsKey) ?? [];
    return raw
        .map((e) => FlightLogEntry.fromJson(jsonDecode(e) as Map<String, dynamic>))
        .toList();
  }

  Future<void> addFlightLog(FlightLogEntry entry) async {
    final prefs = await SharedPreferences.getInstance();
    final logs = await loadFlightLogs();
    logs.insert(0, entry);
    await prefs.setStringList(
      _logsKey,
      logs.take(50).map((e) => jsonEncode(e.toJson())).toList(),
    );
    await prefs.setDouble(_lastLatKey, entry.lastLatitude);
    await prefs.setDouble(_lastLngKey, entry.lastLongitude);
  }

  Future<List<double>?> loadLastKnownDroneLocation() async {
    final prefs = await SharedPreferences.getInstance();
    final lat = prefs.getDouble(_lastLatKey);
    final lng = prefs.getDouble(_lastLngKey);
    if (lat == null || lng == null) return null;
    return [lat, lng];
  }

  Future<List<CapturedMediaItem>> loadMedia() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_mediaKey) ?? [];
    if (raw.isEmpty) {
      // Seed inicial de demonstração para o Álbum
      final demo = [
        CapturedMediaItem(
          id: 'demo_1',
          title: 'L900_IMG_0001.JPG',
          type: MediaType.photo,
          createdAt: DateTime.now().subtract(const Duration(hours: 3)),
          resolution: '4K',
          isFavorite: true,
        ),
        CapturedMediaItem(
          id: 'demo_2',
          title: 'L900_VID_0002.MP4',
          type: MediaType.video,
          createdAt: DateTime.now().subtract(const Duration(hours: 1)),
          durationSeconds: 100,
          resolution: '1080p 60',
        ),
      ];
      await saveMedia(demo);
      return demo;
    }
    return raw
        .map((e) => CapturedMediaItem.fromJson(jsonDecode(e) as Map<String, dynamic>))
        .toList();
  }

  Future<void> saveMedia(List<CapturedMediaItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _mediaKey,
      items.map((e) => jsonEncode(e.toJson())).toList(),
    );
  }
}

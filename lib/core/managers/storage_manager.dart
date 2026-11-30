import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/flight_log.dart';
import '../protocol/l900_protocol_config.dart';

class StorageManager {
  static const _logsKey = 'skyfly_flight_logs_v1';
  static const _mediaKey = 'skyfly_captured_media_v1';
  static const _lastLatKey = 'skyfly_last_drone_lat';
  static const _lastLngKey = 'skyfly_last_drone_lng';
  static const _learnedEndpointKey = 'skyfly_learned_drone_endpoint_v1';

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

  Future<Directory?> _ensureMediaRootDir() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final root = Directory('${docs.path}/skyfly_media');
      if (!await root.exists()) {
        await root.create(recursive: true);
      }
      return root;
    } catch (_) {
      return null;
    }
  }

  Future<String?> savePhotoBytes(String id, Uint8List jpegBytes) async {
    try {
      final root = await _ensureMediaRootDir();
      if (root == null) return null;
      final file = File('${root.path}/photo_$id.jpg');
      await file.writeAsBytes(jpegBytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  Future<String?> createRecordingDirectory(String id) async {
    try {
      final root = await _ensureMediaRootDir();
      if (root == null) return null;
      final dir = Directory('${root.path}/clip_$id');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir.path;
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteMediaFiles(CapturedMediaItem item) async {
    final path = item.filePath;
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (await f.exists()) {
        await f.delete();
        return;
      }
      final d = Directory(path);
      if (await d.exists()) {
        await d.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<LearnedDroneEndpoint?> loadLearnedEndpoint() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_learnedEndpointKey);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is Map<String, dynamic>) {
        return LearnedDroneEndpoint.fromJson(map);
      }
    } catch (_) {}
    return null;
  }

  Future<void> saveLearnedEndpoint(LearnedDroneEndpoint endpoint) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_learnedEndpointKey, jsonEncode(endpoint.toJson()));
    } catch (_) {}
  }

  Future<void> clearLearnedEndpoint() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_learnedEndpointKey);
    } catch (_) {}
  }
}

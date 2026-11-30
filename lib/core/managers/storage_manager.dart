import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/flight_log.dart';
import '../models/flight_record.dart';
import '../protocol/l900_protocol_config.dart';

class StorageManager {
  static const _logsKey = 'skyfly_flight_logs_v1';
  static const _recordsKey = 'skyfly_flight_record_summaries_v1';
  static const _mediaKey = 'skyfly_captured_media_v1';
  static const _lastLatKey = 'skyfly_last_drone_lat';
  static const _lastLngKey = 'skyfly_last_drone_lng';
  static const _learnedEndpointKey = 'skyfly_learned_drone_endpoint_v1';

  Directory? _overrideDocsDirForTest;

  void setOverrideDocsDirForTest(Directory? dir) {
    _overrideDocsDirForTest = dir;
  }

  Future<Directory?> _docsRoot() async {
    if (_overrideDocsDirForTest != null) {
      if (!await _overrideDocsDirForTest!.exists()) {
        await _overrideDocsDirForTest!.create(recursive: true);
      }
      return _overrideDocsDirForTest;
    }
    try {
      return await getApplicationDocumentsDirectory();
    } catch (_) {
      return null;
    }
  }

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
      final docs = await _docsRoot();
      if (docs == null) return null;
      final root = Directory('${docs.path}/skyfly_media');
      if (!await root.exists()) {
        await root.create(recursive: true);
      }
      return root;
    } catch (_) {
      return null;
    }
  }

  Future<Directory?> _ensureFlightRecordsDir() async {
    try {
      final docs = await _docsRoot();
      if (docs == null) return null;
      final root = Directory('${docs.path}/skyfly_flight_records');
      if (!await root.exists()) {
        await root.create(recursive: true);
      }
      return root;
    } catch (_) {
      return null;
    }
  }

  Future<List<FlightRecordSummary>> loadFlightRecords() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_recordsKey) ?? [];
      return raw
          .map((e) =>
              FlightRecordSummary.fromJson(jsonDecode(e) as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Salva/atualiza um único arquivo JSON contínuo de voo (`flight_{id}.json`)
  /// e atualiza o índice de resumos no `SharedPreferences`.
  Future<FlightRecordSummary> saveFlightRecord(FlightRecord record) async {
    String? path = record.summary.filePath;
    try {
      final dir = await _ensureFlightRecordsDir();
      if (dir != null) {
        final file = File('${dir.path}/flight_${record.summary.id}.json');
        path = file.path;
        final updatedRecord = FlightRecord(
          summary: FlightRecordSummary(
            id: record.summary.id,
            title: record.summary.title,
            startedAt: record.summary.startedAt,
            endedAt: record.summary.endedAt,
            durationSeconds: record.summary.durationSeconds,
            modeName: record.summary.modeName,
            protocolName: record.summary.protocolName,
            endReason: record.summary.endReason,
            maxAltitudeMeters: record.summary.maxAltitudeMeters,
            maxDistanceMeters: record.summary.maxDistanceMeters,
            maxSpeedMs: record.summary.maxSpeedMs,
            minBatteryPercent: record.summary.minBatteryPercent,
            sampleCount: record.summary.sampleCount,
            homeLatitude: record.summary.homeLatitude,
            homeLongitude: record.summary.homeLongitude,
            lastLatitude: record.summary.lastLatitude,
            lastLongitude: record.summary.lastLongitude,
            filePath: path,
          ),
          samples: record.samples,
        );
        await file.writeAsString(jsonEncode(updatedRecord.toJson()), flush: true);
      }
    } catch (_) {}

    final summaryWithPath = FlightRecordSummary(
      id: record.summary.id,
      title: record.summary.title,
      startedAt: record.summary.startedAt,
      endedAt: record.summary.endedAt,
      durationSeconds: record.summary.durationSeconds,
      modeName: record.summary.modeName,
      protocolName: record.summary.protocolName,
      endReason: record.summary.endReason,
      maxAltitudeMeters: record.summary.maxAltitudeMeters,
      maxDistanceMeters: record.summary.maxDistanceMeters,
      maxSpeedMs: record.summary.maxSpeedMs,
      minBatteryPercent: record.summary.minBatteryPercent,
      sampleCount: record.summary.sampleCount,
      homeLatitude: record.summary.homeLatitude,
      homeLongitude: record.summary.homeLongitude,
      lastLatitude: record.summary.lastLatitude,
      lastLongitude: record.summary.lastLongitude,
      filePath: path,
    );

    try {
      final prefs = await SharedPreferences.getInstance();
      final list = await loadFlightRecords();
      list.removeWhere((r) => r.id == summaryWithPath.id);
      list.insert(0, summaryWithPath);
      await prefs.setStringList(
        _recordsKey,
        list.take(100).map((e) => jsonEncode(e.toJson())).toList(),
      );
      await prefs.setDouble(_lastLatKey, summaryWithPath.lastLatitude);
      await prefs.setDouble(_lastLngKey, summaryWithPath.lastLongitude);
    } catch (_) {}

    return summaryWithPath;
  }

  Future<FlightRecord?> loadFlightRecordFull(
    String id, {
    String? filePath,
  }) async {
    try {
      File? file;
      if (filePath != null && filePath.isNotEmpty) {
        file = File(filePath);
      }
      if (file == null || !await file.exists()) {
        final dir = await _ensureFlightRecordsDir();
        if (dir != null) {
          file = File('${dir.path}/flight_$id.json');
        }
      }
      if (file == null || !await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return FlightRecord.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  Future<void> deleteFlightRecord(FlightRecordSummary summary) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = await loadFlightRecords();
      list.removeWhere((r) => r.id == summary.id);
      await prefs.setStringList(
        _recordsKey,
        list.map((e) => jsonEncode(e.toJson())).toList(),
      );
    } catch (_) {}

    try {
      if (summary.filePath != null && summary.filePath!.isNotEmpty) {
        final f = File(summary.filePath!);
        if (await f.exists()) {
          await f.delete();
          return;
        }
      }
      final dir = await _ensureFlightRecordsDir();
      if (dir != null) {
        final f = File('${dir.path}/flight_${summary.id}.json');
        if (await f.exists()) {
          await f.delete();
        }
      }
    } catch (_) {}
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

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:gal/gal.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/flight_log.dart';
import '../models/flight_record.dart';
import '../models/flight_settings.dart';
import '../protocol/l900_protocol_config.dart';
import 'animated_gif_encoder.dart';

class StorageManager {
  static const _logsKey = 'skyfly_flight_logs_v1';
  static const _recordsKey = 'skyfly_flight_record_summaries_v1';
  static const _mediaKey = 'skyfly_captured_media_v1';
  static const _mediaSeededKey = 'skyfly_media_seeded_v1';
  static const _lastLatKey = 'skyfly_last_drone_lat';
  static const _lastLngKey = 'skyfly_last_drone_lng';
  static const _learnedEndpointKey = 'skyfly_learned_drone_endpoint_v1';
  static const _settingsKey = 'skyfly_flight_settings_v1';
  static const _bodyDetectKey = 'skyfly_body_detection_enabled_v1';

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
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_logsKey) ?? [];
      final out = <FlightLogEntry>[];
      for (final e in raw) {
        try {
          final decoded = jsonDecode(e);
          if (decoded is Map<String, dynamic>) {
            out.add(FlightLogEntry.fromJson(decoded));
          }
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  Future<void> addFlightLog(FlightLogEntry entry) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final logs = await loadFlightLogs();
      logs.insert(0, entry);
      await prefs.setStringList(
        _logsKey,
        logs.take(50).map((e) => jsonEncode(e.toJson())).toList(),
      );
      await prefs.setDouble(_lastLatKey, entry.lastLatitude);
      await prefs.setDouble(_lastLngKey, entry.lastLongitude);
    } catch (_) {}
  }

  Future<List<double>?> loadLastKnownDroneLocation() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lat = prefs.getDouble(_lastLatKey);
      final lng = prefs.getDouble(_lastLngKey);
      if (lat == null || lng == null) return null;
      return [lat, lng];
    } catch (_) {
      return null;
    }
  }

  Future<FlightSettings> loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_settingsKey);
      if (raw == null || raw.isEmpty) return const FlightSettings();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return FlightSettings.fromJson(decoded);
      }
    } catch (_) {}
    return const FlightSettings();
  }

  Future<void> saveSettings(FlightSettings settings) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_settingsKey, jsonEncode(settings.toJson()));
    } catch (_) {}
  }

  Future<bool> loadBodyDetectionEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_bodyDetectKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> saveBodyDetectionEnabled(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_bodyDetectKey, enabled);
    } catch (_) {}
  }

  /// Carrega o álbum combinando o manifesto em disco (`Documents/skyfly_media/media_index.json`),
  /// o `SharedPreferences` e varredura direta de arquivos em `skyfly_media/` (recuperando
  /// automaticamente caminhos de sandbox movidos no iOS ou clipes após encerramento brusco).
  Future<List<CapturedMediaItem>> loadMedia() async {
    final mediaRoot = await _ensureMediaRootDir();
    final prefs = await _safePrefs();

    final byId = <String, CapturedMediaItem>{};
    final order = <String>[];

    void ingest(CapturedMediaItem item) {
      if (!byId.containsKey(item.id)) {
        order.add(item.id);
        byId[item.id] = item;
      } else {
        final cur = byId[item.id]!;
        byId[item.id] = cur.copyWith(
          isFavorite: cur.isFavorite || item.isFavorite,
          filePath: (cur.filePath != null && cur.filePath!.isNotEmpty)
              ? cur.filePath
              : item.filePath,
          durationSeconds: item.durationSeconds > cur.durationSeconds
              ? item.durationSeconds
              : cur.durationSeconds,
          frameCount:
              item.frameCount > cur.frameCount ? item.frameCount : cur.frameCount,
        );
      }
    }

    // 1. Lê manifesto persistente em disco (flushed) — fonte principal contra kill do app
    if (mediaRoot != null) {
      final indexFile = File('${mediaRoot.path}/media_index.json');
      if (await indexFile.exists()) {
        try {
          final decoded = jsonDecode(await indexFile.readAsString());
          if (decoded is List) {
            for (final raw in decoded) {
              if (raw is Map<String, dynamic>) {
                try {
                  ingest(CapturedMediaItem.fromJson(raw));
                } catch (_) {}
              } else if (raw is Map) {
                try {
                  ingest(
                    CapturedMediaItem.fromJson(Map<String, dynamic>.from(raw)),
                  );
                } catch (_) {}
              }
            }
          }
        } catch (_) {}
      }
    }

    // 2. Lê SharedPreferences (mescla itens caso algum ainda só esteja lá)
    if (prefs != null) {
      final rawList = prefs.getStringList(_mediaKey) ?? [];
      for (final raw in rawList) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            ingest(CapturedMediaItem.fromJson(decoded));
          }
        } catch (_) {}
      }
    }

    // 3. Cura caminhos absolutos antigos (ex.: UUID de sandbox iOS mudou após update/reinstalação)
    if (mediaRoot != null) {
      for (final id in order) {
        final item = byId[id]!;
        final p = item.filePath;
        if (item.type == MediaType.photo) {
          final currentExists =
              p != null && p.isNotEmpty && await File(p).exists();
          if (!currentExists) {
            final fallback = File('${mediaRoot.path}/photo_$id.jpg');
            if (await fallback.exists()) {
              byId[id] = item.copyWith(filePath: fallback.path);
            }
          }
        } else {
          final currentExists =
              p != null && p.isNotEmpty && await Directory(p).exists();
          if (!currentExists) {
            final fallback = Directory('${mediaRoot.path}/clip_$id');
            if (await fallback.exists()) {
              byId[id] = item.copyWith(filePath: fallback.path);
            }
          }
        }
      }

      // 4. Varredura física da pasta skyfly_media/ para resgatar fotos/clipes órfãos
      try {
        final entries = await mediaRoot.list().toList();
        final recovered = <CapturedMediaItem>[];
        for (final ent in entries) {
          final name = ent.path.split(Platform.pathSeparator).last;
          if (ent is File &&
              name.startsWith('photo_') &&
              name.endsWith('.jpg')) {
            final id = name.substring(6, name.length - 4);
            if (id.isNotEmpty && !byId.containsKey(id)) {
              final stat = await ent.stat();
              recovered.add(CapturedMediaItem(
                id: id,
                title: 'L900_IMG_$id.JPG',
                type: MediaType.photo,
                createdAt: stat.modified,
                resolution: '1080p',
                filePath: ent.path,
              ));
            }
          } else if (ent is Directory && name.startsWith('clip_')) {
            final id = name.substring(5);
            if (id.isNotEmpty && !byId.containsKey(id)) {
              final frames = await ent
                  .list()
                  .where((f) => f is File && f.path.endsWith('.jpg'))
                  .toList();
              if (frames.isNotEmpty) {
                final stat = await ent.stat();
                recovered.add(CapturedMediaItem(
                  id: id,
                  title: 'L900_VID_$id.CLIP',
                  type: MediaType.video,
                  createdAt: stat.modified,
                  durationSeconds: (frames.length / 10).ceil().clamp(1, 36000),
                  resolution: '1080p',
                  filePath: ent.path,
                  frameCount: frames.length,
                ));
              }
            }
          }
        }
        recovered.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        for (final r in recovered) {
          order.insert(0, r.id);
          byId[r.id] = r;
        }
      } catch (_) {}
    }

    final merged = order.map((id) => byId[id]!).toList();

    // 5. Seed inicial apenas em instalação virgem (nunca sobrescreve mídia real ou exclusão explícita)
    final alreadySeeded = await _isMediaSeeded(prefs, mediaRoot);
    if (merged.isEmpty && !alreadySeeded) {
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

    if (merged.isNotEmpty) {
      await saveMedia(merged);
    }
    return merged;
  }

  Future<SharedPreferences?> _safePrefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _isMediaSeeded(
    SharedPreferences? prefs,
    Directory? mediaRoot,
  ) async {
    if (prefs?.getBool(_mediaSeededKey) == true) return true;
    if (mediaRoot != null) {
      final flag = File('${mediaRoot.path}/media_seeded.flag');
      if (await flag.exists()) return true;
    }
    return false;
  }

  Future<void> saveMedia(List<CapturedMediaItem> items) async {
    try {
      final prefs = await _safePrefs();
      if (prefs != null) {
        await prefs.setStringList(
          _mediaKey,
          items.map((e) => jsonEncode(e.toJson())).toList(),
        );
        await prefs.setBool(_mediaSeededKey, true);
      }
    } catch (_) {}

    try {
      final mediaRoot = await _ensureMediaRootDir();
      if (mediaRoot != null) {
        final flag = File('${mediaRoot.path}/media_seeded.flag');
        if (!await flag.exists()) {
          await flag.writeAsString('1', flush: true);
        }
        final payload = jsonEncode(items.map((e) => e.toJson()).toList());
        final tmpFile = File('${mediaRoot.path}/media_index.json.tmp');
        final indexFile = File('${mediaRoot.path}/media_index.json');
        await tmpFile.writeAsString(payload, flush: true);
        await tmpFile.rename(indexFile.path);
      }
    } catch (_) {}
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

  List<FlightRecordSummary> _decodeSummaryList(SharedPreferences? prefs) {
    final raw = prefs?.getStringList(_recordsKey) ?? [];
    final out = <FlightRecordSummary>[];
    for (final e in raw) {
      try {
        final decoded = jsonDecode(e);
        if (decoded is Map<String, dynamic>) {
          out.add(FlightRecordSummary.fromJson(decoded));
        }
      } catch (_) {}
    }
    return out;
  }

  Future<List<FlightRecordSummary>> loadFlightRecords() async {
    final dir = await _ensureFlightRecordsDir();
    final prefs = await _safePrefs();
    final byId = <String, FlightRecordSummary>{};
    final order = <String>[];

    for (final s in _decodeSummaryList(prefs)) {
      String? resolvedPath = s.filePath;
      if (dir != null) {
        final candidate = File('${dir.path}/flight_${s.id}.json');
        if (resolvedPath == null || !await File(resolvedPath).exists()) {
          if (await candidate.exists()) {
            resolvedPath = candidate.path;
          }
        }
      }
      var cur = s.copyWith(filePath: resolvedPath);
      if ((cur.flightEnvironmentMode.isEmpty ||
              (cur.maxSatellites == 0 && cur.sampleCount > 0)) &&
          resolvedPath != null) {
        final full = await loadFlightRecordFull(cur.id, filePath: resolvedPath);
        if (full != null && full.samples.isNotEmpty) {
          cur = full.enrichedSummary().copyWith(filePath: resolvedPath);
        }
      }
      if (!byId.containsKey(cur.id)) {
        order.add(cur.id);
        byId[cur.id] = cur;
      }
    }

    // Recupera gravações no disco caso o SharedPreferences tenha sido perdido
    if (dir != null) {
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : '';
          if (!name.startsWith('flight_') || !name.endsWith('.json')) continue;
          try {
            final decoded = jsonDecode(await entity.readAsString());
            if (decoded is Map<String, dynamic>) {
              final rec = FlightRecord.fromJson(decoded);
              final enriched =
                  rec.enrichedSummary().copyWith(filePath: entity.path);
              if (!byId.containsKey(enriched.id)) {
                order.add(enriched.id);
                byId[enriched.id] = enriched;
              }
            }
          } catch (_) {}
        }
      } catch (_) {}
    }

    final result = order.map((id) => byId[id]!).toList()
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return result;
  }

  /// Salva/atualiza um único arquivo JSON contínuo de voo (`flight_{id}.json`)
  /// de forma atômica e atualiza o índice de resumos no `SharedPreferences`.
  Future<FlightRecordSummary> saveFlightRecord(FlightRecord record) async {
    final baseSummary = record.samples.isNotEmpty
        ? record.enrichedSummary()
        : record.summary;
    String? path = baseSummary.filePath;
    try {
      final dir = await _ensureFlightRecordsDir();
      if (dir != null) {
        final file = File('${dir.path}/flight_${baseSummary.id}.json');
        final tmpFile = File('${dir.path}/flight_${baseSummary.id}.json.tmp');
        path = file.path;
        final updatedRecord = FlightRecord(
          summary: baseSummary.copyWith(filePath: path),
          samples: record.samples,
        );
        await tmpFile.writeAsString(jsonEncode(updatedRecord.toJson()), flush: true);
        await tmpFile.rename(file.path);
      }
    } catch (_) {}

    final summaryWithPath = baseSummary.copyWith(filePath: path);

    try {
      final prefs = await _safePrefs();
      if (prefs != null) {
        final list = _decodeSummaryList(prefs);
        list.removeWhere((r) => r.id == summaryWithPath.id);
        list.insert(0, summaryWithPath);
        await prefs.setStringList(
          _recordsKey,
          list.take(100).map((e) => jsonEncode(e.toJson())).toList(),
        );
        await prefs.setDouble(_lastLatKey, summaryWithPath.lastLatitude);
        await prefs.setDouble(_lastLngKey, summaryWithPath.lastLongitude);
      }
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

  Future<void> saveRecordingFrame(
    String dirPath,
    int seqNumber,
    Uint8List jpegBytes,
  ) async {
    try {
      final seq = seqNumber.toString().padLeft(6, '0');
      final file = File('$dirPath/frame_$seq.jpg');
      await file.writeAsBytes(jpegBytes, flush: true);
    } catch (_) {}
  }

  /// Resultado da exportação para o app Fotos/Fotos do iOS ou galeria Android.
  Future<GalleryExportResult> exportMediaToGallery(
    CapturedMediaItem item, {
    int maxVideoFrames = 240,
  }) async {
    try {
      if (item.filePath == null || item.filePath!.isEmpty) {
        return const GalleryExportResult(
          ok: false,
          message: 'Esta mídia não tem arquivo no aparelho.',
        );
      }

      var granted = await Gal.hasPermission();
      if (!granted) {
        granted = await Gal.requestPermission();
      }
      if (!granted) {
        return const GalleryExportResult(
          ok: false,
          message:
              'Permissão de Fotos negada. Libere em Ajustes → SkyFly L900 → Fotos.',
        );
      }

      if (item.type == MediaType.photo) {
        final src = File(item.filePath!);
        if (!await src.exists()) {
          return const GalleryExportResult(
            ok: false,
            message: 'Arquivo da foto não encontrado no aparelho.',
          );
        }
        await Gal.putImage(item.filePath!, album: 'SkyFly L900');
        return const GalleryExportResult(
          ok: true,
          message: 'Foto salva no app Fotos.',
        );
      }

      // Vídeo: os clipes do L900 são gravados como sequência de JPEGs.
      // Remontamos um GIF animado (wave-0..N) e salvamos em Fotos/Galeria —
      // mesma animação exibida no app, sem depender de ffmpeg/MediaCodec.
      final dir = Directory(item.filePath!);
      if (!await dir.exists()) {
        return const GalleryExportResult(
          ok: false,
          message: 'Pasta do vídeo não encontrada no aparelho.',
        );
      }
      final frames = (await dir
              .list()
              .where((e) => e is File && e.path.endsWith('.jpg'))
              .toList())
          .cast<File>()
        ..sort((a, b) => a.path.compareTo(b.path));
      if (frames.isEmpty) {
        return const GalleryExportResult(
          ok: false,
          message: 'O clipe não recebeu quadros da câmera para exportar.',
        );
      }

      final gifBytes = await buildAnimatedGifFromClip(item, maxFrames: 90);
      if (gifBytes != null && gifBytes.isNotEmpty) {
        final root = await _mediaRootDirOrTemp();
        final outPath = '${root.path}/skyfly_clip_${item.id}.gif';
        await File(outPath).writeAsBytes(gifBytes, flush: true);
        await Gal.putVideo(outPath, album: 'SkyFly L900');
        return const GalleryExportResult(
          ok: true,
          message: 'Clipe salvo em Fotos/Galeria como GIF animado.',
        );
      }

      await Gal.putImage(frames.first.path, album: 'SkyFly L900');
      return const GalleryExportResult(
        ok: false,
        message:
            'Não foi possível montar o clipe animado. A capa do vídeo foi salva em Fotos.',
      );
    } catch (e) {
      return GalleryExportResult(ok: false, message: 'Falha ao salvar: $e');
    }
  }

  /// Salva um vídeo já codificado (GIF animado do voo) no app Fotos/Galeria.
  ///
  /// [fileName] deve terminar em `.gif`. Devolve o resultado com a mensagem
  /// exibida ao piloto.
  Future<GalleryExportResult> exportVideoBytesToGallery(
    Uint8List bytes, {
    required String fileName,
  }) async {
    try {
      if (bytes.isEmpty) {
        return const GalleryExportResult(
          ok: false,
          message: 'O vídeo saiu vazio. Tente gerar novamente.',
        );
      }
      var granted = await Gal.hasPermission();
      if (!granted) {
        granted = await Gal.requestPermission();
      }
      if (!granted) {
        return const GalleryExportResult(
          ok: false,
          message:
              'Permissão de Fotos negada. Libere em Ajustes → SkyFly L900 → Fotos.',
        );
      }
      final root = await _mediaRootDirOrTemp();
      final safeName = fileName.toLowerCase().endsWith('.gif')
          ? fileName
          : '$fileName.gif';
      final outPath = '${root.path}/$safeName';
      await File(outPath).writeAsBytes(bytes, flush: true);
      await Gal.putVideo(outPath, album: 'SkyFly L900');
      return const GalleryExportResult(
        ok: true,
        message: 'Vídeo salvo em Fotos/Galeria (álbum SkyFly L900).',
      );
    } catch (e) {
      return GalleryExportResult(ok: false, message: 'Falha ao salvar: $e');
    }
  }

  /// Monta o GIF animado de um clipe (exposto para testes).
  Future<Uint8List?> buildAnimatedGifFromClip(
    CapturedMediaItem item, {
    int maxFrames = 90,
    int targetWidth = 480,
  }) async {
    try {
      final path = item.filePath;
      if (path == null || path.isEmpty) return null;
      final frames = _resolveClipFrames(Directory(path));
      if (frames.isEmpty) return null;

      final step = frames.length > maxFrames ? (frames.length / maxFrames).ceil() : 1;
      final decoded = <img.Image>[];
      for (int i = 0; i < frames.length && decoded.length < maxFrames; i += step) {
        try {
          final bytes = await frames[i].readAsBytes();
          final im = img.decodeJpg(bytes) ?? img.decodeImage(bytes);
          if (im == null) continue;
          final w = im.width > targetWidth
              ? targetWidth
              : (im.width.isEven ? im.width : im.width - 1);
          final h = (im.height * (w / im.width)).round();
          decoded.add(img.copyResize(im, width: w, height: h.isEven ? h : h - 1));
        } catch (_) {}
      }
      if (decoded.isEmpty) return null;
      final w = decoded.first.width;
      final h = decoded.first.height;

      final rgbaFrames = <Uint8List>[];
      for (final im in decoded) {
        final rgba = im.convert(numChannels: 4);
        rgbaFrames.add(rgba.getBytes(order: img.ChannelOrder.rgba));
      }
      return AnimatedGifEncoder.encode(
        frames: rgbaFrames,
        width: w,
        height: h,
        delayCentiseconds: 6,
      );
    } catch (_) {
      return null;
    }
  }

  static List<File> _resolveClipFrames(Directory dir) {
    if (!dir.existsSync()) return const [];
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  Future<Directory> _mediaRootDirOrTemp() async {
    try {
      final root = await _ensureMediaRootDir();
      if (root != null) return root;
    } catch (_) {}
    return Directory.systemTemp;
  }

  Future<void> deleteMediaFiles(CapturedMediaItem item) async {
    try {
      final root = await _ensureMediaRootDir();
      final candidates = <String>[
        if (item.filePath != null && item.filePath!.isNotEmpty) item.filePath!,
        if (root != null && item.type == MediaType.photo)
          '${root.path}/photo_${item.id}.jpg',
        if (root != null && item.type == MediaType.video)
          '${root.path}/clip_${item.id}',
      ];
      for (final path in candidates) {
        final f = File(path);
        if (await f.exists()) {
          await f.delete();
        }
        final d = Directory(path);
        if (await d.exists()) {
          await d.delete(recursive: true);
        }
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

class GalleryExportResult {
  final bool ok;
  final String message;

  const GalleryExportResult({required this.ok, required this.message});
}

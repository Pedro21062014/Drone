import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../models/flight_record.dart';
import 'animated_gif_encoder.dart';
import 'offline_map_cache_manager.dart';
import 'offline_tile_sniffer.dart';

/// Resultado da renderização do vídeo de um voo.
class FlightReplayVideoResult {
  final bool ok;
  final String message;
  final Uint8List? bytes;
  final int frameCount;

  const FlightReplayVideoResult({
    required this.ok,
    required this.message,
    this.bytes,
    this.frameCount = 0,
  });
}

/// Gera um **vídeo do voo** (GIF animado, formato que o app Fotos/Galeria
/// reproduz sem ffmpeg) mostrando o mapa de satélite com a trajetória do drone
/// sendo desenhada ao longo do tempo.
///
/// Estratégia de custo: o mapa (tiles) é desenhado UMA única vez em um
/// `ui.Image` de fundo; cada quadro apenas recompõe o fundo + o caminho já
/// percorrido + a posição do drone + a faixa de telemetria. Assim 90 quadros
/// cabem em poucos segundos de processamento no celular.
class FlightReplayVideoExporter {
  FlightReplayVideoExporter._();

  static const int frameWidth = 420;
  static const int frameHeight = 748;
  static const int frameCount = 90;
  static const int delayCentiseconds = 8; // ~12,5 quadros por segundo

  /// Monta o vídeo do voo a partir do registro completo.
  ///
  /// [onProgress] recebe 0.0 → 1.0 para a barra de progresso da tela.
  static Future<FlightReplayVideoResult> render(
    FlightRecord record, {
    void Function(double progress, String stage)? onProgress,
    int width = frameWidth,
    int height = frameHeight,
    int frames = frameCount,
  }) async {
    final samples = record.samples;
    if (samples.length < 2) {
      return const FlightReplayVideoResult(
        ok: false,
        message: 'Este voo não tem amostras suficientes para gerar o vídeo.',
      );
    }

    final gpsSamples =
        samples.where((s) => s.latitude.abs() > 0.0001 || s.longitude.abs() > 0.0001);
    if (gpsSamples.isEmpty) {
      return const FlightReplayVideoResult(
        ok: false,
        message:
            'Este voo não tem coordenadas de GPS (voo indoor). Sem caminho para desenhar.',
      );
    }

    onProgress?.call(0.02, 'Calculando o enquadramento do caminho…');

    final points = gpsSamples
        .map((s) => _GeoPoint(s.latitude, s.longitude))
        .toList(growable: false);
    final bounds = _GeoBounds.fromPoints(points);
    final view = _pickView(bounds, width, height);

    onProgress?.call(0.06, 'Baixando as imagens do mapa…');

    // ---- 1. Fundo do mapa (uma única vez) ----
    final base = await _buildBaseMap(view, width, height,
        onProgress: (p) => onProgress?.call(0.06 + p * 0.34, 'Baixando as imagens do mapa…'));

    onProgress?.call(0.42, 'Desenhando o caminho do drone…');

    // ---- 2. Posições em pixels de cada amostra ----
    final pathPx = <ui.Offset>[];
    final samplePx = <int, ui.Offset>{};
    for (int i = 0; i < samples.length; i++) {
      final s = samples[i];
      if (s.latitude.abs() <= 0.0001 && s.longitude.abs() <= 0.0001) continue;
      final px = view.toPixel(_GeoPoint(s.latitude, s.longitude), width, height);
      samplePx[i] = px;
      pathPx.add(px);
    }

    // Índice de amostra → quadro (tempo normalizado pelo elapsedMs).
    final totalMs = samples.last.elapsedMs <= 0 ? 1 : samples.last.elapsedMs;

    // ---- 3. Quadros ----
    final rgbaFrames = <Uint8List>[];
    for (int f = 0; f < frames; f++) {
      final tMs = (totalMs * (f / (frames - 1))).round();
      int idx = 0;
      for (int i = 0; i < samples.length; i++) {
        if (samples[i].elapsedMs <= tMs) {
          idx = i;
        } else {
          break;
        }
      }
      final frameBytes = await _paintFrame(
        base: base,
        samples: samples,
        sampleIndex: idx,
        tMs: tMs,
        totalMs: totalMs,
        samplePx: samplePx,
        pathPx: pathPx,
        record: record,
        width: width,
        height: height,
      );
      rgbaFrames.add(frameBytes);
      if (f % 8 == 0) {
        onProgress?.call(
          0.45 + (f / frames) * 0.45,
          'Desenhando o caminho do drone…',
        );
        await Future<void>.delayed(Duration.zero);
      }
    }

    onProgress?.call(0.92, 'Codificando o vídeo…');
    await Future<void>.delayed(Duration.zero);

    final gif = AnimatedGifEncoder.encode(
      frames: rgbaFrames,
      width: width,
      height: height,
      delayCentiseconds: delayCentiseconds,
    );

    base.dispose();
    onProgress?.call(1.0, 'Vídeo pronto');

    final mb = (gif.length / (1024 * 1024)).toStringAsFixed(1);
    return FlightReplayVideoResult(
      ok: true,
      message: 'Vídeo do voo gerado ($frames quadros, $mb MB).',
      bytes: gif,
      frameCount: frames,
    );
  }

  // ================= MAPA DE FUNDO =================

  static Future<ui.Image> _buildBaseMap(
    _MapView view,
    int width,
    int height, {
    void Function(double progress)? onProgress,
  }) async {
    final tiles = view.tilesFor(width, height);
    final total = tiles.isEmpty ? 1 : tiles.length;

    // Downloads em paralelo (4 por vez) para o mapa não travar num único tile
    // lento. O prazo TOTAL é curto: se a rede estiver ruim, o vídeo é gerado
    // só com a grade escura + caminho, que continua legível.
    final bytesByTile = <String, Uint8List?>{};
    int done = 0;
    final deadline = DateTime.now().add(const Duration(seconds: 14));

    for (int i = 0; i < tiles.length; i += 4) {
      if (DateTime.now().isAfter(deadline)) break;
      final batch = tiles.skip(i).take(4).toList();
      final results = await Future.wait(batch.map((t) async {
        try {
          return await _fetchTile(t.z, t.x, t.y)
              .timeout(const Duration(seconds: 7), onTimeout: () => null);
        } catch (_) {
          return null;
        }
      }));
      for (int k = 0; k < batch.length; k++) {
        bytesByTile[batch[k].key] = results[k];
      }
      done += batch.length;
      onProgress?.call((done / total).clamp(0.0, 1.0));
    }

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final bg = Paint()..color = const ui.Color(0xFF10151D);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      bg,
    );

    // Grade discreta: mesmo sem internet o vídeo mostra o deslocamento.
    final gridPaint = Paint()
      ..color = const ui.Color(0x14FFFFFF)
      ..strokeWidth = 1;
    for (double x = 0; x < width; x += 40) {
      canvas.drawLine(ui.Offset(x, 0), ui.Offset(x, height.toDouble()), gridPaint);
    }
    for (double y = 0; y < height; y += 40) {
      canvas.drawLine(ui.Offset(0, y), ui.Offset(width.toDouble(), y), gridPaint);
    }

    final imgPaint = Paint()..filterQuality = FilterQuality.low;
    for (final tile in tiles) {
      final bytes = bytesByTile[tile.key];
      if (bytes == null) continue;
      try {
        final codec = await ui.instantiateImageCodec(bytes);
        final frameInfo = await codec.getNextFrame();
        final image = frameInfo.image;
        final topLeft = view.tileTopLeft(tile.z, tile.x, tile.y, width, height);
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          Rect.fromLTWH(
            topLeft.dx,
            topLeft.dy,
            _MapView.tileSize.toDouble(),
            _MapView.tileSize.toDouble(),
          ),
          imgPaint,
        );
        image.dispose();
        codec.dispose();
      } catch (_) {}
    }

    // Vinheta/escurecimento sutil nas bordas para o texto ficar legível.
    final shade = Paint()
      ..shader = ui.Gradient.linear(
        const ui.Offset(0, 0),
        ui.Offset(0, height.toDouble()),
        const [
          ui.Color(0xB3000000),
          ui.Color(0x00000000),
          ui.Color(0x00000000),
          ui.Color(0xE6000000),
        ],
        const [0.0, 0.12, 0.66, 1.0],
      );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      shade,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    return image;
  }

  /// Lê o tile do cache em disco; se não existir, baixa. Rejeita os cartões
  /// "Map data not yet available" e tenta o nível de zoom acima.
  static Future<Uint8List?> _fetchTile(int z, int x, int y) async {
    final mgr = OfflineMapCacheManager.instance;

    // 1. Cache em disco (exato).
    try {
      final f = await mgr.tileFileFor(
          OfflineMapCacheManager.satelliteLayerKey, z, x, y);
      if (f != null && await f.exists()) {
        final bytes = await f.readAsBytes();
        if (bytes.length > 64 && !OfflineTileSniffer.isPlaceholderCard(bytes)) {
          return bytes;
        }
      }
    } catch (_) {}

    // 2. Parente em cache (imagem real de um zoom mais afastado).
    try {
      final hit = await mgr.lookupCachedTileOrParent(
        OfflineMapCacheManager.satelliteLayerKey,
        z,
        x,
        y,
        allowParent: true,
        allowCrossLayer: true,
      );
      if (hit != null && !hit.placeholder) {
        return await _cropOrReturn(hit);
      }
    } catch (_) {}

    // 3. Rede exata.
    final url = OfflineMapCacheManager.tileUrl(
        OfflineMapCacheManager.satelliteLayerKey, z, x, y);
    final downloaded = await _httpGet(url);
    if (downloaded != null && !OfflineTileSniffer.isPlaceholderCard(downloaded)) {
      return downloaded;
    }

    // 4. Rede no nível acima (o que o satélite realmente tem).
    for (int dz = 1; dz <= 2; dz++) {
      final pz = z - dz;
      if (pz < 1) break;
      final parentUrl = OfflineMapCacheManager.tileUrl(
          OfflineMapCacheManager.satelliteLayerKey, pz, x >> dz, y >> dz);
      final bytes = await _httpGet(parentUrl);
      if (bytes != null && !OfflineTileSniffer.isPlaceholderCard(bytes)) {
        return bytes;
      }
    }
    return null;
  }

  static Future<Uint8List?> _cropOrReturn(CachedTileLookupResult hit) async {
    if (hit.isExact) return hit.bytes;
    try {
      final codec = await ui.instantiateImageCodec(hit.bytes);
      final frameInfo = await codec.getNextFrame();
      final parent = frameInfo.image;
      final sub = 1 << hit.dz;
      final srcW = parent.width / sub;
      final srcH = parent.height / sub;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        parent,
        Rect.fromLTWH(hit.subX * srcW, hit.subY * srcH, srcW, srcH),
        const Rect.fromLTWH(0, 0, 256, 256),
        Paint()..filterQuality = FilterQuality.low,
      );
      final picture = recorder.endRecording();
      final out = await picture.toImage(256, 256);
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      parent.dispose();
      out.dispose();
      picture.dispose();
      codec.dispose();
      return data?.buffer.asUint8List();
    } catch (_) {
      return hit.bytes;
    }
  }

  static Future<Uint8List?> _httpGet(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, 'com.skyfly.l900/1.0.28');
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      final bytes = await res.fold<BytesBuilder>(
        BytesBuilder(copy: false),
        (b, chunk) => b..add(chunk),
      );
      final out = bytes.takeBytes();
      return out.length > 64 ? out : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // ================= QUADRO =================

  static Future<Uint8List> _paintFrame({
    required ui.Image base,
    required List<FlightSample> samples,
    required int sampleIndex,
    required int tMs,
    required int totalMs,
    required Map<int, ui.Offset> samplePx,
    required List<ui.Offset> pathPx,
    required FlightRecord record,
    required int width,
    required int height,
  }) async {
    final w = width.toDouble();
    final h = height.toDouble();
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    canvas.drawImage(base, ui.Offset.zero, Paint());

    // Caminho completo bem apagado.
    if (pathPx.length >= 2) {
      final full = ui.Path()..moveTo(pathPx.first.dx, pathPx.first.dy);
      for (final p in pathPx.skip(1)) {
        full.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        full,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..color = const ui.Color(0x66FFFFFF),
      );
    }

    // Caminho já percorrido, verde (igual ao replay da tela).
    final done = <ui.Offset>[];
    for (int i = 0; i <= sampleIndex; i++) {
      final p = samplePx[i];
      if (p != null) done.add(p);
    }
    if (done.length >= 2) {
      final trail = ui.Path()..moveTo(done.first.dx, done.first.dy);
      for (final p in done.skip(1)) {
        trail.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        trail,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5.0
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = const ui.Color(0xFF00E676),
      );
    }


    // Drone.
    final dronePx = samplePx[sampleIndex];
    if (dronePx != null) {
      canvas.drawCircle(
        dronePx,
        13,
        Paint()..color = const ui.Color(0x55007AFF),
      );
      canvas.drawCircle(
        dronePx,
        7,
        Paint()..color = const ui.Color(0xFF2F80ED),
      );
      canvas.drawCircle(
        dronePx,
        7,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = const ui.Color(0xFFFFFFFF),
      );
    }

    // ---- Faixa de telemetria (topo) ----
    final s = samples[sampleIndex.clamp(0, samples.length - 1)];
    final summary = record.enrichedSummary();
    final banner = RRect.fromRectAndRadius(
      Rect.fromLTWH(12, 12, w - 24, 62),
      const Radius.circular(12),
    );
    canvas.drawRRect(banner, Paint()..color = const ui.Color(0xD9101722));
    canvas.drawRRect(
      banner,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const ui.Color(0x5534C759),
    );

    _text(canvas, 'SKYFLY L900 • VÍDEO DO VOO', const ui.Offset(24, 20), 12,
        const ui.Color(0xFF9FB3C8), bold: true);
    final tempoLabel = _mmss(tMs);
    _text(canvas, 'T $tempoLabel   ALT ${s.altitudeMeters.toStringAsFixed(1)} m'
        '   DIST ${s.distanceToHomeMeters.toStringAsFixed(0)} m',
        const ui.Offset(24, 38), 14, const ui.Color(0xFFFFFFFF), bold: true);
    _text(canvas,
        'BAT ${s.batteryPercent.round()}%   ${s.satellites} STS'
        '   VENTO ${s.windSpeedMs.toStringAsFixed(1)} m/s'
        '   ${s.flightModeLabel.isEmpty ? (s.gpsModeEnabled ? 'GPS' : 'INDOOR') : s.flightModeLabel}',
        const ui.Offset(24, 56), 10.5, const ui.Color(0xFF8FA3B8));

    // ---- Faixa inferior: resumo do voo ----
    final barTop = h - 92;
    canvas.drawRect(
      Rect.fromLTWH(0, barTop, w, 92),
      Paint()..color = const ui.Color(0xE60B1017),
    );
    _text(canvas, summary.title, ui.Offset(16, barTop + 12), 12.5,
        const ui.Color(0xFFFFFFFF), bold: true);
    _text(
      canvas,
      'Alt máx ${summary.maxAltitudeMeters.toStringAsFixed(0)} m  •  '
      'Dist máx ${summary.maxDistanceMeters.toStringAsFixed(0)} m  •  '
      'Vel máx ${summary.maxSpeedMs.toStringAsFixed(1)} m/s',
      ui.Offset(16, barTop + 30),
      10.5,
      const ui.Color(0xFF9FB3C8),
    );
    _text(
      canvas,
      '${summary.resolvedEnvironmentLabel}  •  ${summary.sampleCount} pontos  •  '
      '${summary.durationSeconds}s  •  vento máx ${summary.maxWindMs.toStringAsFixed(1)} m/s',
      ui.Offset(16, barTop + 46),
      10.5,
      const ui.Color(0xFF7E91A6),
    );
    // Barra de progresso do tempo.
    final progress = totalMs <= 0 ? 0.0 : (tMs / totalMs).clamp(0.0, 1.0);
    canvas.drawRect(
      Rect.fromLTWH(16, h - 26, w - 32, 5),
      Paint()..color = const ui.Color(0x33FFFFFF),
    );
    canvas.drawRect(
      Rect.fromLTWH(16, h - 26, (w - 32) * progress, 5),
      Paint()..color = const ui.Color(0xFF34C759),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    picture.dispose();
    return data!.buffer.asUint8List();
  }

  static void _text(
    ui.Canvas canvas,
    String text,
    ui.Offset at,
    double size,
    ui.Color color, {
    bool bold = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 420 - at.dx * 2);
    tp.paint(canvas, at);
    tp.dispose();
  }

  static String _mmss(int ms) {
    final totalSec = (ms / 1000).round().clamp(0, 86400);
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  // ================= PROJEÇÃO / ENQUADRAMENTO =================

  /// Escolhe o zoom em que o caminho inteiro cabe no quadro com folga.
  static _MapView _pickView(_GeoBounds bounds, int width, int height) {
    final center = bounds.center;
    for (int z = 19; z >= 11; z--) {
      final view = _MapView(centerLat: center.lat, centerLng: center.lng, zoom: z);
      final a = view.toPixel(_GeoPoint(bounds.minLat, bounds.minLng), width, height);
      final b = view.toPixel(_GeoPoint(bounds.maxLat, bounds.maxLng), width, height);
      final spanX = (a.dx - b.dx).abs();
      final spanY = (a.dy - b.dy).abs();
      final fits = spanX <= width * 0.84 && spanY <= height * 0.62;
      if (fits || z == 11) return view;
    }
    return _MapView(centerLat: center.lat, centerLng: center.lng, zoom: 16);
  }
}

class _GeoPoint {
  final double lat;
  final double lng;
  const _GeoPoint(this.lat, this.lng);
}

class _GeoBounds {
  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;

  const _GeoBounds(this.minLat, this.maxLat, this.minLng, this.maxLng);

  _GeoPoint get center => _GeoPoint(
        (minLat + maxLat) / 2.0,
        (minLng + maxLng) / 2.0,
      );

  factory _GeoBounds.fromPoints(List<_GeoPoint> points) {
    double minLat = points.first.lat, maxLat = points.first.lat;
    double minLng = points.first.lng, maxLng = points.first.lng;
    for (final p in points) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lng < minLng) minLng = p.lng;
      if (p.lng > maxLng) maxLng = p.lng;
    }
    // Folga mínima para voos quase parados (pairado) não ficarem no zoom máximo.
    const minSpan = 0.00035; // ~40 m
    if ((maxLat - minLat).abs() < minSpan) {
      final c = (minLat + maxLat) / 2.0;
      minLat = c - minSpan;
      maxLat = c + minSpan;
    }
    if ((maxLng - minLng).abs() < minSpan) {
      final c = (minLng + maxLng) / 2.0;
      minLng = c - minSpan;
      maxLng = c + minSpan;
    }
    return _GeoBounds(minLat, maxLat, minLng, maxLng);
  }
}

class _MapView {
  final double centerLat;
  final double centerLng;
  final int zoom;
  static const int tileSize = 256;

  const _MapView({
    required this.centerLat,
    required this.centerLng,
    required this.zoom,
  });

  /// Pixels globais (Web Mercator) de um ponto no zoom atual.
  ui.Offset globalPixel(_GeoPoint p) {
    final n = (1 << zoom) * tileSize.toDouble();
    final x = ((p.lng + 180.0) / 360.0) * n;
    final latRad = p.lat.clamp(-85.0, 85.0) * math.pi / 180.0;
    final y = (1.0 -
            math.log(math.tan(latRad) + 1.0 / math.cos(latRad)) / math.pi) /
        2.0 *
        n;
    return ui.Offset(x, y);
  }

  /// Converte um ponto para coordenadas DENTRO do quadro.
  ui.Offset toPixel(_GeoPoint p, int width, int height) {
    final center = globalPixel(_GeoPoint(centerLat, centerLng));
    final g = globalPixel(p);
    return ui.Offset(
      g.dx - center.dx + width / 2.0,
      g.dy - center.dy + height / 2.0,
    );
  }

  ui.Offset tileTopLeft(int z, int x, int y, int width, int height) {
    final center = globalPixel(_GeoPoint(centerLat, centerLng));
    final tx = x * tileSize.toDouble();
    final ty = y * tileSize.toDouble();
    return ui.Offset(
      tx - center.dx + width / 2.0,
      ty - center.dy + height / 2.0,
    );
  }

  /// Tiles necessários para cobrir o quadro (com 1 de margem).
  List<_TileCoord> tilesFor(int width, int height) {
    final center = globalPixel(_GeoPoint(centerLat, centerLng));
    final left = center.dx - width / 2.0;
    final top = center.dy - height / 2.0;
    final right = center.dx + width / 2.0;
    final bottom = center.dy + height / 2.0;
    final x0 = (left / tileSize).floor() - 0;
    final x1 = (right / tileSize).floor() + 0;
    final y0 = (top / tileSize).floor() - 0;
    final y1 = (bottom / tileSize).floor() + 0;
    final maxIndex = (1 << zoom) - 1;
    final out = <_TileCoord>[];
    for (int x = x0; x <= x1; x++) {
      for (int y = y0; y <= y1; y++) {
        if (x < 0 || y < 0 || x > maxIndex || y > maxIndex) continue;
        out.add(_TileCoord(zoom, x, y));
        if (out.length >= 60) return out;
      }
    }
    return out;
  }
}

class _TileCoord {
  final int z;
  final int x;
  final int y;
  const _TileCoord(this.z, this.x, this.y);

  String get key => '$z/$x/$y';
}

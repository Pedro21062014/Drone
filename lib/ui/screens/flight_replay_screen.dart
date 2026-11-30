import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/managers/offline_map_cache_manager.dart';
import '../../core/models/flight_record.dart';
import '../../core/theme/dji_theme.dart';

/// Tela de Replay em estilo de vídeo para um único JSON de voo gravado:
/// - Mapa satélite offline-first com trajetória completa + caminho percorrido + posição/proa do drone
/// - Barra de telemetria em tempo real sincronizada com a linha do tempo
/// - Controles estilo player de vídeo: Play/Pause, -5s, +5s, velocidade (1x/2x/4x/8x), slider scrubber e exclusão.
class FlightReplayScreen extends StatefulWidget {
  final FlightRecordSummary summary;

  const FlightReplayScreen({super.key, required this.summary});

  @override
  State<FlightReplayScreen> createState() => _FlightReplayScreenState();
}

class _FlightReplayScreenState extends State<FlightReplayScreen> {
  final MapController _mapController = MapController();
  FlightRecord? _record;
  bool _loading = true;
  bool _satellite = true;
  bool _followDrone = true;
  bool _playing = true;
  double _speed = 1.0;
  int _sampleIndex = 0;
  Timer? _playTimer;

  @override
  void initState() {
    super.initState();
    _loadRecord();
  }

  @override
  void dispose() {
    _playTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadRecord() async {
    final rec = await context
        .read<DroneController>()
        .loadFullFlightRecord(widget.summary);
    if (!mounted) return;
    setState(() {
      _record = rec;
      _loading = false;
      _playing = rec != null && rec.samples.length > 1;
    });
    if (_playing) _restartTimer();
  }

  void _restartTimer() {
    _playTimer?.cancel();
    if (!_playing || _record == null || _record!.samples.length <= 1) return;

    // Intervalo base ~250 ms (4 Hz) escalado pela velocidade (1x..8x)
    final periodMs = (250 / _speed).round().clamp(24, 500);
    _playTimer = Timer.periodic(Duration(milliseconds: periodMs), (_) {
      if (!mounted || _record == null) return;
      final samples = _record!.samples;
      if (_sampleIndex >= samples.length - 1) {
        setState(() => _playing = false);
        _playTimer?.cancel();
        return;
      }
      setState(() {
        _sampleIndex++;
      });
      _panMapIfNeeded(samples[_sampleIndex]);
    });
  }

  void _panMapIfNeeded(FlightSample s) {
    if (!_followDrone) return;
    if (s.latitude.abs() > 0.0001 || s.longitude.abs() > 0.0001) {
      try {
        _mapController.move(
          LatLng(s.latitude, s.longitude),
          _mapController.camera.zoom,
        );
      } catch (_) {}
    }
  }

  void _togglePlay() {
    final samples = _record?.samples ?? const [];
    if (samples.length <= 1) return;
    if (_sampleIndex >= samples.length - 1 && !_playing) {
      _sampleIndex = 0;
    }
    setState(() => _playing = !_playing);
    if (_playing) {
      _restartTimer();
    } else {
      _playTimer?.cancel();
    }
  }

  void _seekSeconds(int deltaSec) {
    final samples = _record?.samples ?? const [];
    if (samples.isEmpty) return;
    final targetMs =
        (samples[_sampleIndex].elapsedMs + deltaSec * 1000).clamp(0, samples.last.elapsedMs);
    int best = 0;
    for (int i = 0; i < samples.length; i++) {
      if (samples[i].elapsedMs >= targetMs) {
        best = i;
        break;
      }
      best = i;
    }
    setState(() => _sampleIndex = best);
    _panMapIfNeeded(samples[best]);
  }

  void _cycleSpeed() {
    setState(() {
      if (_speed == 1.0) {
        _speed = 2.0;
      } else if (_speed == 2.0) {
        _speed = 4.0;
      } else if (_speed == 4.0) {
        _speed = 8.0;
      } else {
        _speed = 1.0;
      }
    });
    if (_playing) _restartTimer();
  }

  Future<void> _confirmAndDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Excluir gravação de voo?'),
        content: Text(
          'Remover permanentemente "${widget.summary.title}" e seu arquivo JSON de telemetria?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: DjiTheme.djiRed),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await context.read<DroneController>().deleteFlightRecord(widget.summary.id);
      if (mounted) Navigator.pop(context);
    }
  }

  String _formatMs(int ms) {
    final totalSec = (ms / 1000).round().clamp(0, 86400);
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final samples = _record?.samples ?? const <FlightSample>[];
    final hasSamples = samples.isNotEmpty;
    final sample = hasSamples
        ? samples[_sampleIndex.clamp(0, samples.length - 1)]
        : null;

    final validGpsPoints = samples
        .where((s) => s.latitude.abs() > 0.0001 || s.longitude.abs() > 0.0001)
        .map((s) => LatLng(s.latitude, s.longitude))
        .toList();

    final currentGpsValid = sample != null &&
        (sample.latitude.abs() > 0.0001 || sample.longitude.abs() > 0.0001);
    final LatLng mapCenter = currentGpsValid
        ? LatLng(sample.latitude, sample.longitude)
        : (validGpsPoints.isNotEmpty
            ? validGpsPoints.first
            : LatLng(
                widget.summary.homeLatitude != 0
                    ? widget.summary.homeLatitude
                    : -23.55052,
                widget.summary.homeLongitude != 0
                    ? widget.summary.homeLongitude
                    : -46.63331,
              ));

    final traversedPoints = samples
        .take(_sampleIndex + 1)
        .where((s) => s.latitude.abs() > 0.0001 || s.longitude.abs() > 0.0001)
        .map((s) => LatLng(s.latitude, s.longitude))
        .toList();

    final totalMs =
        hasSamples ? samples.last.elapsedMs : widget.summary.durationSeconds * 1000;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: DjiTheme.surfaceDark,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.summary.title, style: const TextStyle(fontSize: 15)),
            Text(
              '${DateFormat('dd/MM/yyyy HH:mm').format(widget.summary.startedAt)} • ${widget.summary.endReasonLabel}',
              style:
                  const TextStyle(fontSize: 10.5, color: DjiTheme.textSecondary),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _followDrone ? 'Seguindo Drone' : 'Mapa Livre',
            icon: Icon(
              _followDrone ? Icons.gps_fixed : Icons.gps_not_fixed,
              color: _followDrone ? DjiTheme.djiGreen : Colors.white54,
            ),
            onPressed: () => setState(() => _followDrone = !_followDrone),
          ),
          IconButton(
            tooltip: 'Satélite / Mapa',
            icon: Icon(_satellite ? Icons.satellite : Icons.map_outlined),
            onPressed: () => setState(() => _satellite = !_satellite),
          ),
          IconButton(
            tooltip: 'Excluir gravação',
            icon: const Icon(Icons.delete_outline, color: DjiTheme.djiRed),
            onPressed: _confirmAndDelete,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : !hasSamples
              ? const Center(
                  child: Text(
                    'Arquivo JSON de telemetria vazio ou não encontrado.',
                    style: TextStyle(color: Colors.white70),
                  ),
                )
              : Column(
                  children: [
                    // 1. Mapa Satélite com trajetória e posição instantânea
                    Expanded(
                      child: Stack(
                        children: [
                          FlutterMap(
                            mapController: _mapController,
                            options: MapOptions(
                              initialCenter: mapCenter,
                              initialZoom: 16.5,
                              minZoom: 3,
                              maxZoom: 19,
                              backgroundColor: const Color(0xFF141922),
                            ),
                            children: [
                              TileLayer(
                                urlTemplate: _satellite
                                    ? OfflineMapCacheManager.satelliteUrlTemplate
                                    : OfflineMapCacheManager.streetUrlTemplate,
                                userAgentPackageName: 'com.skyfly.l900',
                                tileProvider: CachedSatelliteTileProvider(
                                  layerKey: _satellite
                                      ? OfflineMapCacheManager.satelliteLayerKey
                                      : OfflineMapCacheManager.streetLayerKey,
                                ),
                              ),
                              if (validGpsPoints.length >= 2)
                                PolylineLayer(
                                  polylines: [
                                    Polyline(
                                      points: validGpsPoints,
                                      color: Colors.white38,
                                      strokeWidth: 2.5,
                                    ),
                                    if (traversedPoints.length >= 2)
                                      Polyline(
                                        points: traversedPoints,
                                        color: DjiTheme.djiGreen,
                                        strokeWidth: 4.0,
                                      ),
                                  ],
                                ),
                              MarkerLayer(
                                markers: [
                                  if (widget.summary.homeLatitude != 0 ||
                                      widget.summary.homeLongitude != 0)
                                    Marker(
                                      point: LatLng(
                                        widget.summary.homeLatitude,
                                        widget.summary.homeLongitude,
                                      ),
                                      width: 24,
                                      height: 24,
                                      child: Container(
                                        decoration: const BoxDecoration(
                                          color: DjiTheme.djiYellow,
                                          shape: BoxShape.circle,
                                        ),
                                        alignment: Alignment.center,
                                        child: const Text(
                                          'H',
                                          style: TextStyle(
                                            color: Colors.black,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (currentGpsValid)
                                    Marker(
                                      point: LatLng(
                                          sample.latitude, sample.longitude),
                                      width: 30,
                                      height: 30,
                                      child: Transform.rotate(
                                        angle: sample.yawDeg * math.pi / 180.0,
                                        child: const Icon(
                                          Icons.navigation,
                                          color: DjiTheme.primaryBlue,
                                          size: 28,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                          if (!currentGpsValid)
                            Positioned(
                              top: 10,
                              left: 12,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: Colors.black87,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  sample!.gpsModeEnabled
                                      ? 'Modo GPS • Aguardando coordenadas (${sample.satellites} STS)'
                                      : 'Modo Indoor (Sem GPS)',
                                  style: const TextStyle(
                                      color: DjiTheme.djiYellow, fontSize: 11),
                                ),
                              ),
                            ),
                          Positioned(
                            top: 10,
                            right: 12,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '${(sample.flightModeLabel.isNotEmpty && !(sample.flightModeLabel == "Indoor" && sample.gpsModeEnabled)) ? sample.flightModeLabel : (sample.gpsModeEnabled ? "GPS" : "Indoor")} (${sample.satellites} STS) • ${sample.isMotorsArmed ? "ARMADO" : "SOLO"}',
                                style: TextStyle(
                                  color: sample.isMotorsArmed
                                      ? DjiTheme.djiGreen
                                      : Colors.white70,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    // 2. Painel de Telemetria Sincronizada + Player Vídeo-Style
                    Container(
                      color: DjiTheme.surfaceDark,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Builder(
                            builder: (_) {
                              final enriched = _record?.enrichedSummary() ?? widget.summary;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Text(
                                  'Resumo: ${enriched.resolvedEnvironmentLabel} • Alt Máx ${enriched.maxAltitudeMeters.toStringAsFixed(1)}m • Dist ${enriched.maxDistanceMeters.toStringAsFixed(1)}m • Vel Máx ${enriched.maxSpeedMs.toStringAsFixed(1)}m/s • STS Máx ${enriched.maxSatellites} • Vento Máx ${enriched.maxWindMs.toStringAsFixed(1)}m/s',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: DjiTheme.textSecondary,
                                    fontSize: 10.5,
                                  ),
                                ),
                              );
                            },
                          ),
                          Wrap(
                            spacing: 10,
                            runSpacing: 6,
                            alignment: WrapAlignment.spaceAround,
                            children: [
                              _MetricChip('Alt',
                                  '${sample.altitudeMeters.toStringAsFixed(1)} m'),
                              _MetricChip('Dist',
                                  '${sample.distanceToHomeMeters.toStringAsFixed(1)} m'),
                              _MetricChip('Vel H',
                                  '${sample.horizontalSpeedMs.toStringAsFixed(1)} m/s'),
                              _MetricChip('Vel V',
                                  '${sample.verticalSpeedMs.toStringAsFixed(1)} m/s'),
                              _MetricChip(
                                'Vento',
                                '${sample.windSpeedMs.toStringAsFixed(1)} m/s (${(sample.windSpeedMs * 3.6).toStringAsFixed(0)} km/h)',
                                color: sample.windSpeedMs >= 6.0
                                    ? DjiTheme.djiYellow
                                    : Colors.white,
                              ),
                              _MetricChip(
                                'Bateria',
                                '${sample.batteryPercent.round()}% (${sample.batteryVoltage.toStringAsFixed(1)}V)',
                                color: sample.batteryPercent <= 25
                                    ? DjiTheme.djiRed
                                    : DjiTheme.djiGreen,
                              ),
                              _MetricChip('STS', '${sample.satellites}'),
                              _MetricChip('R/P/Y',
                                  '${sample.rollDeg.round()}°/${sample.pitchDeg.round()}°/${sample.yawDeg.round()}°'),
                              if (sample.sensorFaultMask != 0)
                                _MetricChip(
                                  'Sensores',
                                  [
                                    if (sample.imuFailed) 'IMU',
                                    if (sample.magFailed) 'MAG',
                                    if (sample.baroFailed) 'BARO',
                                    if (sample.gpsFailed) 'GPS',
                                    if (sample.magCalNeeded) 'CAL',
                                  ].join('/'),
                                  color: DjiTheme.djiRed,
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Text(
                                _formatMs(sample.elapsedMs),
                                style: const TextStyle(
                                    fontSize: 11.5, fontFamily: 'monospace'),
                              ),
                              Expanded(
                                child: Slider(
                                  value: _sampleIndex.toDouble(),
                                  min: 0,
                                  max: math.max(1, samples.length - 1).toDouble(),
                                  onChanged: (v) {
                                    final idx = v.round().clamp(0, samples.length - 1);
                                    setState(() => _sampleIndex = idx);
                                    _panMapIfNeeded(samples[idx]);
                                  },
                                ),
                              ),
                              Text(
                                _formatMs(totalMs),
                                style: const TextStyle(
                                    fontSize: 11.5, fontFamily: 'monospace'),
                              ),
                            ],
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              IconButton(
                                tooltip: 'Voltar 5s',
                                icon: const Icon(Icons.replay_5),
                                onPressed: () => _seekSeconds(-5),
                              ),
                              const SizedBox(width: 8),
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: DjiTheme.primaryBlue,
                                ),
                                onPressed: _togglePlay,
                                icon: Icon(_playing
                                    ? Icons.pause
                                    : Icons.play_arrow),
                                label: Text(_playing ? 'Pausar' : 'Reproduzir'),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                tooltip: 'Avançar 5s',
                                icon: const Icon(Icons.forward_5),
                                onPressed: () => _seekSeconds(5),
                              ),
                              const SizedBox(width: 12),
                              OutlinedButton(
                                onPressed: _cycleSpeed,
                                child: Text('${_speed.toStringAsFixed(0)}x'),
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
}

class _MetricChip extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MetricChip(
    this.label,
    this.value, {
    this.color = Colors.white,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black38,
        borderRadius: BorderRadius.circular(6),
      ),
      child: RichText(
        text: TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: const TextStyle(
                  color: DjiTheme.textSecondary, fontSize: 10.5),
            ),
            TextSpan(
              text: value,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

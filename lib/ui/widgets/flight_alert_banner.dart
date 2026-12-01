import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/managers/drone_controller.dart';
import '../../core/managers/flight_alert_manager.dart';
import '../../core/managers/geo_zone_service.dart';
import '../../core/models/geo_zone.dart';
import '../../core/theme/dji_theme.dart';

/// Banner de avisos de voo com som no próprio aparelho:
/// - Zonas GEO (entrada/aproximação/permanência)
/// - Vento forte / rajadas
/// - Bateria só dá para o RTH → pede confirmação do piloto (NUNCA aciona só)
/// - Limites, GPS fraco, perda de sinal e frenagem de obstáculo
///
/// Também mantém a faixa fixa de "zona GEO ativa" enquanto o drone estiver
/// dentro de uma área restrita.
class FlightAlertOverlay extends StatefulWidget {
  const FlightAlertOverlay({super.key, this.compact = false});

  final bool compact;

  @override
  State<FlightAlertOverlay> createState() => _FlightAlertOverlayState();
}

class _FlightAlertOverlayState extends State<FlightAlertOverlay> {
  StreamSubscription<FlightAlert>? _sub;
  FlightAlert? _current;
  Timer? _dismissTimer;
  final List<FlightAlert> _queue = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _sub = context.read<DroneController>().alertStream.listen(_onAlert);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _dismissTimer?.cancel();
    super.dispose();
  }

  void _onAlert(FlightAlert alert) {
    if (!mounted) return;
    // Alerta que exige ação do piloto fica na tela até ser resolvido.
    if (alert.requiresConfirmation) {
      setState(() => _current = alert);
      _dismissTimer?.cancel();
      _playSound(alert.severity);
      return;
    }
    if (_current != null && _current!.requiresConfirmation) {
      _queue.add(alert);
      return;
    }
    setState(() => _current = alert);
    _playSound(alert.severity);
    _dismissTimer?.cancel();
    _dismissTimer = Timer(const Duration(seconds: 6), _dismiss);
  }

  void _dismiss() {
    if (!mounted) return;
    setState(() => _current = null);
    if (_queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      _onAlert(next);
    }
  }

  void _playSound(FlightAlertSeverity sev) {
    // Som do próprio aparelho (ringtone de alerta) + vibração no mesmo padrão
    // de severidade; não depende de plugin de áudio nem de assets.
    switch (sev) {
      case FlightAlertSeverity.info:
        unawaited(SystemSound.play(SystemSoundType.click));
        unawaited(HapticFeedback.selectionClick());
        break;
      case FlightAlertSeverity.caution:
        unawaited(SystemSound.play(SystemSoundType.alert));
        unawaited(HapticFeedback.lightImpact());
        break;
      case FlightAlertSeverity.warning:
        unawaited(SystemSound.play(SystemSoundType.alert));
        unawaited(HapticFeedback.mediumImpact());
        Timer(const Duration(milliseconds: 320), () {
          unawaited(SystemSound.play(SystemSoundType.alert));
          unawaited(HapticFeedback.mediumImpact());
        });
        break;
      case FlightAlertSeverity.critical:
        unawaited(SystemSound.play(SystemSoundType.alert));
        unawaited(HapticFeedback.heavyImpact());
        for (int i = 1; i <= 3; i++) {
          Timer(Duration(milliseconds: 380 * i), () {
            unawaited(SystemSound.play(SystemSoundType.alert));
            unawaited(HapticFeedback.heavyImpact());
          });
        }
        break;
    }
  }

  Color _accentFor(FlightAlertSeverity sev) {
    switch (sev) {
      case FlightAlertSeverity.info:
        return DjiTheme.djiGreen;
      case FlightAlertSeverity.caution:
        return DjiTheme.djiYellow;
      case FlightAlertSeverity.warning:
        return DjiTheme.djiOrange;
      case FlightAlertSeverity.critical:
        return DjiTheme.djiRed;
    }
  }

  IconData _iconFor(FlightAlertKind kind) {
    switch (kind) {
      case FlightAlertKind.geofenceEntry:
        return Icons.gpp_bad_outlined;
      case FlightAlertKind.geofenceApproach:
        return Icons.gpp_maybe_outlined;
      case FlightAlertKind.geofenceExit:
        return Icons.verified_outlined;
      case FlightAlertKind.windStrong:
        return Icons.air;
      case FlightAlertKind.windGust:
        return Icons.storm_outlined;
      case FlightAlertKind.rthBattery:
      case FlightAlertKind.rthCritical:
        return Icons.battery_alert;
      case FlightAlertKind.linkLoss:
        return Icons.wifi_off;
      case FlightAlertKind.gpsWeak:
        return Icons.satellite_alt;
      case FlightAlertKind.altitudeLimit:
        return Icons.height;
      case FlightAlertKind.distanceLimit:
        return Icons.straighten;
      case FlightAlertKind.obstacle:
        return Icons.front_hand;
      case FlightAlertKind.confirmation:
        return Icons.pan_tool_alt;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final insideZone = ctrl.insideRestrictedZone;
    final zone = ctrl.activeZone;
    final alert = _current;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (insideZone && zone != null)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xE61B0808),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: DjiTheme.djiRed, width: 1.4),
            ),
            child: Row(
              children: [
                const Icon(Icons.gpp_bad, color: DjiTheme.djiRed, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'DENTRO DE ZONA ${zone.kindLabel.toUpperCase()}: ${zone.name}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (zone.maxAltitudeMeters != null)
                  Text(
                    'máx ${zone.maxAltitudeMeters!.round()} m',
                    style: const TextStyle(
                        color: DjiTheme.djiYellow, fontSize: 11),
                  ),
              ],
            ),
          ),
        if (alert != null)
          _AlertCard(
            alert: alert,
            accent: _accentFor(alert.severity),
            icon: _iconFor(alert.kind),
            compact: widget.compact,
            onDismiss: () {
              if (alert.requiresConfirmation) {
                ctrl.dismissRthPrompt();
              }
              _dismiss();
            },
            onPrimaryAction: alert.requiresConfirmation
                ? () {
                    ctrl.confirmRthFromAlert();
                    _dismiss();
                  }
                : null,
          ),
      ],
    );
  }
}

class _AlertCard extends StatelessWidget {
  final FlightAlert alert;
  final Color accent;
  final IconData icon;
  final bool compact;
  final VoidCallback onDismiss;
  final VoidCallback? onPrimaryAction;

  const _AlertCard({
    required this.alert,
    required this.accent,
    required this.icon,
    required this.onDismiss,
    this.onPrimaryAction,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xF20D1119),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent, width: 1.6),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.28),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, color: accent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  alert.title,
                  style: TextStyle(
                    color: accent,
                    fontWeight: FontWeight.bold,
                    fontSize: compact ? 12 : 13.5,
                  ),
                ),
              ),
              if (!alert.requiresConfirmation)
                GestureDetector(
                  onTap: onDismiss,
                  child: const Icon(Icons.close, color: Colors.white54, size: 16),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            alert.detail,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.86),
              fontSize: compact ? 10.5 : 11.5,
              height: 1.35,
            ),
          ),
          if (onPrimaryAction != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(vertical: 8),
                    ),
                    onPressed: onDismiss,
                    child: const Text('Agora não',
                        style: TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accent,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                    ),
                    onPressed: onPrimaryAction,
                    icon: const Icon(Icons.keyboard_return,
                        size: 16, color: Colors.white),
                    label: Text(
                      alert.actionLabel ?? 'Confirmar',
                      style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.white),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Barra compacta exibida no rodapé do HUD com a zona ativa e o vento atual.
class GeoZoneStatusPill extends StatelessWidget {
  const GeoZoneStatusPill({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final zone = ctrl.activeZone;
    final wind = ctrl.estimatedWindMs;
    final zonesCount = GeoZoneService.instance.zones.length;

    final Color accent = zone == null
        ? (wind >= 7.0 ? DjiTheme.djiOrange : DjiTheme.djiGreen)
        : DjiTheme.djiRed;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xCC0D1119),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            zone != null
                ? Icons.gpp_bad
                : (zonesCount > 0 ? Icons.shield_outlined : Icons.shield_moon_outlined),
            size: 14,
            color: accent,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              zone != null
                  ? 'Zona ${zone.kindLabel}: ${zone.name.length > 18 ? '${zone.name.substring(0, 18)}…' : zone.name}'
                  : (zonesCount == 0 ? 'GEO: sem dados' : 'GEO OK • $zonesCount zonas'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: accent),
            ),
          ),
          if (wind > 0.4) ...[
            const SizedBox(width: 8),
            Icon(
              Icons.air,
              size: 13,
              color: wind >= 7.0 ? DjiTheme.djiOrange : Colors.white54,
            ),
            const SizedBox(width: 3),
            Text(
              '${wind.toStringAsFixed(1)} m/s',
              style: TextStyle(
                fontSize: 10.5,
                color: wind >= 7.0 ? DjiTheme.djiOrange : Colors.white54,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Pequeno card para o piloto revisar as zonas GEO com alerta de proximidade.
class GeoZoneProximityCard extends StatelessWidget {
  final LatLngLike point;
  const GeoZoneProximityCard({super.key, required this.point});

  @override
  Widget build(BuildContext context) {
    final zones = GeoZoneService.instance.nearestZones(point.lat, point.lng);
    if (zones.isEmpty) return const SizedBox.shrink();
    final nearest = zones.first;
    final dist = GeoZone.distanceMetersBetween(
      point.lat,
      point.lng,
      nearest.centerLat,
      nearest.centerLng,
    );
    final Color accent = nearest.kind == GeoZoneKind.restricted
        ? DjiTheme.djiRed
        : DjiTheme.djiYellow;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          Icon(Icons.gpp_maybe, color: accent, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${nearest.kindLabel}: ${nearest.name} • ${dist < 1000 ? '${dist.round()} m' : '${(dist / 1000).toStringAsFixed(1)} km'}',
              style: TextStyle(fontSize: 11, color: accent),
            ),
          ),
        ],
      ),
    );
  }
}

class LatLngLike {
  final double lat;
  final double lng;
  const LatLngLike(this.lat, this.lng);
}

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/managers/drone_controller.dart';
import '../../core/managers/flight_alert_manager.dart';
import '../../core/managers/geo_zone_service.dart';
import '../../core/models/geo_zone.dart';
import '../../core/theme/dji_theme.dart';

/// Configuração dos avisos de voo (zonas GEO, vento, bateria/RTH).
class AlertSettingsSheet extends StatefulWidget {
  const AlertSettingsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: DjiTheme.surfaceDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => const AlertSettingsSheet(),
    );
  }

  @override
  State<AlertSettingsSheet> createState() => _AlertSettingsSheetState();
}

class _AlertSettingsSheetState extends State<AlertSettingsSheet> {
  bool _downloading = false;
  String? _status;

  Future<void> _download() async {
    final ctrl = context.read<DroneController>();
    final center = ctrl.userLocation;
    final lat = center?.latitude ?? ctrl.telemetry.latitude;
    final lng = center?.longitude ?? ctrl.telemetry.longitude;
    setState(() {
      _downloading = true;
      _status = null;
    });
    final res = await GeoZoneService.instance.downloadZones(lat: lat, lng: lng);
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _status = res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final svc = GeoZoneService.instance;
    final alerts = FlightAlertManager.instance;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.notifications_active_outlined,
                      color: DjiTheme.djiYellow),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Avisos de Voo (som no celular)',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const Text(
                'O app avisa por som e vibração quando você entra em zona GEO restrita, '
                'quando o vento passa do limite seguro e quando a bateria só dá para voltar. '
                'Ele NUNCA aciona o retorno sozinho: toque em "Acionar RTH" no aviso.',
                style: TextStyle(color: DjiTheme.textSecondary, fontSize: 11.5),
              ),
              const Divider(height: 22),
              Text(
                'Zonas GEO • ${svc.zones.length} baixadas',
                style: const TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                svc.lastMessage.isEmpty
                    ? 'Dados gratuitos do OpenStreetMap + base pública de aeródromos (sem chave de API).'
                    : svc.lastMessage,
                style: const TextStyle(
                    color: DjiTheme.textSecondary, fontSize: 11),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  ChoiceChip(
                    label: const Text('Raio 30 km',
                        style: TextStyle(fontSize: 11)),
                    selected: svc.radiusKm == 30,
                    onSelected: (_) => svc.setRadiusKm(30),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: const Text('60 km',
                        style: TextStyle(fontSize: 11)),
                    selected: svc.radiusKm == 60,
                    onSelected: (_) => svc.setRadiusKm(60),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: const Text('150 km',
                        style: TextStyle(fontSize: 11)),
                    selected: svc.radiusKm == 150,
                    onSelected: (_) => svc.setRadiusKm(150),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: DjiTheme.primaryBlue),
                  onPressed: _downloading ? null : _download,
                  icon: _downloading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.cloud_download_outlined),
                  label: Text(_downloading
                      ? 'Baixando zonas...'
                      : 'Baixar / atualizar zonas GEO (grátis)'),
                ),
              ),
              if (_status != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _status!,
                    style: const TextStyle(
                        fontSize: 11.5, color: DjiTheme.djiGreen),
                  ),
                ),
              if (svc.zones.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: svc.zones
                      .take(12)
                      .map(
                        (z) => Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            z.name,
                            style: const TextStyle(fontSize: 10.5),
                          ),
                          avatar: Icon(
                            Icons.circle,
                            size: 8,
                            color: z.kind == GeoZoneKind.restricted
                                ? DjiTheme.djiRed
                                : DjiTheme.djiYellow,
                          ),
                        ),
                      )
                      .toList(),
                ),
              ],
              const Divider(height: 22),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Notificação do sistema com som',
                    style: TextStyle(fontSize: 13)),
                subtitle: const Text(
                  'Continua avisando mesmo com o app em segundo plano.',
                  style: TextStyle(fontSize: 11),
                ),
                value: alerts.notificationsAllowed,
                onChanged: (v) =>
                    setState(() => alerts.setNotificationsAllowed(v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Atualizar zonas automaticamente',
                    style: TextStyle(fontSize: 13)),
                subtitle: const Text(
                  'Busca zonas ao redor do drone ao abrir o mapa.',
                  style: TextStyle(fontSize: 11),
                ),
                value: svc.autoRefresh,
                onChanged: (v) => setState(() => svc.setAutoRefresh(v)),
              ),
              const SizedBox(height: 4),
              Text(
                'Limiares atuais — vento forte: 7 m/s • aproximação de zona: 250 m • '
                'saída de zona: 25 m de histerese.',
                style: const TextStyle(
                    fontSize: 10.5, color: DjiTheme.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/theme/dji_theme.dart';
import 'album_screen.dart';
import 'flight_hud_screen.dart';
import 'preflight_map_screen.dart';
import 'profile_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final isSim = ctrl.connectionMode == DroneConnectionMode.simulator;

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0E1420), Color(0xFF172235), Color(0xFF0B0E14)],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth > 620;
                if (wide) {
                  return Row(
                    children: [
                      Expanded(flex: 5, child: _buildLeftCards(context, ctrl, isSim)),
                      const SizedBox(width: 18),
                      Expanded(flex: 6, child: _buildRightDronePanel(context, ctrl, isSim)),
                    ],
                  );
                }
                return SingleChildScrollView(
                  child: Column(
                    children: [
                      _buildRightDronePanel(context, ctrl, isSim),
                      const SizedBox(height: 16),
                      _buildLeftCards(context, ctrl, isSim),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLeftCards(
      BuildContext context, DroneController ctrl, bool isSim) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Cabeçalho SkyFly
            Row(
              children: [
                const Icon(Icons.flight_takeoff, color: DjiTheme.primaryBlue),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'SkyFly L900',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 6),
                Chip(
                  backgroundColor: isSim
                      ? DjiTheme.djiYellow.withValues(alpha: 0.18)
                      : DjiTheme.djiGreen.withValues(alpha: 0.18),
                  label: Text(
                    isSim ? 'Simulador' : 'Wi-Fi 5G',
                    style: TextStyle(
                      color: isSim ? DjiTheme.djiYellow : DjiTheme.djiGreen,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            // Cartão "Before You Fly" (Mapa Pré-Voo & Zonas GEO)
            InkWell(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const PreflightMapScreen()),
              ),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: DjiTheme.surfaceDark.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white12),
                ),
                child: const Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: Color(0x332FD673),
                      child: Icon(Icons.public, color: DjiTheme.djiGreen),
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Before You Fly • Fly Spots',
                            style: TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Consultar Zonas GEO (Restrita, Altitude, Recomendada)',
                            style: TextStyle(
                                color: DjiTheme.textSecondary, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, color: Colors.white54),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Seletor de Modo: Simulador vs L900 Wi-Fi 5G
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: DjiTheme.surfaceDark.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Modo de Conexão',
                    style: TextStyle(
                        color: DjiTheme.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<DroneConnectionMode>(
                    segments: const [
                      ButtonSegment(
                        value: DroneConnectionMode.simulator,
                        icon: Icon(Icons.gamepad, size: 16),
                        label: Text('Simulador', style: TextStyle(fontSize: 12)),
                      ),
                      ButtonSegment(
                        value: DroneConnectionMode.wifiL900,
                        icon: Icon(Icons.wifi, size: 16),
                        label: Text('L900 Wi-Fi 5G',
                            style: TextStyle(fontSize: 12)),
                      ),
                    ],
                    selected: {ctrl.connectionMode},
                    onSelectionChanged: (v) => ctrl.setConnectionMode(v.first),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        // Barra Inferior: Álbum & Perfil (Find My Drone)
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AlbumScreen()),
                ),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('Álbum'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ProfileScreen()),
                ),
                icon: const Icon(Icons.person_outline),
                label: const Text('Perfil & Find Drone'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildRightDronePanel(
      BuildContext context, DroneController ctrl, bool isSim) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: DjiTheme.surfaceDark.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'LYZRC L900 / L900 PRO',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.6),
                    ),
                    Text(
                      'Protocolo UDP/TCP Nativo • Bateria 2S 7.4V',
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(color: DjiTheme.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                isSim ? Icons.developer_mode : Icons.wifi_tethering,
                color: DjiTheme.primaryBlue,
              ),
            ],
          ),
          const SizedBox(height: 18),
          Container(
            height: 130,
            width: 130,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              boxShadow: [
                BoxShadow(
                  color: DjiTheme.primaryBlue.withValues(alpha: 0.35),
                  blurRadius: 24,
                  spreadRadius: 2,
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.asset(
              'assets/icon/app_icon.png',
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: DjiTheme.primaryBlue,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: () async {
                await ctrl.connect();
                if (!context.mounted) return;
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const FlightHudScreen()),
                );
              },
              child: const Text(
                'GO FLY',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

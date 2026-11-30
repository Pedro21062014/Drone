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

/// Tela Inicial fiel à Página 2 do PDF de referência (DJI Fly Moderno em Cartões).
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
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final isSim = ctrl.connectionMode == DroneConnectionMode.simulator;

    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0.35, -0.1),
            radius: 1.15,
            colors: [
              Color(0xFF1A2230),
              Color(0xFF0C0E13),
              Color(0xFF060709),
            ],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isLandscape = constraints.maxWidth > 580;
              if (isLandscape) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 18, 10),
                  child: Column(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            // Coluna Esquerda estilo DJI Fly (Search + Before You Fly + QuickTransfer/Album)
                            SizedBox(
                              width: constraints.maxWidth * 0.34,
                              child: _buildLeftColumn(context, ctrl),
                            ),
                            const SizedBox(width: 18),
                            // Painel Direito: Nome do Drone + Arte Central + Botão azul GO FLY
                            Expanded(
                              child: _buildRightStage(context, ctrl, isSim),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      _buildBottomNavBar(context, ctrl),
                    ],
                  ),
                );
              }

              // Fallback retrato limpo
              return SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _buildRightStage(context, ctrl, isSim),
                    const SizedBox(height: 16),
                    _buildLeftColumn(context, ctrl),
                    const SizedBox(height: 16),
                    _buildBottomNavBar(context, ctrl),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLeftColumn(BuildContext context, DroneController ctrl) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Barra Search cinza translúcida
        Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(18),
          ),
          child: const Row(
            children: [
              Icon(Icons.search, color: Colors.white54, size: 17),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Search',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white54, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Cartão "Before You Fly" (Mapa GEO + Fly Spots)
        GestureDetector(
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const PreflightMapScreen()),
          ),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white10),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Before You Fly',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  '67 Fly Spots nearby',
                  style: TextStyle(color: Colors.white54, fontSize: 11),
                ),
                SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.circle, color: DjiTheme.djiGreen, size: 9),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Altitude Zone 120m • GEO OK',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white70, fontSize: 11),
                      ),
                    ),
                    Icon(Icons.chevron_right, color: Colors.white38, size: 16),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Dois quadrados lado a lado: QuickTransfer & Album (exatamente como pág. 2)
        Row(
          children: [
            Expanded(
              child: _SquareHomeTile(
                icon: Icons.bolt,
                label: 'QuickTransfer',
                onTap: () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                          'Conecte-se ao Wi-Fi 5G do L900 para transferir mídias.'),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _SquareHomeTile(
                icon: Icons.photo_library_outlined,
                label: 'Album',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AlbumScreen()),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildRightStage(
      BuildContext context, DroneController ctrl, bool isSim) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Topo direito: Nome do Drone + Badge Wi-Fi / Simulador
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Text(
                    'LYZRC L900 PRO',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                    ),
                  ),
                  const SizedBox(height: 2),
                  GestureDetector(
                    onTap: () {
                      ctrl.setConnectionMode(
                        isSim
                            ? DroneConnectionMode.wifiL900
                            : DroneConnectionMode.simulator,
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.09),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isSim ? Icons.developer_mode : Icons.wifi,
                            size: 12,
                            color:
                                isSim ? DjiTheme.djiYellow : DjiTheme.djiGreen,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              isSim
                                  ? 'Simulador (Toque p/ Wi-Fi 5G)'
                                  : 'L900 Wi-Fi 5G (Toque p/ Sim)',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 10.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            IconButton(
              tooltip: 'Mapa Pré-Voo / Academia',
              icon: const Icon(Icons.menu_book_outlined,
                  color: Colors.white70, size: 20),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const PreflightMapScreen()),
              ),
            ),
          ],
        ),

        // Centro: Imagem do Drone em destaque sem caixa feia
        Expanded(
          child: Center(
            child: Container(
              width: 138,
              height: 138,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(32),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0088FF).withValues(alpha: 0.25),
                    blurRadius: 36,
                    spreadRadius: 4,
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.asset(
                'assets/icon/app_icon.png',
                fit: BoxFit.cover,
              ),
            ),
          ),
        ),

        // Status mini + Botão azul GO FLY no canto inferior direito
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isSim ? Icons.gamepad_outlined : Icons.wifi,
                  color: Colors.white60,
                  size: 13,
                ),
                const SizedBox(width: 6),
                const Icon(Icons.battery_full,
                    color: DjiTheme.djiGreen, size: 14),
                const SizedBox(width: 4),
                Text(
                  isSim ? 'Sim Ready' : 'L900 5G',
                  style: const TextStyle(color: Colors.white60, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: 175,
              height: 40,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0084FF),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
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
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBottomNavBar(BuildContext context, DroneController ctrl) {
    return Container(
      padding: const EdgeInsets.only(top: 6),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Colors.white10)),
      ),
      child: Row(
        children: [
          _BottomTextAction(
            icon: Icons.movie_creation_outlined,
            label: 'Create',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AlbumScreen()),
            ),
          ),
          const SizedBox(width: 18),
          _BottomTextAction(
            icon: Icons.public,
            label: 'Fly Spots',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PreflightMapScreen()),
            ),
          ),
          const SizedBox(width: 18),
          _BottomTextAction(
            icon: Icons.person_outline,
            label: 'Profile',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ProfileScreen()),
            ),
          ),
          const Spacer(),
          const Text(
            'SkyFly L900 • Sem DJI SDK',
            style: TextStyle(color: Colors.white30, fontSize: 10),
          ),
        ],
      ),
    );
  }
}

class _SquareHomeTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _SquareHomeTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 76,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white10),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 22),
            const SizedBox(height: 6),
            Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomTextAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _BottomTextAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white70, size: 15),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

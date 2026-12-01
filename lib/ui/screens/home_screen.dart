import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/drone_telemetry.dart';
import '../../core/protocol/l900_protocol_config.dart';
import '../../core/theme/dji_theme.dart';
import '../widgets/alert_settings_sheet.dart';
import '../widgets/liquid_glass.dart';
import 'album_screen.dart';
import 'flight_hud_screen.dart';
import 'preflight_map_screen.dart';
import 'profile_screen.dart';

/// Tela Inicial 100% fiel à Página 2 do PDF DJI Fly (Layout Moderno em Cartões):
/// Renderização 3D fotorrealista do drone L900 Pro em tela cheia com cartões
/// translúcidos à esquerda, status no topo direito e botão azul GO FLY.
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
    ]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<DroneController>().requestUserLocation();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final isSim = ctrl.connectionMode == DroneConnectionMode.simulator;
    final viewPad = MediaQuery.viewPaddingOf(context);
    final leftInset = viewPad.left > 0 ? viewPad.left + 2.0 : 14.0;
    final rightInset = viewPad.right > 0 ? viewPad.right : 12.0;

    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Fundo 3D fotorrealista do L900 Pro (idêntico à Página 2 do PDF)
          Image.asset(
            'assets/images/l900_studio_render.jpg',
            fit: BoxFit.cover,
            alignment: const Alignment(0.35, 0.0),
          ),
          // Vinheta suave à esquerda para leitura cristalina dos cartões
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: [0.0, 0.42, 1.0],
                colors: [
                  Color(0xCC090B0E),
                  Color(0x55090B0E),
                  Color(0x18090B0E),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              leftInset,
              viewPad.top > 0 ? viewPad.top + 4.0 : 12.0,
              rightInset,
              viewPad.bottom > 0 ? viewPad.bottom + 4.0 : 10.0,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isLandscape = constraints.maxWidth > 580;
                return Column(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          // Coluna Esquerda (Search + Before You Fly + QuickTransfer/Album)
                          SizedBox(
                            width: isLandscape
                                ? constraints.maxWidth * 0.33
                                : constraints.maxWidth * 0.48,
                            child: _buildLeftColumn(context),
                          ),
                          const Spacer(),
                          // Direita: Título + Toggle Simulador/Wi-Fi + Botão azul GO FLY
                          SizedBox(
                            width: isLandscape
                                ? constraints.maxWidth * 0.36
                                : constraints.maxWidth * 0.44,
                            child: _buildRightOverlay(context, ctrl, isSim),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    _buildBottomNavBar(context),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLeftColumn(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Barra Search cinza translúcida
        Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: const Color(0x991A1D24),
            borderRadius: BorderRadius.circular(17),
          ),
          child: const Row(
            children: [
              Icon(Icons.search, color: Colors.white54, size: 16),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Search',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white54, fontSize: 12.5),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // Cartão "Before You Fly"
        GestureDetector(
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const PreflightMapScreen()),
          ),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0x99161920),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white10),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Before You Fly',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  '67 Fly Spots nearby',
                  style: TextStyle(color: Colors.white54, fontSize: 11),
                ),
                SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.circle, color: DjiTheme.djiGreen, size: 8),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Altitude Zone 120m • GEO OK',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white70, fontSize: 11),
                      ),
                    ),
                    Icon(Icons.chevron_right, color: Colors.white38, size: 15),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Quadrados QuickTransfer e Album
        Row(
          children: [
            Expanded(
              child: _SquareHomeTile(
                icon: Icons.shield_moon_outlined,
                label: 'Avisos GEO',
                onTap: () => AlertSettingsSheet.show(context),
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

  Widget _buildRightOverlay(
      BuildContext context, DroneController ctrl, bool isSim) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        // Topo direito: Nome do drone + Badge discreto
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                const Flexible(
                  child: Text(
                    'LYZRC L900 PRO',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const PreflightMapScreen()),
                  ),
                  child: const Icon(Icons.menu_book_outlined,
                      color: Colors.white70, size: 19),
                ),
              ],
            ),
            const SizedBox(height: 4),
            GestureDetector(
              onTap: () {
                if (isSim) {
                  L900ProtocolConfig.manualEndpointOverride = false;
                }
                ctrl.setConnectionMode(
                  isSim
                      ? DroneConnectionMode.wifiL900
                      : DroneConnectionMode.simulator,
                );
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0x99161920),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isSim ? Icons.developer_mode : Icons.wifi,
                      size: 12,
                      color: isSim ? DjiTheme.djiYellow : DjiTheme.djiGreen,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        isSim
                            ? 'Simulador (Toque p/ Wi-Fi 5G)'
                            : 'L900 Auto Wi-Fi 5G (Toque p/ Sim)',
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

        // Canto inferior direito: ícones mini + botão azul GO FLY
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isSim ? Icons.gamepad_outlined : Icons.wifi,
                  color: Colors.white70,
                  size: 13,
                ),
                const SizedBox(width: 6),
                const Icon(Icons.battery_full,
                    color: DjiTheme.djiGreen, size: 14),
                const SizedBox(width: 4),
                Text(
                  isSim ? '92%' : 'Auto Wi-Fi',
                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: 170,
              height: 38,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF1A96FF), Color(0xFF0070E0)],
                  ),
                  borderRadius: BorderRadius.circular(19),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF0084FF).withValues(alpha: 0.35),
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(19),
                    ),
                  ),
                  onPressed: () async {
                    await ctrl.connect();
                    if (!context.mounted) return;
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const FlightHudScreen()),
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
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBottomNavBar(BuildContext context) {
    final bar = Row(
        children: [
          _BottomTextAction(
            icon: Icons.movie_creation_outlined,
            label: 'Create',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AlbumScreen()),
            ),
          ),
          const SizedBox(width: 20),
          _BottomTextAction(
            icon: Icons.public,
            label: 'Fly Spots',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PreflightMapScreen()),
            ),
          ),
          const SizedBox(width: 20),
          _BottomTextAction(
            icon: Icons.shield_moon_outlined,
            label: 'Avisos',
            onTap: () => AlertSettingsSheet.show(context),
          ),
          const SizedBox(width: 20),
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
            'SkyFly L900',
            style: TextStyle(color: Colors.white30, fontSize: 10),
          ),
    ],
    );
    if (!LiquidGlass.isAvailablePlatform) {
      return Container(
        padding: const EdgeInsets.only(top: 6),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Colors.white12)),
        ),
        child: bar,
      );
    }
    // iPhone: barra de vidro líquido no rodapé.
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: LiquidGlass(
        radius: 20,
        blur: 24,
        opacity: 0.22,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: bar,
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
        height: 70,
        decoration: BoxDecoration(
          color: const Color(0x99161920),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white10),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(height: 5),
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

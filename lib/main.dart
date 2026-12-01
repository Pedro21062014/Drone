import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'core/managers/drone_controller.dart';
import 'core/managers/flight_alert_manager.dart';
import 'core/theme/dji_theme.dart';
import 'ui/screens/home_screen.dart';

final GlobalKey<NavigatorState> skyFlyNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> skyFlyMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

DroneController? _skyFlyController;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  // Avisos sonoros / notificações de zona GEO, vento e bateria (RTH confirmado
  // pelo piloto — o app nunca aciona o retorno sozinho).
  await FlightAlertManager.instance.init();
  runApp(const SkyFlyApp());
}

/// Controlador global criado pelo app (útil para atalhos externos).
DroneController? get skyFlyController => _skyFlyController;

class SkyFlyApp extends StatefulWidget {
  const SkyFlyApp({super.key});

  @override
  State<SkyFlyApp> createState() => _SkyFlyAppState();
}

class _SkyFlyAppState extends State<SkyFlyApp> {
  final _controller = DroneController();

  @override
  void initState() {
    super.initState();
    _skyFlyController = _controller;
    // Toque no botão "Acionar RTH" da notificação abre o app e pede confirmação.
    FlightAlertManager.instance.setActionTapHandler(() {
      skyFlyMessengerKey.currentState?.showSnackBar(
        const SnackBar(
          content: Text(
            'Toque em ACIONAR RTH no aviso de voo para confirmar o retorno.',
          ),
          duration: Duration(seconds: 5),
        ),
      );
    });
  }

  @override
  void dispose() {
    if (identical(_skyFlyController, _controller)) {
      _skyFlyController = null;
    }
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _controller,
      child: MaterialApp(
        title: 'SkyFly L900',
        debugShowCheckedModeBanner: false,
        navigatorKey: skyFlyNavigatorKey,
        scaffoldMessengerKey: skyFlyMessengerKey,
        theme: DjiTheme.darkTheme,
        home: const HomeScreen(),
      ),
    );
  }
}

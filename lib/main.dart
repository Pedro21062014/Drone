import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'core/managers/drone_controller.dart';
import 'core/theme/dji_theme.dart';
import 'ui/screens/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  runApp(const SkyFlyApp());
}

class SkyFlyApp extends StatelessWidget {
  const SkyFlyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => DroneController(),
      child: MaterialApp(
        title: 'SkyFly L900',
        debugShowCheckedModeBanner: false,
        theme: DjiTheme.darkTheme,
        home: const HomeScreen(),
      ),
    );
  }
}

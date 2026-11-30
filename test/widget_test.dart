import 'package:flutter_test/flutter_test.dart';
import 'package:skyfly_l900/core/managers/smart_battery_rth_manager.dart';
import 'package:skyfly_l900/core/models/drone_telemetry.dart';
import 'package:skyfly_l900/core/models/flight_settings.dart';
import 'package:skyfly_l900/main.dart';

void main() {
  test('SmartBatteryRTHManager calcula reserva amarela e alerta crítico', () {
    final manager = SmartBatteryRTHManager();
    const settings = FlightSettings(
      autoRthAltitudeMeters: 30.0,
      rthReturnSpeedMs: 6.0,
      rthSafetyMarginPercent: 12.0,
      criticalBatteryPercent: 20.0,
    );

    // Drone longe (300m) com bateria alta (80%) -> normal
    final normal = manager.evaluate(
      telemetry: const DroneTelemetry(
        isMotorsArmed: true,
        altitudeMeters: 20.0,
        distanceToHomeMeters: 300.0,
        batteryPercent: 80.0,
        batteryVoltage: 7.95,
      ),
      settings: settings,
    );
    expect(normal.alertLevel, SmartBatteryAlertLevel.normal);
    expect(normal.requiredRthBatteryPercent, greaterThan(15.0));

    // Drone longe (300m) com bateria baixa (19%) -> Auto-RTH crítico
    final critical = manager.evaluate(
      telemetry: const DroneTelemetry(
        isMotorsArmed: true,
        altitudeMeters: 20.0,
        distanceToHomeMeters: 300.0,
        batteryPercent: 19.0,
        batteryVoltage: 6.95,
      ),
      settings: settings,
    );
    expect(critical.alertLevel, SmartBatteryAlertLevel.criticalAutoRth);
  });

  testWidgets('SkyFlyApp renderiza HomeScreen com botão GO FLY', (tester) async {
    await tester.pumpWidget(const SkyFlyApp());
    expect(find.text('GO FLY'), findsOneWidget);
    expect(find.text('LYZRC L900 PRO'), findsOneWidget);
  });
}

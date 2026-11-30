import 'package:flutter_test/flutter_test.dart';
import 'package:skyfly_l900/core/managers/smart_battery_rth_manager.dart';
import 'package:skyfly_l900/core/models/drone_telemetry.dart';
import 'package:skyfly_l900/core/models/flight_settings.dart';
import 'package:skyfly_l900/core/protocol/l900_protocol_config.dart';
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

  test('L900ProtocolConfig gera pacotes binários FH< exatos do RxDrone 1.0.34', () {
    final rocker = L900ProtocolConfig.buildFhRockerPacket(
      roll: 0x80,
      pitch: 0x80,
      throttle: 0x80,
      yaw: 0x80,
    );
    expect(rocker.length, 11);
    expect(rocker.sublist(0, 4), [0x46, 0x48, 0x3C, 0x6A]);
    // XOR(0x6A, 0x04, 0x00, 0x80, 0x80, 0x80, 0x80) = 0x6E
    expect(rocker[10], 0x6E);

    final takeoff = L900ProtocolConfig.buildFhCommandPacket(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataTakeoff,
    );
    expect(takeoff.length, 8);
    expect(takeoff.sublist(0, 7), [0x46, 0x48, 0x3C, 0x68, 0x01, 0x00, 0x01]);
    // XOR(0x68, 0x01, 0x00, 0x01) = 0x68
    expect(takeoff[7], 0x68);
  });
}

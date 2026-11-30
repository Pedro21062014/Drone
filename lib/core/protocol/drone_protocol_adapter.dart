import 'dart:async';
import 'dart:typed_data';
import '../models/drone_telemetry.dart';
import '../models/waypoint_model.dart';

/// Valores normalizados dos eixos de controle (-1.0 a +1.0).
class ControlInput {
  final double throttle; // -1.0 (descer) a +1.0 (subir)
  final double yaw; // -1.0 (girar esq) a +1.0 (girar dir)
  final double pitch; // -1.0 (trás) a +1.0 (frente)
  final double roll; // -1.0 (esquerda) a +1.0 (direita)
  final bool headless;

  const ControlInput({
    this.throttle = 0.0,
    this.yaw = 0.0,
    this.pitch = 0.0,
    this.roll = 0.0,
    this.headless = false,
  });

  bool get isNeutral =>
      throttle.abs() < 0.02 &&
      yaw.abs() < 0.02 &&
      pitch.abs() < 0.02 &&
      roll.abs() < 0.02;
}

class OrbitConfig {
  final double centerLat;
  final double centerLng;
  final double radiusMeters;
  final double speedMs;
  final double altitudeMeters;
  final bool clockwise;

  const OrbitConfig({
    required this.centerLat,
    required this.centerLng,
    this.radiusMeters = 12.0,
    this.speedMs = 3.0,
    this.altitudeMeters = 20.0,
    this.clockwise = true,
  });
}

/// Camada isolada de protocolo para comunicação com o LYZRC L900 / L900 Pro
/// (sem qualquer dependência de DJI Mobile SDK).
abstract class DroneProtocolAdapter {
  Stream<DroneTelemetry> get telemetryStream;
  Stream<Uint8List> get videoFrameStream;
  Stream<DroneEventMessage> get eventStream;
  bool get isSimulated;

  Future<bool> connect();
  Future<void> disconnect();

  /// Enviado continuamente a 20–25 Hz. Quando neutro, envia pacote keepalive.
  void sendControl(ControlInput input);

  Future<void> takeoff();
  Future<void> land();
  Future<void> triggerRth();
  Future<void> cancelRth();
  Future<void> emergencyStop();

  Future<void> setHeadless(bool enabled);
  Future<void> setGpsMode(bool enabled);
  Future<void> calibrateGyro();
  Future<void> calibrateCompass();

  Future<void> startOrbit(OrbitConfig config);
  Future<void> stopOrbit();

  Future<void> updateFollowMeTarget({
    required double phoneLat,
    required double phoneLng,
    required double minDistanceMeters,
    required double targetAltitudeMeters,
  });
  Future<void> stopFollowMe();

  Future<void> startWaypoints(List<WaypointItem> waypoints);
  Future<void> pauseWaypoints();
  Future<void> cancelWaypoints();

  Future<void> capturePhoto();
  Future<void> toggleVideoRecording(bool start);
  Future<void> setGimbalTilt(double degrees);
  Future<void> switchCamera(bool useDownwardCamera);

  void dispose();
}

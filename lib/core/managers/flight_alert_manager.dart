import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Tipo de aviso emitido para o piloto (banner no HUD + som no aparelho).
enum FlightAlertKind {
  geofenceEntry, // entrando em zona GEO restrita
  geofenceApproach, // aproximando da borda de zona restrita
  geofenceExit, // saindo da zona (avisar que normalizou)
  windStrong, // vento forte estimado
  windGust, // rajada / variação brusca
  rthBattery, // bateria só dá para o retorno
  rthCritical, // bateria crítica
  linkLoss, // perda de sinal Wi-Fi/telemetria
  gpsWeak, // poucos satélites / perda de GPS
  altitudeLimit, // limite de altitude configurado
  distanceLimit, // limite de distância configurado
  obstacle, // obstáculo próximo (frenagem ativa)
  confirmation, // precisa de confirmação do piloto (não age sozinho)
}

enum FlightAlertSeverity { info, caution, warning, critical }

class FlightAlert {
  final String id;
  final FlightAlertKind kind;
  final FlightAlertSeverity severity;
  final String title;
  final String detail;

  /// Quando `true` o app NUNCA executa a ação sozinho: mostra um aviso sonoro
  /// e o piloto precisa tocar no botão para acionar (ex: RTH).
  final bool requiresConfirmation;
  final String? actionLabel;
  final DateTime emittedAt;

  const FlightAlert({
    required this.id,
    required this.kind,
    required this.severity,
    required this.title,
    required this.detail,
    this.requiresConfirmation = false,
    this.actionLabel,
    required this.emittedAt,
  });
}

/// Gerador de padrões de áudio WAV sintéticos (sem assets externos, sem
/// dependência de player nativo). Cada severidade tem um timbre próprio, o que
/// resolve o "apitar no celular" de forma offline e determinística.
class AlertToneRenderer {
  static const int _sampleRate = 22050;

  /// Beeps ascendentes de alerta (curtos). 0.0-1.0 normalizado.
  static Uint8List beepSequence({
    required List<double> freqs,
    required int msPerBeep,
    int gapMs = 60,
    double volume = 0.55,
  }) {
    final totalMs =
        freqs.length * msPerBeep + (freqs.length - 1).clamp(0, 999) * gapMs;
    final totalSamples = (_sampleRate * totalMs / 1000).round();
    final pcm = Int16List(totalSamples);
    int cursor = 0;
    for (int b = 0; b < freqs.length; b++) {
      final n = (_sampleRate * msPerBeep / 1000).round();
      final f = freqs[b];
      for (int i = 0; i < n && cursor < totalSamples; i++, cursor++) {
        final t = i / _sampleRate;
        final env = math.min(1.0, math.min(i / 120.0, (n - i) / 220.0));
        final v = math.sin(2 * math.pi * f * t) * env * volume;
        pcm[cursor] = (v * 32767).clamp(-32768, 32767).toInt();
      }
      cursor += (_sampleRate * gapMs / 1000).round();
      if (cursor >= totalSamples) break;
    }
    return _wavFromPcm16(pcm);
  }

  /// Sirene curta ascendente/descendente para alertas críticos.
  static Uint8List siren({double seconds = 1.2, double volume = 0.5}) {
    final n = (_sampleRate * seconds).round();
    final pcm = Int16List(n);
    for (int i = 0; i < n; i++) {
      final t = i / _sampleRate;
      final f = 720 + 380 * math.sin(2 * math.pi * 1.4 * t);
      final env = math.min(1.0, math.min(i / 200.0, (n - i) / 400.0));
      final v = math.sin(2 * math.pi * f * t) * env * volume;
      pcm[i] = (v * 32767).clamp(-32768, 32767).toInt();
    }
    return _wavFromPcm16(pcm);
  }

  static Uint8List _wavFromPcm16(Int16List pcm) {
    final bytes = BytesBuilder(copy: false);
    final dataLen = pcm.length * 2;
    void writeString(String s) => bytes.add(s.codeUnits);
    void writeU32(int v) =>
        bytes.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
    void writeU16(int v) => bytes.add([v & 0xFF, (v >> 8) & 0xFF]);

    writeString('RIFF');
    writeU32((36 + dataLen).toInt());
    writeString('WAVE');
    writeString('fmt ');
    writeU32(16);
    writeU16(1); // PCM
    writeU16(1); // mono
    writeU32(_sampleRate);
    writeU32(_sampleRate * 2);
    writeU16(2);
    writeU16(16);
    writeString('data');
    writeU32(dataLen.toInt());
    final byteData = ByteData(dataLen);
    for (int i = 0; i < pcm.length; i++) {
      byteData.setInt16(i * 2, pcm[i], Endian.little);
    }
    bytes.add(byteData.buffer.asUint8List());
    return bytes.toBytes();
  }
}

/// Índice de sons do app (arquivos gerados no primeiro uso em documents).
enum AlertSoundId { caution, warning, critical, rthAsk, confirm }

class FlightAlertManager {
  FlightAlertManager._();
  static final FlightAlertManager instance = FlightAlertManager._();

  final StreamController<FlightAlert> _controller =
      StreamController<FlightAlert>.broadcast();

  bool _initialized = false;
  bool _notificationsAllowed = true;
  Map<AlertSoundId, String> _soundPaths = const {};
  Directory? _overrideRoot;
  VoidCallback? _onActionTap;

  Stream<FlightAlert> get stream => _controller.stream;
  bool get initialized => _initialized;
  Map<AlertSoundId, String> get soundPaths => _soundPaths;

  void setOverrideRootDirForTest(Directory? dir) => _overrideRoot = dir;

  static const String androidChannelId = 'skyfly_flight_alerts';
  static const String androidChannelName = 'Alertas de Voo SkyFly';
  static const String androidChannelDesc =
      'Zonas GEO, vento forte, bateria para RTH e limites de voo';

  /// Inicialização mínima: gera os arquivos de som e marca o serviço pronto.
  /// Nenhuma permissão de sistema é pedida aqui (evita travar o app no boot ou
  /// em testes); as permissões são pedidas no primeiro alerta/uso do álbum.
  Future<void> init() async {
    await _ensureSounds();
    _initialized = true;
  }

  /// Gera (uma única vez) os arquivos WAV de alerta no diretório do app.
  Future<void> _ensureSounds() async {
    if (_soundPaths.isNotEmpty) return;
    try {
      final root = await _soundsDir();
      if (root == null) return;
      final files = <AlertSoundId, Uint8List>{
        AlertSoundId.caution: AlertToneRenderer.beepSequence(
          freqs: const [1046.5],
          msPerBeep: 140,
        ),
        AlertSoundId.warning: AlertToneRenderer.beepSequence(
          freqs: const [880.0, 1174.7],
          msPerBeep: 150,
          gapMs: 70,
        ),
        AlertSoundId.critical: AlertToneRenderer.siren(),
        AlertSoundId.rthAsk: AlertToneRenderer.beepSequence(
          freqs: const [659.3, 880.0, 659.3],
          msPerBeep: 170,
          gapMs: 90,
        ),
        AlertSoundId.confirm: AlertToneRenderer.beepSequence(
          freqs: const [1174.7],
          msPerBeep: 90,
        ),
      };
      final paths = <AlertSoundId, String>{};
      for (final entry in files.entries) {
        final f = File('${root.path}/alert_${entry.key.name}.wav');
        if (!await f.exists() || await f.length() != entry.value.length) {
          await f.writeAsBytes(entry.value, flush: true);
        }
        paths[entry.key] = f.path;
      }
      _soundPaths = paths;
    } catch (_) {}
  }

  /// Registra o handler do botão "Acionar RTH" da notificação.
  void setActionTapHandler(VoidCallback handler) => _onActionTap = handler;

  VoidCallback? get actionTapHandler => _onActionTap;

  bool get notificationsAllowed => _notificationsAllowed;

  Future<Directory?> _soundsDir() async {
    if (_overrideRoot != null) {
      final d = Directory('${_overrideRoot!.path}/alerts');
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    }
    try {
      final docs = await _getDocs();
      if (docs == null) return null;
      final d = Directory('${docs.path}/skyfly_alerts');
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    } catch (_) {
      return null;
    }
  }

  Future<Directory?> _getDocs() async {
    try {
      return await getApplicationDocumentsDirectory();
    } catch (_) {
      return null;
    }
  }

  void setNotificationsAllowed(bool allowed) {
    _notificationsAllowed = allowed;
  }

  static AlertSoundId soundForSeverity(FlightAlertSeverity sev) {
    switch (sev) {
      case FlightAlertSeverity.info:
        return AlertSoundId.confirm;
      case FlightAlertSeverity.caution:
        return AlertSoundId.caution;
      case FlightAlertSeverity.warning:
        return AlertSoundId.warning;
      case FlightAlertSeverity.critical:
        return AlertSoundId.critical;
    }
  }

  static String soundFileForSeverity(FlightAlertSeverity sev) =>
      'alert_${soundForSeverity(sev).name}.wav';

  /// Emite o alerta para a UI. O som fica a cargo da camada de UI
  /// (`FlightAlertBanner` usa `SystemSound` + padrão próprio), o que mantém o
  /// core livre de plugins nativos e 100% testável.
  Future<void> emit(FlightAlert alert, {bool systemNotification = true}) async {
    if (_controller.isClosed) return;
    _controller.add(alert);
    if (!systemNotification || !_notificationsAllowed) return;
    try {
      await _alertsChannel.invokeMethod('showFlightAlert', {
        'title': alert.title,
        'body': alert.detail,
        'critical': alert.severity == FlightAlertSeverity.critical,
        'askRth': alert.requiresConfirmation,
      });
    } catch (_) {}
  }

  static const MethodChannel _alertsChannel =
      MethodChannel('com.skyfly.l900/alerts');

  Future<void> dispose() async {
    await _controller.close();
  }
}

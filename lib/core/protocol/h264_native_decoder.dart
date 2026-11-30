import 'dart:async';
import 'package:flutter/services.dart';

class _PendingDecodeItem {
  final Uint8List data;
  final bool isHevc;
  final bool isCritical;
  final Completer<Uint8List?> completer = Completer<Uint8List?>();

  _PendingDecodeItem({
    required this.data,
    required this.isHevc,
    required this.isCritical,
  });
}

/// Ponte nativa zero-dependências para decodificar quadros H.264 / H.265 Annex-B
/// via MediaCodec (Android) ou VideoToolbox (iOS) e devolver bytes JPEG prontos
/// para o `DroneCameraFeed`.
/// Preserva SPS/PPS/VPS e keyframes IDR em fila serializada sem descartar bursts.
class H264NativeDecoder {
  static const _channel = MethodChannel('com.skyfly.l900/video_decoder');

  final List<_PendingDecodeItem> _pending = [];
  bool _running = false;
  bool _disposed = false;

  Future<Uint8List?> decodeAnnexB(Uint8List annexB, {bool isHevc = false}) {
    if (_disposed || annexB.length < 5) {
      return Future<Uint8List?>.value(null);
    }

    final critical = _containsConfigOrIdr(annexB, isHevc: isHevc);

    // Mantém latência mínima substituindo apenas P-frames antigos não-críticos na fila
    if (!critical) {
      final dropIdx = _pending.indexWhere((e) => !e.isCritical);
      if (dropIdx >= 0) {
        final dropped = _pending.removeAt(dropIdx);
        if (!dropped.completer.isCompleted) dropped.completer.complete(null);
      }
    }

    // Evita crescimento ilimitado mesmo em bursts de keyframes
    if (_pending.length >= 6) {
      final dropped = _pending.removeAt(0);
      if (!dropped.completer.isCompleted) dropped.completer.complete(null);
    }

    final item = _PendingDecodeItem(
      data: annexB,
      isHevc: isHevc,
      isCritical: critical,
    );
    _pending.add(item);
    _pump();
    return item.completer.future;
  }

  void _pump() async {
    if (_running || _disposed) return;
    _running = true;
    try {
      while (_pending.isNotEmpty && !_disposed) {
        final item = _pending.removeAt(0);
        Uint8List? result;
        try {
          result = await _channel.invokeMethod<Uint8List>(
            'decodeAnnexB',
            <String, dynamic>{
              'data': item.data,
              'isHevc': item.isHevc,
            },
          );
        } catch (_) {
          result = null;
        }
        if (!item.completer.isCompleted) {
          item.completer.complete(result);
        }
      }
    } finally {
      _running = false;
      if (_pending.isNotEmpty && !_disposed) {
        _pump();
      }
    }
  }

  static bool _containsConfigOrIdr(Uint8List data, {required bool isHevc}) {
    for (int i = 0; i + 4 < data.length; i++) {
      int nalOffset = -1;
      if (data[i] == 0x00 &&
          data[i + 1] == 0x00 &&
          data[i + 2] == 0x00 &&
          data[i + 3] == 0x01) {
        nalOffset = i + 4;
      } else if (data[i] == 0x00 && data[i + 1] == 0x00 && data[i + 2] == 0x01) {
        nalOffset = i + 3;
      }
      if (nalOffset >= 0 && nalOffset < data.length) {
        final b = data[nalOffset];
        if (!isHevc) {
          final nt = b & 0x1F;
          if (nt == 5 || nt == 7 || nt == 8) return true;
        } else {
          final nt = (b >> 1) & 0x3F;
          if (nt == 32 || nt == 33 || nt == 34 || (nt >= 16 && nt <= 21)) {
            return true;
          }
        }
        i = nalOffset;
      }
    }
    return false;
  }

  Future<void> reset() async {
    while (_pending.isNotEmpty) {
      final item = _pending.removeAt(0);
      if (!item.completer.isCompleted) item.completer.complete(null);
    }
    try {
      await _channel.invokeMethod('reset');
    } catch (_) {}
  }

  void dispose() {
    _disposed = true;
    reset();
  }
}

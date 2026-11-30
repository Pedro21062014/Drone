import 'package:flutter/services.dart';

/// Ponte nativa zero-dependências para decodificar quadros H.264 / H.265 Annex-B
/// via MediaCodec (Android) ou VideoToolbox (iOS) e devolver bytes JPEG prontos
/// para o `DroneCameraFeed`.
class H264NativeDecoder {
  static const _channel = MethodChannel('com.skyfly.l900/video_decoder');

  bool _decoding = false;
  bool _disposed = false;

  Future<Uint8List?> decodeAnnexB(Uint8List annexB, {bool isHevc = false}) async {
    if (_disposed || _decoding || annexB.length < 5) return null;
    _decoding = true;
    try {
      final result = await _channel.invokeMethod<Uint8List>(
        'decodeAnnexB',
        <String, dynamic>{
          'data': annexB,
          'isHevc': isHevc,
        },
      );
      return result;
    } catch (_) {
      return null;
    } finally {
      _decoding = false;
    }
  }

  Future<void> reset() async {
    try {
      await _channel.invokeMethod('reset');
    } catch (_) {}
  }

  void dispose() {
    _disposed = true;
    reset();
  }
}

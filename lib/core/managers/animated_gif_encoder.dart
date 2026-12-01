import 'dart:convert';
import 'dart:typed_data';

/// Codificador GIF89a animado escrito em Dart puro (zero dependências).
///
/// Usado para transformar os clipes (sequência de quadros JPEG do feed) em um
/// arquivo animado que o app Fotos (iOS) e a Galeria (Android) reproduzem,
/// sem precisar de ffmpeg/MediaCodec.
class AnimatedGifEncoder {
  /// Paleta fixa 3-3-2 bits (256 cores) — suficiente para o feed aéreo e
  /// mantém o encode rápido o bastante para ser feito no aparelho.
  static Uint8List _palette() {
    final table = Uint8List(768);
    for (int i = 0; i < 256; i++) {
      final r = ((i >> 5) & 0x07) * 255 ~/ 7;
      final g = ((i >> 2) & 0x07) * 255 ~/ 7;
      final b = (i & 0x03) * 255 ~/ 3;
      table[i * 3] = r;
      table[i * 3 + 1] = g;
      table[i * 3 + 2] = b;
    }
    return table;
  }

  static int _quantize(int r, int g, int b) {
    final ri = (r * 7 + 127) ~/ 255;
    final gi = (g * 7 + 127) ~/ 255;
    final bi = (b * 3 + 127) ~/ 255;
    return (ri << 5) | (gi << 2) | bi;
  }

  /// Codifica [frames] (RGBA, mesma dimensão) em um GIF animado.
  ///
  /// [delayCentiseconds] é o tempo de cada quadro em centésimos de segundo.
  /// [maxColorDistance] controla o "pulo" de quadros idênticos consecutivos.
  static Uint8List encode({
    required List<Uint8List> frames,
    required int width,
    required int height,
    int delayCentiseconds = 33,
  }) {
    assert(frames.isNotEmpty, 'É necessário ao menos um quadro');
    final out = BytesBuilder(copy: false);

    // Header + Logical Screen Descriptor
    out.add(ascii.encode('GIF89a'));
    _writeU16(out, width);
    _writeU16(out, height);
    out.addByte(0xF7); // GCT presente, 256 cores
    out.addByte(0); // background color index
    out.addByte(0); // pixel aspect ratio
    out.add(_palette());

    // NETSCAPE2.0 — loop infinito
    out.add([0x21, 0xFF, 0x0B]);
    out.add(ascii.encode('NETSCAPE2.0'));
    out.add([0x03, 0x01, 0x00, 0x00, 0x00]);

    Uint8List? previous;
    for (final frame in frames) {
      final indices = Uint8List(width * height);
      int identical = 0;
      for (int i = 0, p = 0; i < indices.length; i++, p += 4) {
        final a = p + 3 < frame.length ? frame[p + 3] : 255;
        if (a == 0) {
          indices[i] = 0;
          continue;
        }
        final idx = _quantize(frame[p], frame[p + 1], frame[p + 2]);
        indices[i] = idx;
        if (previous != null && previous[i] == idx) identical++;
      }
      // Quadro praticamente idêntico ao anterior: reaproveita o atraso.
      final isDup = previous != null && identical > indices.length * 0.985;
      previous = indices;
      if (isDup) continue;

      // Graphic Control Extension
      out.add([0x21, 0xF9, 0x04, 0x00]);
      _writeU16(out, delayCentiseconds);
      out.add([0x00, 0x00]);

      // Image Descriptor
      out.addByte(0x2C);
      _writeU16(out, 0);
      _writeU16(out, 0);
      _writeU16(out, width);
      _writeU16(out, height);
      out.addByte(0x00); // sem LCT, sem interlace

      _writeLzw(out, indices);
    }

    out.addByte(0x3B); // Trailer
    return out.toBytes();
  }

  static void _writeU16(BytesBuilder out, int v) {
    out.addByte(v & 0xFF);
    out.addByte((v >> 8) & 0xFF);
  }

  /// LZW do GIF com tamanho mínimo de código 8 (paleta de 256 cores).
  static void _writeLzw(BytesBuilder out, Uint8List indices) {
    out.addByte(8);
    final data = BytesBuilder(copy: false);
    final bitBuffer = _BitWriter(data);

    const clearCode = 256;
    const endCode = 257;
    int nextCode = 258;
    int codeSize = 9;
    final dict = <String, int>{};

    bitBuffer.write(clearCode, codeSize);
    int? current;
    for (final idx in indices) {
      if (current == null) {
        current = idx;
        continue;
      }
      final key = '$current,$idx';
      final existing = dict[key];
      if (existing != null) {
        current = existing;
      } else {
        bitBuffer.write(current, codeSize);
        dict[key] = nextCode;
        nextCode++;
        if (nextCode > (1 << codeSize)) {
          if (codeSize < 12) {
            codeSize++;
          } else {
            bitBuffer.write(clearCode, codeSize);
            dict.clear();
            nextCode = 258;
            codeSize = 9;
          }
        }
        current = idx;
      }
    }
    if (current != null) bitBuffer.write(current, codeSize);
    bitBuffer.write(endCode, codeSize);
    bitBuffer.flush();

    final bytes = data.toBytes();
    // Blocos de até 255 bytes.
    for (int i = 0; i < bytes.length; i += 255) {
      final chunk = bytes.sublist(i, (i + 255 > bytes.length) ? bytes.length : i + 255);
      out.addByte(chunk.length);
      out.add(chunk);
    }
    out.addByte(0x00); // terminator
  }
}

class _BitWriter {
  _BitWriter(this.out);
  final BytesBuilder out;
  int _acc = 0;
  int _bits = 0;

  void write(int code, int size) {
    _acc |= (code & ((1 << size) - 1)) << _bits;
    _bits += size;
    while (_bits >= 8) {
      out.addByte(_acc & 0xFF);
      _acc >>= 8;
      _bits -= 8;
    }
  }

  void flush() {
    if (_bits > 0) {
      out.addByte(_acc & 0xFF);
      _acc = 0;
      _bits = 0;
    }
  }
}

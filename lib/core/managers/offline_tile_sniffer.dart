import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Detecta tiles de satélite que o servidor devolve **sem imagem**: o clássico
/// cartão cinza com o texto "Map data not yet available" (rodapé das imagens
/// ESRI/ArcGIS em níveis de zoom onde não existe cobertura).
///
/// Antes esse cartão era aceito como tile válido — gravado no cache offline e
/// exibido no replay, dando a impressão de mapa quebrado quando o piloto
/// aproximava o zoom ("Map data not yet available" no resumo de voo). Agora
/// ele é rejeitado: o app desce para o zoom pai (imagem real que já está no
/// cache), tenta a camada alternativa e, em último caso, mostra o placeholder
/// próprio do app (grade escura) — nunca o texto em inglês do provedor.
class OfflineTileSniffer {
  OfflineTileSniffer._();

  /// Tile menor que isso é sempre inválido (erro/vazio).
  static const int _minBytes = 64;

  /// Acima deste tamanho o tile certamente tem imagem real (o cartão cinza
  /// pesa ~2,5 KB), então nem decodificamos para não gastar CPU à toa.
  static const int _maxPlaceholderBytes = 14000;

  /// Largura amostrada ao decodificar (reduz o custo do decode).
  static const int _sample = 64;

  /// Retorna `true` quando o arquivo baixado é o cartão "sem imagem".
  static bool isPlaceholderCard(Uint8List bytes) {
    if (bytes.length < _minBytes) return false;
    if (bytes.length > _maxPlaceholderBytes) return false;

    // Só inspecionamos JPEG (é o formato dos provedores de satélite/ruas).
    final isJpeg = bytes.length > 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF;
    if (!isJpeg) return false;

    try {
      final decoded = img.decodeJpg(bytes);
      if (decoded == null) return false;
      final small = img.copyResize(
        decoded,
        width: _sample,
        height: _sample,
        interpolation: img.Interpolation.nearest,
      );

      int grayCount = 0;
      int whiteCount = 0;
      int darkCount = 0;
      int total = 0;
      int minLuma = 255;
      int maxLuma = 0;
      for (final p in small) {
        final r = p.r.toInt();
        final g = p.g.toInt();
        final b = p.b.toInt();
        final luma = ((r + g + b) / 3).round();
        if (luma < minLuma) minLuma = luma;
        if (luma > maxLuma) maxLuma = luma;
        total++;
        final isGrayish = (r - g).abs() <= 14 && (g - b).abs() <= 14;
        if (isGrayish && luma >= 160 && luma <= 225) grayCount++;
        if (luma >= 235) whiteCount++;
        if (luma <= 110) darkCount++;
      }
      if (total == 0) return false;

      final grayRatio = grayCount / total;
      final whiteRatio = whiteCount / total;
      final darkRatio = darkCount / total;

      // Cartão ESRI: fundo cinza claro dominante, quase nada de cor/escuro,
      // e um punhado de pixels brancos (o texto). Terreno real tem muito mais
      // variação de cor e de brilho.
      final isGrayCard = grayRatio >= 0.85 &&
          darkRatio <= 0.02 &&
          maxLuma - minLuma <= 90 &&
          whiteRatio >= 0.0015 &&
          whiteRatio <= 0.20;
      return isGrayCard;
    } catch (_) {
      return false;
    }
  }
}

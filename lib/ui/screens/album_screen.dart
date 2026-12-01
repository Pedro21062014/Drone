import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/flight_log.dart';
import '../../core/theme/dji_theme.dart';
import '../widgets/liquid_glass.dart';

/// Álbum de Mídia interno (Tudo | Fotos | Vídeos | Favoritos) com miniaturas
/// reais, reprodutor de fotos e clipes do feed e exportação para o app Fotos.
///
/// No iPhone os controles usam Liquid Glass (vidro líquido com desfoque do
/// fundo); no Android mantém o padrão escuro do DJI Fly.
class AlbumScreen extends StatefulWidget {
  const AlbumScreen({super.key});

  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends State<AlbumScreen> {
  int _filter = 0; // 0: Tudo, 1: Fotos, 2: Vídeos, 3: Favoritos
  String? _exportingId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<DroneController>().refreshMediaAlbum();
      }
    });
  }

  String _formatDuration(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  File? _resolvePreviewFile(CapturedMediaItem item) {
    final path = item.filePath;
    if (path == null || path.isEmpty) return null;
    if (item.type == MediaType.photo) {
      final f = File(path);
      return f.existsSync() ? f : null;
    }
    final firstFrame = File('$path/frame_000001.jpg');
    if (firstFrame.existsSync()) return firstFrame;
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    final frames = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return frames.isNotEmpty ? frames.first : null;
  }

  void _openViewer(BuildContext context, CapturedMediaItem item) {
    showDialog(
      context: context,
      barrierColor: Colors.black87,
      builder: (_) => _MediaPreviewDialog(item: item),
    );
  }

  Future<void> _download(BuildContext context, CapturedMediaItem item) async {
    final ctrl = context.read<DroneController>();
    setState(() => _exportingId = item.id);
    final result = await ctrl.saveMediaToGallery(item.id);
    if (!mounted) return;
    setState(() => _exportingId = null);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          backgroundColor: result.ok
              ? const Color(0xEB0E2A1C)
              : const Color(0xEB2A1414),
          content: Row(
            children: [
              Icon(
                result.ok ? Icons.check_circle : Icons.error_outline,
                color: result.ok ? DjiTheme.djiGreen : DjiTheme.djiRed,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  result.message,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              if (result.ok)
                TextButton(
                  onPressed: () => _showExportHelp(context),
                  child: const Text('Como abrir'),
                ),
            ],
          ),
        ),
      );
  }

  void _showExportHelp(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Onde está o arquivo?', style: TextStyle(fontSize: 15)),
        content: const Text(
          'A foto foi salva no app Fotos (iPhone) ou na Galeria (Android), na pasta '
          '"SkyFly L900".\n\nOs clipes do L900 são gravados como sequência de quadros '
          'e são exportados como GIF animado — abre direto em Fotos e pode ser '
          'enviado por WhatsApp, Instagram ou Arquivos.',
          style: TextStyle(color: Colors.white70, fontSize: 12.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Entendi'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DroneController>();
    final all = ctrl.mediaItems;
    final items = all.where((m) {
      if (_filter == 1) return m.type == MediaType.photo;
      if (_filter == 2) return m.type == MediaType.video;
      if (_filter == 3) return m.isFavorite;
      return true;
    }).toList();

    final isIOS = LiquidGlass.isAvailablePlatform;
    final photoCount = all.where((m) => m.type == MediaType.photo).length;
    final videoCount = all.where((m) => m.type == MediaType.video).length;
    final favCount = all.where((m) => m.isFavorite).length;

    return Scaffold(
      backgroundColor: DjiTheme.backgroundDark,
      extendBodyBehindAppBar: isIOS,
      appBar: AppBar(
        backgroundColor: isIOS ? Colors.transparent : DjiTheme.surfaceDark,
        elevation: 0,
        title: const Text('Álbum de Mídia', style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: 'Abrir app de Fotos',
            icon: const Icon(Icons.photo_library_outlined),
            onPressed: () => _showExportHelp(context),
          ),
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0B0E14), Color(0xFF141A26)],
          ),
        ),
        child: SafeArea(
          top: !isIOS,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                child: isIOS
                    ? LiquidGlassSegmentedBar<int>(
                        header: null,
                        segments: [
                          (value: 0, label: 'Tudo', icon: Icons.grid_view_rounded),
                          (value: 1, label: 'Fotos', icon: Icons.photo_outlined),
                          (value: 2, label: 'Vídeos', icon: Icons.videocam_outlined),
                          (
                            value: 3,
                            label: 'Favoritos',
                            icon: Icons.favorite_border
                          ),
                        ],
                        selected: _filter,
                        onChanged: (v) => setState(() => _filter = v),
                      )
                    : SegmentedButton<int>(
                        segments: const [
                          ButtonSegment(value: 0, label: Text('Tudo')),
                          ButtonSegment(value: 1, label: Text('Fotos')),
                          ButtonSegment(value: 2, label: Text('Vídeos')),
                          ButtonSegment(value: 3, label: Text('Favoritos')),
                        ],
                        selected: {_filter},
                        onSelectionChanged: (v) =>
                            setState(() => _filter = v.first),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Text(
                      '$photoCount fotos • $videoCount vídeos • $favCount favoritos',
                      style: const TextStyle(
                          color: DjiTheme.textSecondary, fontSize: 11),
                    ),
                    const Spacer(),
                    const Icon(Icons.cloud_download_outlined,
                        size: 13, color: DjiTheme.djiGreen),
                    const SizedBox(width: 4),
                    const Text(
                      'toque em ⤓ para salvar em Fotos',
                      style:
                          TextStyle(color: DjiTheme.djiGreen, fontSize: 11),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: items.isEmpty
                    ? const Center(
                        child: Text(
                          'Nenhuma mídia encontrada.',
                          style: TextStyle(color: DjiTheme.textSecondary),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.all(12),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 230,
                          childAspectRatio: 1.25,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                        ),
                        itemCount: items.length,
                        itemBuilder: (ctx, idx) {
                          final item = items[idx];
                          final previewFile = _resolvePreviewFile(item);
                          final isExporting = _exportingId == item.id;

                          return GestureDetector(
                            onTap: () => _openViewer(context, item),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(isIOS ? 20 : 10),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: DjiTheme.surfaceDark,
                                  borderRadius:
                                      BorderRadius.circular(isIOS ? 20 : 10),
                                  border: Border.all(
                                    color: isIOS
                                        ? Colors.white24
                                        : Colors.white12,
                                  ),
                                ),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (previewFile != null)
                                      Image.file(
                                        previewFile,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            const SizedBox.shrink(),
                                      ),
                                    Container(
                                      decoration: const BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Color(0x66000000),
                                            Color(0x22000000),
                                            Color(0xCC000000),
                                          ],
                                        ),
                                      ),
                                    ),
                                    if (item.type == MediaType.video)
                                      Center(
                                        child: Container(
                                          width: 34,
                                          height: 34,
                                          decoration: const BoxDecoration(
                                            color: Color(0x99000000),
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Icon(
                                            Icons.play_arrow,
                                            color: Colors.white,
                                            size: 20,
                                          ),
                                        ),
                                      ),
                                    Positioned(
                                      top: 6,
                                      left: 6,
                                      right: 6,
                                      child: Row(
                                        children: [
                                          Icon(
                                            item.type == MediaType.video
                                                ? Icons.videocam
                                                : Icons.photo_camera,
                                            color: DjiTheme.primaryBlue,
                                            size: 16,
                                          ),
                                          if (item.type == MediaType.video &&
                                              item.durationSeconds > 0) ...[
                                            const SizedBox(width: 4),
                                            Text(
                                              _formatDuration(
                                                  item.durationSeconds),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 10,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                          const Spacer(),
                                          _GlassAction(
                                            isIOS: isIOS,
                                            icon: isExporting
                                                ? null
                                                : Icons.download_rounded,
                                            color: Colors.white,
                                            busy: isExporting,
                                            tooltip:
                                                'Salvar no app Fotos / Galeria',
                                            onTap: isExporting
                                                ? null
                                                : () => _download(context, item),
                                          ),
                                          const SizedBox(width: 6),
                                          _GlassAction(
                                            isIOS: isIOS,
                                            icon: item.isFavorite
                                                ? Icons.favorite
                                                : Icons.favorite_border,
                                            color: item.isFavorite
                                                ? DjiTheme.djiRed
                                                : Colors.white70,
                                            tooltip: 'Favorito',
                                            onTap: () => ctrl
                                                .toggleMediaFavorite(item.id),
                                          ),
                                          const SizedBox(width: 6),
                                          _GlassAction(
                                            isIOS: isIOS,
                                            icon: Icons.delete_outline,
                                            color: Colors.white70,
                                            tooltip: 'Excluir',
                                            onTap: () =>
                                                ctrl.deleteMedia(item.id),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Positioned(
                                      left: 10,
                                      right: 10,
                                      bottom: 8,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            item.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12,
                                            ),
                                          ),
                                          Text(
                                            '${item.resolution} • ${DateFormat('dd/MM HH:mm').format(item.createdAt)}',
                                            style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 10,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GlassAction extends StatelessWidget {
  final bool isIOS;
  final IconData? icon;
  final Color color;
  final bool busy;
  final String tooltip;
  final VoidCallback? onTap;

  const _GlassAction({
    required this.isIOS,
    required this.icon,
    required this.color,
    required this.tooltip,
    this.busy = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final child = SizedBox(
      width: 26,
      height: 26,
      child: busy
          ? const Padding(
              padding: EdgeInsets.all(6),
              child: CircularProgressIndicator(
                strokeWidth: 1.6,
                color: Colors.white,
              ),
            )
          : Icon(icon ?? Icons.circle, color: color, size: 16),
    );
    final content = isIOS
        ? LiquidGlass(
            radius: 13,
            blur: 14,
            opacity: 0.26,
            child: child,
          )
        : Container(
            decoration: BoxDecoration(
              color: const Color(0x66000000),
              borderRadius: BorderRadius.circular(13),
            ),
            child: child,
          );
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: content,
      ),
    );
  }
}

class _MediaPreviewDialog extends StatefulWidget {
  final CapturedMediaItem item;

  const _MediaPreviewDialog({required this.item});

  @override
  State<_MediaPreviewDialog> createState() => _MediaPreviewDialogState();
}

class _MediaPreviewDialogState extends State<_MediaPreviewDialog> {
  List<File> _frames = [];
  int _frameIndex = 0;
  bool _playing = true;
  bool _exporting = false;
  Timer? _playTimer;

  @override
  void initState() {
    super.initState();
    _loadMedia();
  }

  @override
  void dispose() {
    _playTimer?.cancel();
    super.dispose();
  }

  void _loadMedia() {
    final path = widget.item.filePath;
    if (path == null || path.isEmpty) return;

    if (widget.item.type == MediaType.video) {
      final dir = Directory(path);
      if (!dir.existsSync()) return;
      final list = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.jpg'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      _frames = list;
      if (_frames.length > 1) {
        final intervalMs = widget.item.durationSeconds > 0
            ? ((widget.item.durationSeconds * 1000) ~/ _frames.length)
                .clamp(40, 250)
            : 66;
        _playTimer = Timer.periodic(
          Duration(milliseconds: intervalMs),
          (_) {
            if (!_playing || !mounted || _frames.isEmpty) return;
            setState(() {
              _frameIndex = (_frameIndex + 1) % _frames.length;
            });
          },
        );
      }
    } else {
      final f = File(path);
      if (f.existsSync()) {
        _frames = [f];
      }
    }
  }

  Future<void> _export(BuildContext context) async {
    setState(() => _exporting = true);
    final result = await context
        .read<DroneController>()
        .saveMediaToGallery(widget.item.id);
    if (!mounted) return;
    setState(() => _exporting = false);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          backgroundColor:
              result.ok ? const Color(0xEB0E2A1C) : const Color(0xEB2A1414),
          content: Text(
            result.message,
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final hasFile = _frames.isNotEmpty;
    final isIOS = LiquidGlass.isAvailablePlatform;

    final body = Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.item.title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: DjiTheme.djiGreen,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: _exporting ? null : () => _export(context),
                icon: _exporting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.black54,
                        ),
                      )
                    : const Icon(Icons.download_rounded,
                        size: 16, color: Color(0xFF06210F)),
                label: const Text(
                  'Salvar em Fotos',
                  style: TextStyle(fontSize: 12, color: Color(0xFF06210F)),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close, color: Colors.white70),
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(isIOS ? 16 : 8),
            child: Container(
              width: double.infinity,
              color: Colors.black,
              child: hasFile
                  ? InteractiveViewer(
                      child: Image.file(
                        _frames[_frameIndex.clamp(0, _frames.length - 1)],
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    )
                  : Center(
                      child: Text(
                        widget.item.filePath == null
                            ? 'Item de demonstração ou gravado sem frames recebidos da câmera.'
                            : 'Arquivo de mídia não encontrado no dispositivo.',
                        textAlign: TextAlign.center,
                        style:
                            const TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                    ),
            ),
          ),
        ),
        if (widget.item.type == MediaType.video && _frames.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                IconButton(
                  icon: Icon(
                    _playing ? Icons.pause : Icons.play_arrow,
                    color: Colors.white,
                  ),
                  onPressed: () => setState(() => _playing = !_playing),
                ),
                Expanded(
                  child: Slider(
                    value: _frameIndex.toDouble(),
                    min: 0,
                    max: (_frames.length - 1).toDouble(),
                    onChanged: (v) {
                      setState(() => _frameIndex = v.round());
                    },
                  ),
                ),
                Text(
                  '${_frameIndex + 1}/${_frames.length}',
                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                ),
              ],
            ),
          ),
      ],
    );

    return Dialog(
      backgroundColor: isIOS ? Colors.transparent : const Color(0xFF10131A),
      elevation: isIOS ? 0 : 24,
      insetPadding: const EdgeInsets.all(18),
      child: isIOS
          ? LiquidGlass(
              radius: 28,
              blur: 30,
              opacity: 0.34,
              padding: const EdgeInsets.all(12),
              child: Container(
                constraints:
                    const BoxConstraints(maxWidth: 680, maxHeight: 460),
                child: body,
              ),
            )
          : Container(
              constraints: const BoxConstraints(maxWidth: 680, maxHeight: 460),
              padding: const EdgeInsets.all(12),
              child: body,
            ),
    );
  }
}

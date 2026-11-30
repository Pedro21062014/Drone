import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../core/managers/drone_controller.dart';
import '../../core/models/flight_log.dart';
import '../../core/theme/dji_theme.dart';

/// Álbum de Mídia interno (Seção 6 do PDF DJI Fly: Tudo | Fotos | Vídeos | Favoritos).
class AlbumScreen extends StatefulWidget {
  const AlbumScreen({super.key});

  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends State<AlbumScreen> {
  int _filter = 0; // 0: Tudo, 1: Fotos, 2: Vídeos, 3: Favoritos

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

    return Scaffold(
      appBar: AppBar(
        backgroundColor: DjiTheme.surfaceDark,
        title: const Text('Álbum de Mídia', style: TextStyle(fontSize: 16)),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('Tudo')),
                ButtonSegment(value: 1, label: Text('Fotos')),
                ButtonSegment(value: 2, label: Text('Vídeos')),
                ButtonSegment(value: 3, label: Text('Favoritos')),
              ],
              selected: {_filter},
              onSelectionChanged: (v) => setState(() => _filter = v.first),
            ),
          ),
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
                      maxCrossAxisExtent: 220,
                      childAspectRatio: 1.25,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                    ),
                    itemCount: items.length,
                    itemBuilder: (ctx, idx) {
                      final item = items[idx];
                      return Container(
                        decoration: BoxDecoration(
                          color: DjiTheme.surfaceDark,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white12),
                        ),
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  item.type == MediaType.video
                                      ? Icons.videocam
                                      : Icons.photo_camera,
                                  color: DjiTheme.primaryBlue,
                                  size: 20,
                                ),
                                const Spacer(),
                                GestureDetector(
                                  onTap: () => ctrl.toggleMediaFavorite(item.id),
                                  child: Icon(
                                    item.isFavorite
                                        ? Icons.favorite
                                        : Icons.favorite_border,
                                    color: item.isFavorite
                                        ? DjiTheme.djiRed
                                        : Colors.white54,
                                    size: 18,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                GestureDetector(
                                  onTap: () => ctrl.deleteMedia(item.id),
                                  child: const Icon(Icons.delete_outline,
                                      color: Colors.white54, size: 18),
                                ),
                              ],
                            ),
                            const Spacer(),
                            Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 12),
                            ),
                            Text(
                              '${item.resolution} • ${DateFormat('dd/MM HH:mm').format(item.createdAt)}',
                              style: const TextStyle(
                                  color: DjiTheme.textSecondary, fontSize: 10),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

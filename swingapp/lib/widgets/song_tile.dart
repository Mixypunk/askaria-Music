import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/song.dart';
import '../providers/player_provider.dart';
import '../providers/downloads_provider.dart';
import '../main.dart';
import 'artwork_widget.dart';

class SongTile extends StatelessWidget {
  final Song song;
  final List<Song>? queue;
  final int? index;
  final bool showNumber;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;

  SongTile({
    super.key, required this.song,
    this.queue, this.index, this.showNumber = false, this.onTap,
    this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    // Selector ciblé : ne rebuild que si c'est CE titre qui devient courant/non-courant
    final isCurrent = context.select<PlayerProvider, bool>(
        (p) => p.currentSong?.hash == song.hash);
    // Selector ciblé : ne rebuild que si l'état de DL de CE titre change
    final isDownloaded = context.select<DownloadsProvider, bool>(
        (d) => d.isDownloaded(song.hash));
    final isDownloading = context.select<DownloadsProvider, bool>(
        (d) => d.isDownloading(song.hash));

    return InkWell(
      onTap: onTap ?? () => context.read<PlayerProvider>().playSong(
        song, queue: queue ?? [song], index: index ?? 0),
      borderRadius: BorderRadius.circular(12),
      splashColor: Sp.white12,
      highlightColor: Sp.white12,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          // Artwork ou numéro
          if (showNumber)
            SizedBox(width: 40, child: Center(
              child: isCurrent
                  ? GIcon(Icons.play_arrow_rounded, size: 18)
                  : Text('${(index ?? 0) + 1}',
                      style: TextStyle(
                          color: Sp.white40, fontSize: 13)),
            ))
          else
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: ArtworkWidget(
                key: ValueKey(song.hash),
                hash: song.image ?? song.hash,
                size: 50,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          SizedBox(width: 12),
          // Texte
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(song.title,
                style: TextStyle(
                  color: isCurrent ? Sp.g2 : Sp.white,
                  fontWeight: isCurrent ? FontWeight.bold : FontWeight.w500,
                  fontSize: 14,
                ),
                maxLines: 1, overflow: TextOverflow.ellipsis),
              SizedBox(height: 3),
              Row(children: [
                if (isDownloaded) ...[
                  Icon(Icons.download_done_rounded,
                      size: 11, color: Color(0xFF148A08)),
                  SizedBox(width: 4),
                ],
                Expanded(child: Text(song.artist,
                  style: TextStyle(color: Sp.white70, fontSize: 12),
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
              ]),
            ],
          )),
          // Durée
          if (isDownloading)
            Padding(
              padding: EdgeInsets.only(right: 6),
              child: SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: Sp.g2,
                ),
              ),
            ),
          Text(song.formattedDuration,
            style: TextStyle(color: Sp.white40, fontSize: 12)),
          SizedBox(width: 4),
          // Menu contextuel
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, size: 18, color: Sp.white40),
            color: Sp.card,
            elevation: 12,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
            itemBuilder: (_) => [
              _menuItem('next', Icons.queue_play_next_rounded, 'Lire ensuite'),
              _menuItem('queue', Icons.playlist_add_rounded, 'Ajouter à la file'),
              if (isDownloaded)
                _menuItemRed('delete_dl', Icons.delete_outline_rounded,
                    'Supprimer le téléchargement')
              else if (isDownloading)
                _menuItemRed('cancel_dl', Icons.close_rounded,
                    'Annuler le téléchargement')
              else
                _menuItem('download', Icons.download_rounded, 'Télécharger'),
              if (onRemove != null)
                _menuItemRed('remove', Icons.remove_circle_outline_rounded,
                    'Retirer de la liste'),
            ],
            onSelected: (v) {
              if (v == 'remove') { onRemove?.call(); return; }
              if (v == 'download') {
                context.read<DownloadsProvider>().downloadSong(song, context);
                return;
              }
              if (v == 'delete_dl') {
                context.read<DownloadsProvider>().deleteSong(song.hash, song.filepath);
                return;
              }
              if (v == 'cancel_dl') {
                context.read<DownloadsProvider>().cancelDownload(song.hash);
                return;
              }
              final p = context.read<PlayerProvider>();
              if (v == 'next') {
                p.addNextInQueue(song);
                _snack(context, '${song.title} → lire ensuite');
              } else if (v == 'queue') {
                p.addToQueue(song);
                _snack(context, '${song.title} ajouté à la file');
              }
            },
          ),
        ]),
      ),
    );
  }

  PopupMenuItem<String> _menuItem(String val, IconData icon, String label) =>
    PopupMenuItem(
      value: val,
      child: Row(children: [
        Icon(icon, size: 18, color: Sp.white70),
        SizedBox(width: 10),
        Text(label, style: TextStyle(color: Sp.white, fontSize: 14)),
      ]),
    );

  PopupMenuItem<String> _menuItemRed(String val, IconData icon, String label) =>
    PopupMenuItem(
      value: val,
      child: Row(children: [
        Icon(icon, size: 18, color: Colors.redAccent),
        SizedBox(width: 10),
        Text(label, style: TextStyle(
            color: Colors.redAccent, fontSize: 14)),
      ]),
    );

  void _snack(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: Sp.card,
      duration: Duration(seconds: 2),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      margin: EdgeInsets.fromLTRB(16, 0, 16, 16),
    ));
  }
}

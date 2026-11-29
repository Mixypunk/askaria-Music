import 'package:flutter/material.dart';
import '../main.dart';
import 'package:provider/provider.dart';
import '../models/playlist.dart';
import '../models/song.dart';
import '../services/api_service.dart';
import '../services/server_status.dart';
import '../providers/player_provider.dart';
import '../providers/downloads_provider.dart';
import '../widgets/song_tile.dart';
import '../widgets/artwork_widget.dart';

class PlaylistsScreen extends StatefulWidget {
  PlaylistsScreen({super.key});
  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tab;
  List<Playlist> _mine = [];
  List<Playlist> _public = [];
  bool _loadingMine = true;
  bool _loadingPublic = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
    _tab.addListener(() {
      if (_tab.index == 1 && _public.isEmpty && !_loadingPublic) {
        _loadPublic();
      }
    });
    _loadMine();
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  Future<void> _loadMine() async {
    setState(() { _loadingMine = true; _error = null; });
    try {
      _mine = await SwingApiService().getPlaylists();
    } catch (e) {
      if (mounted) {
        final offlinePls = context.read<DownloadsProvider>().downloadedPlaylists;
        if (offlinePls.isNotEmpty) {
          _mine = offlinePls;
        } else {
          _error = e.toString();
        }
      } else {
        _error = e.toString();
      }
    }
    if (mounted) setState(() => _loadingMine = false);
  }

  Future<void> _loadPublic() async {
    setState(() => _loadingPublic = true);
    try {
      final pls = await SwingApiService().getPublicPlaylists();
      if (mounted) setState(() { _public = pls; _loadingPublic = false; });
    } catch (_) {
      if (mounted) setState(() => _loadingPublic = false);
    }
  }

  Future<void> _createPlaylist() async {
    final nameCtrl = TextEditingController();
    bool isPublic = false;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => AlertDialog(
          backgroundColor: Sp.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text('Nouvelle playlist',
              style: TextStyle(color: Sp.white, fontWeight: FontWeight.bold)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: nameCtrl,
              autofocus: true,
              style: TextStyle(color: Sp.white),
              decoration: InputDecoration(
                hintText: 'Nom de la playlist',
                hintStyle: TextStyle(color: Sp.white40),
                filled: true, fillColor: Sp.cardHi,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none),
              ),
            ),
            SizedBox(height: 12),
            Row(children: [
              Checkbox(
                value: isPublic,
                activeColor: Sp.g1,
                onChanged: (v) => setSt(() => isPublic = v ?? false),
              ),
              Text('Rendre publique', style: TextStyle(color: Sp.white70)),
            ]),
          ]),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Annuler', style: TextStyle(color: Sp.white40)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Sp.g1),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Créer'),
            ),
          ],
        ),
      ),
    );
    if (result == true && nameCtrl.text.trim().isNotEmpty) {
      await SwingApiService().createPlaylist(
        nameCtrl.text.trim(),
        isPublic: isPublic,
      );
      await _loadMine();
    }
    nameCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Sp.bg,
      appBar: AppBar(
        backgroundColor: Sp.bg,
        title: GText('Playlists', s: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: Icon(Icons.add_rounded),
            tooltip: 'Nouvelle playlist',
            onPressed: _createPlaylist,
          ),
        ],
        bottom: TabBar(
          controller: _tab,
          indicatorColor: Sp.g1,
          labelColor: Sp.white,
          unselectedLabelColor: Sp.white40,
          tabs: [
            Tab(text: 'Mes playlists'),
            Tab(text: 'Partagées'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tab,
        children: [
          // ── Mes playlists ────────────────────────────────────────
          _loadingMine
              ? Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.error_outline, size: 48, color: Colors.red),
                        SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.red, fontSize: 12)),
                        SizedBox(height: 16),
                        ElevatedButton(onPressed: _loadMine, child: Text('Réessayer')),
                      ]),
                    ))
                  : _mine.isEmpty
                      ? Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Icon(Icons.queue_music_rounded, size: 64, color: Sp.white40),
                          SizedBox(height: 16),
                          Text('Aucune playlist', style: TextStyle(color: Sp.white70)),
                          SizedBox(height: 8),
                          Text('Appuie sur + pour en créer une',
                              style: TextStyle(color: Sp.white40, fontSize: 13)),
                        ]))
                      : RefreshIndicator(
                          onRefresh: _loadMine,
                          child: ListView.builder(
                            itemCount: _mine.length,
                            itemBuilder: (ctx, i) => _PlaylistTile(
                              playlist: _mine[i],
                              showPublicBadge: true,
                              onTap: () => Navigator.push(context, MaterialPageRoute(
                                builder: (_) => PlaylistDetailScreen(playlist: _mine[i]),
                              )).then((_) => _loadMine()),
                            ),
                          ),
                        ),

          // ── Playlists partagées ──────────────────────────────────
          _loadingPublic
              ? Center(child: CircularProgressIndicator())
              : _public.isEmpty
                  ? Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(Icons.public_off_rounded, size: 64, color: Sp.white40),
                      SizedBox(height: 16),
                      Text('Aucune playlist partagée', style: TextStyle(color: Sp.white70)),
                      SizedBox(height: 8),
                      Text('Les playlists publiques des autres utilisateurs\napparaîtront ici',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Sp.white40, fontSize: 13)),
                      SizedBox(height: 20),
                      TextButton.icon(
                        onPressed: _loadPublic,
                        icon: Icon(Icons.refresh),
                        label: Text('Actualiser'),
                        style: TextButton.styleFrom(foregroundColor: Sp.g2),
                      ),
                    ]))
                  : RefreshIndicator(
                      onRefresh: _loadPublic,
                      child: ListView.builder(
                        itemCount: _public.length,
                        itemBuilder: (ctx, i) => _PlaylistTile(
                          playlist: _public[i],
                          showPublicBadge: false,
                          onTap: () => Navigator.push(context, MaterialPageRoute(
                            builder: (_) => PlaylistDetailScreen(
                              playlist: _public[i],
                              readOnly: true,
                            ),
                          )),
                        ),
                      ),
                    ),
        ],
      ),
    );
  }
}

// ── Tuile playlist ──────────────────────────────────────────────────────────
class _PlaylistTile extends StatelessWidget {
  final Playlist playlist;
  final VoidCallback onTap;
  final bool showPublicBadge;
  _PlaylistTile({required this.playlist, required this.onTap, this.showPublicBadge = false});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Container(
        width: 48, height: 48,
        decoration: BoxDecoration(
          color: Sp.cardHi,
          borderRadius: BorderRadius.circular(6),
        ),
        child: playlist.imageHash != null && playlist.imageHash!.isNotEmpty
            ? ArtworkWidget(hash: playlist.imageHash!, size: 48,
                borderRadius: BorderRadius.circular(6))
            : Icon(Icons.queue_music_rounded, color: Sp.white40),
      ),
      title: Text(playlist.name, style: TextStyle(color: Sp.white, fontWeight: FontWeight.w500)),
      subtitle: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('${playlist.trackCount} titre${playlist.trackCount != 1 ? 's' : ''}',
            style: TextStyle(color: Sp.white70, fontSize: 12)),
        if (showPublicBadge && playlist.isPublic) ...[ 
          SizedBox(width: 8),
          Container(
            padding: EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: Colors.blueAccent.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.5)),
            ),
            child: Text('Public',
                style: TextStyle(color: Colors.blueAccent, fontSize: 10, fontWeight: FontWeight.w600)),
          ),
        ],
      ]),
      onTap: onTap,
      trailing: Icon(Icons.chevron_right_rounded, color: Sp.white40),
    );
  }
}

// ── Écran détail playlist ────────────────────────────────────────────────────
class PlaylistDetailScreen extends StatefulWidget {
  final Playlist playlist;
  final bool readOnly;
  PlaylistDetailScreen({super.key, required this.playlist, this.readOnly = false});
  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  List<Song> _tracks = [];
  bool _loading = true;
  String? _error;
  late Playlist _playlist;

  @override
  void initState() {
    super.initState();
    _playlist = widget.playlist;
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });

    // Hors ligne : lecture directe de la copie locale (aucune attente réseau).
    if (ServerStatus.instance.isOffline) {
      final offline =
          await context.read<DownloadsProvider>().getOfflinePlaylistTracks(_playlist.id);
      if (!mounted) return;
      setState(() {
        _tracks = offline;
        _loading = false;
        _error = offline.isEmpty
            ? 'Aucun titre téléchargé pour cette playlist.'
            : null;
      });
      return;
    }

    try {
      _tracks = await SwingApiService().getPlaylistTracks(_playlist.id);
    } catch (e) {
      if (mounted) {
        _tracks = await context.read<DownloadsProvider>().getOfflinePlaylistTracks(_playlist.id);
        if (_tracks.isEmpty) {
          _error = e.toString();
        }
      } else {
        _error = e.toString();
      }
    }
    if (mounted) {
      setState(() => _loading = false);
      if (_tracks.isNotEmpty && _error == null) {
        context.read<DownloadsProvider>().autoSyncPlaylist(_playlist, _tracks);
      }
    }
  }

  Future<void> _togglePublic() async {
    final newVal = !_playlist.isPublic;
    final ok = await SwingApiService().updatePlaylist(
      _playlist.id,
      isPublic: newVal,
    );
    if (ok && mounted) {
      setState(() {
        _playlist = Playlist(
          id: _playlist.id,
          name: _playlist.name,
          description: _playlist.description,
          trackCount: _playlist.trackCount,
          imageHash: _playlist.imageHash,
          isPublic: newVal,
        );
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(newVal ? 'Playlist rendue publique' : 'Playlist rendue privée'),
        backgroundColor: Sp.card,
        duration: Duration(seconds: 2),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Sp.bg,
      appBar: AppBar(
        backgroundColor: Sp.bg,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_playlist.name),
            if (_playlist.isPublic)
              Text('Publique', style: TextStyle(fontSize: 11, color: Colors.blueAccent)),
          ],
        ),
        actions: [
          if (_tracks.isNotEmpty) ...[
            Consumer<DownloadsProvider>(
              builder: (ctx, dl, _) {
                if (!SwingApiService().canDownload) return SizedBox.shrink();

                final isOffline = dl.isPlaylistOffline(_playlist.id);
                
                if (dl.isDownloadingPlaylist) {
                  return Padding(
                    padding: EdgeInsets.only(right: 16),
                    child: Center(child: SizedBox(
                      width: 20, height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.green),
                    )),
                  );
                }

                return IconButton(
                  icon: Icon(
                    isOffline ? Icons.download_done_rounded : Icons.download_rounded,
                    color: isOffline ? Colors.green : Sp.white70,
                  ),
                  tooltip: isOffline ? 'Désactiver la synchro' : 'Activer la synchro hors-ligne',
                  onPressed: () {
                    if (isOffline) {
                      dl.unsyncPlaylist(_playlist.id);
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text('Synchronisation hors-ligne désactivée'),
                        behavior: SnackBarBehavior.floating,
                      ));
                    } else {
                      dl.syncPlaylist(_playlist, _tracks, context: context);
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text('Synchronisation hors-ligne activée'),
                        behavior: SnackBarBehavior.floating,
                      ));
                    }
                  },
                );
              },
            ),
            IconButton(
              icon: Icon(Icons.play_circle_rounded),
              onPressed: () => context.read<PlayerProvider>().playSong(
                _tracks.first, queue: _tracks, index: 0,
              ),
            ),
          ],
          if (!widget.readOnly)
            IconButton(
              icon: Icon(
                _playlist.isPublic ? Icons.public_rounded : Icons.public_off_rounded,
                color: _playlist.isPublic ? Colors.blueAccent : Sp.white40,
              ),
              tooltip: _playlist.isPublic ? 'Rendre privée' : 'Rendre publique',
              onPressed: _togglePublic,
            ),
        ],
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!, style: TextStyle(color: Colors.red)))
              : _tracks.isEmpty
                  ? Center(child: Text('Playlist vide', style: TextStyle(color: Sp.white70)))
                  : (widget.readOnly || ServerStatus.instance.isOffline)
                      // Lecture seule → liste simple (playlist d'un autre user
                      // ou mode hors connexion : pas de réordonnancement).
                      ? ListView.builder(
                          itemCount: _tracks.length,
                          itemBuilder: (ctx, i) => SongTile(
                            song: _tracks[i],
                            onTap: () => context.read<PlayerProvider>().playSong(
                              _tracks[i], queue: _tracks, index: i,
                            ),
                          ),
                        )
                      // Éditable → drag & drop + suppression
                      : ReorderableListView.builder(
                          itemCount: _tracks.length,
                          onReorder: (oldIndex, newIndex) async {
                            if (oldIndex < newIndex) newIndex -= 1;
                            if (oldIndex == newIndex) return;
                            setState(() {
                              final song = _tracks.removeAt(oldIndex);
                              _tracks.insert(newIndex, song);
                            });
                            final ok = await SwingApiService().reorderPlaylist(
                              _playlist.id, oldIndex, newIndex,
                            );
                            if (!ok && mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Erreur lors du réordonnancement')),
                              );
                              _load();
                            }
                          },
                          proxyDecorator: (c, _, __) => Material(color: Colors.transparent, child: c),
                          itemBuilder: (ctx, i) {
                            final song = _tracks[i];
                            return SongTile(
                              key: ValueKey('${song.hash}_$i'),
                              song: song,
                              onTap: () => context.read<PlayerProvider>().playSong(
                                song, queue: _tracks, index: i,
                              ),
                              onRemove: () async {
                                setState(() => _tracks.removeAt(i));
                                final ok = await SwingApiService().removeTrackFromPlaylist(
                                  _playlist.id, song.hash, i,
                                );
                                if (!ok && mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Erreur lors de la suppression')),
                                  );
                                  _load();
                                }
                              },
                            );
                          },
                        ),
    );
  }
}


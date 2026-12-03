import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import '../models/song.dart';
import '../models/album.dart'; // for Playlist
import '../services/api_service.dart';
import '../widgets/artwork_widget.dart';
import 'package:askaria/services/logger_service.dart';

class DownloadsProvider extends ChangeNotifier {
  final Set<String> _downloadedHashes = {};
  final Set<String> _offlinePlaylists = {};
  bool _isDownloadingPlaylist = false;
  bool _ready = false;
  int _offlineBytes = 0;

  List<Song> _downloadedSongs = [];
  List<Playlist> _downloadedPlaylists = [];
  
  Set<String> get downloadedHashes => _downloadedHashes;
  Set<String> get offlinePlaylists => _offlinePlaylists;
  bool get isDownloadingPlaylist => _isDownloadingPlaylist;

  List<Song> get downloadedSongs => _downloadedSongs;
  List<Playlist> get downloadedPlaylists => _downloadedPlaylists;

  /// `true` une fois la première lecture disque terminée (évite d'afficher
  /// l'état vide pendant le chargement).
  bool get isReady => _ready;

  /// Espace total occupé par les fichiers audio hors ligne (octets).
  int get offlineBytes => _offlineBytes;

  DownloadsProvider() {
    refresh();
    _loadOfflinePlaylists();
  }

  Future<void> _loadOfflinePlaylists() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList('offline_playlists') ?? [];
    _offlinePlaylists.addAll(list);
    notifyListeners();
  }

  bool isDownloaded(String hash) => _downloadedHashes.contains(hash);
  bool isPlaylistOffline(String playlistId) => _offlinePlaylists.contains(playlistId);

  // ── Helpers playlist hors ligne ─────────────────────────────────────────────
  static String _safePlaylistId(String id) =>
      id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

  /// Marque la playlist comme disponible hors ligne (persisté).
  Future<void> _registerOfflinePlaylist(String playlistId) async {
    if (playlistId.isEmpty) return;
    if (!_offlinePlaylists.add(playlistId)) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('offline_playlists', _offlinePlaylists.toList());
  }

  Future<void> _unregisterOfflinePlaylist(String playlistId) async {
    if (!_offlinePlaylists.remove(playlistId)) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('offline_playlists', _offlinePlaylists.toList());
  }

  Future<void> loadOfflineData() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${dir.path}/offline');
      if (!offlineDir.existsSync()) {
        _downloadedSongs = [];
        _downloadedPlaylists = [];
        _offlineBytes = 0;
        _ready = true;
        notifyListeners();
        return;
      }

      final files = offlineDir.listSync().whereType<File>().toList();
      String fileName(File f) => f.uri.pathSegments.last;

      // 0. Taille réellement occupée (fichiers audio) + index des hash locaux.
      final audioHashes = <String>{};
      int total = 0;
      for (final f in files) {
        final name = fileName(f);
        if (name.endsWith('.meta.json')) continue;
        // Résidu d'un téléchargement interrompu : ni audio ni hash valide.
        if (name.endsWith('.part')) {
          try { await f.delete(); } catch (_) {}
          continue;
        }
        audioHashes.add(name.split('.').first);
        try { total += f.lengthSync(); } catch (_) {}
      }
      _offlineBytes = total;
      
      // 1. Charger les chansons téléchargées
      final songsList = <Song>[];
      final songMetaFiles = files.where((f) =>
          fileName(f).endsWith('.meta.json') &&
          !fileName(f).startsWith('playlist_'));
      for (final f in songMetaFiles) {
        try {
          final content = await f.readAsString();
          final meta = json.decode(content) as Map<String, dynamic>;
          songsList.add(Song(
            hash: meta['hash'] ?? '',
            title: meta['title'] ?? 'Unknown',
            artist: meta['artist'] ?? 'Unknown Artist',
            album: meta['album'] ?? 'Unknown Album',
            filepath: meta['filepath'],
            albumHash: '',
            artistHash: '',
            duration: meta['duration'] ?? 0,
            image: meta['image'],
          ));
        } catch (e) { LoggerService.warning('Silent error caught in downloads_provider.dart', e); }
      }
      _downloadedSongs = songsList;

      // 2. Charger les playlists téléchargées
      final playlistsList = <Playlist>[];
      var playlistsChanged = false;
      final playlistMetaFiles = files.where((f) =>
          fileName(f).endsWith('.meta.json') &&
          fileName(f).startsWith('playlist_'));
      for (final f in playlistMetaFiles) {
        try {
          final content = await f.readAsString();
          final meta = json.decode(content) as Map<String, dynamic>;
          final id = meta['id']?.toString() ?? '';
          if (id.isEmpty) continue;

          // Ne compter que les titres réellement présents sur le disque.
          final rawTracks = meta['tracks'];
          int available = meta['trackCount'] is int
              ? meta['trackCount'] as int
              : 0;
          if (rawTracks is List) {
            available = rawTracks.where((t) {
              if (t is! Map) return false;
              final h = (t['trackhash'] ?? t['hash'])?.toString() ?? '';
              return audioHashes.contains(h);
            }).length;
          }

          playlistsList.add(Playlist(
            id: id,
            name: meta['name'] ?? 'Unnamed Playlist',
            description: meta['description'],
            trackCount: available,
            imageHash: meta['imageHash'],
            isPublic: meta['isPublic'] == true,
          ));
          // Auto-réparation : si la méta existe, la playlist est hors ligne,
          // même si les préférences ont été perdues/réinitialisées.
          if (_offlinePlaylists.add(id)) playlistsChanged = true;
        } catch (e) { LoggerService.warning('Silent error caught in downloads_provider.dart', e); }
      }
      _downloadedPlaylists = playlistsList;

      if (playlistsChanged) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('offline_playlists', _offlinePlaylists.toList());
      }

      _ready = true;
      notifyListeners();
    } catch (e) {
      _ready = true;
      notifyListeners();
      LoggerService.warning('Silent error caught in downloads_provider.dart', e);
    }
  }

  Future<void> refresh() async {
    try {
      final tracks = await SwingApiService().getDownloadedTracks();
      _downloadedHashes.clear();
      for (var t in tracks) {
        if (t['hash'] != null) {
          // Ignorer les fichiers meta
          if (!t['path'].toString().endsWith('.meta.json')) {
            _downloadedHashes.add(t['hash']);
          }
        }
      }
      await loadOfflineData();
      notifyListeners();
    } catch (e) {
      _ready = true;
      notifyListeners();
      debugPrint('refresh downloads error: $e');
    }
  }

  Future<bool> downloadSong(Song song, BuildContext? context, {bool showSnackBar = true}) async {
    if (!SwingApiService().canDownload) return false;
    if (isDownloaded(song.hash)) return true;
    
    if (showSnackBar && context != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Téléchargement de ${song.title}…'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ));
    }
    
    final path = await SwingApiService().downloadTrack(song);
    
    if (path != null) {
      _downloadedHashes.add(song.hash);
      // Garantir la pochette hors ligne, même si elle n'a jamais été affichée.
      await _cacheSongArtwork(song);
      await loadOfflineData();
      notifyListeners();
      if (showSnackBar && context != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${song.title} téléchargé !'),
          backgroundColor: const Color(0xFF282828),
          behavior: SnackBarBehavior.floating,
        ));
      }
      return true;
    } else {
      if (showSnackBar && context != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Échec du téléchargement'),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ));
      }
      return false;
    }
  }

  Future<void> downloadPlaylist(
      Playlist playlist, List<Song> songs, BuildContext context) async {
    if (_isDownloadingPlaylist) return;
    _isDownloadingPlaylist = true;
    notifyListeners();

    // Enregistre la playlist hors ligne AVANT les titres : elle apparaît
    // immédiatement dans « Hors-ligne », même si tout était déjà téléchargé.
    await saveOfflinePlaylistMeta(playlist, songs);
    await loadOfflineData();

    final toDownload = songs.where((s) => !isDownloaded(s.hash)).toList();
    if (toDownload.isEmpty) {
      _isDownloadingPlaylist = false;
      notifyListeners();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Playlist disponible hors ligne'),
          behavior: SnackBarBehavior.floating,
        ));
      }
      return;
    }

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Téléchargement de ${toDownload.length} titre(s)...'),
        behavior: SnackBarBehavior.floating,
      ));
    }

    int count = 0;
    int failed = 0;
    for (final song in toDownload) {
      if (!context.mounted) break;
      final ok = await downloadSong(song, context, showSnackBar: false);
      if (ok) {
        count++;
      } else {
        failed++;
      }
    }

    _isDownloadingPlaylist = false;
    await loadOfflineData();
    notifyListeners();

    if (context.mounted) {
      final total = count + failed;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(failed == 0
            ? '$count titre(s) téléchargé(s) avec succès !'
            : '$count/$total téléchargé(s) — $failed échec(s)'),
        backgroundColor:
            failed == 0 ? const Color(0xFF282828) : Colors.orange.shade800,
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  Future<void> deleteSong(String hash, String? filepath) async {
    // Interrompt aussi un éventuel téléchargement en cours pour ce hash.
    SwingApiService().cancelDownload(hash);
    await SwingApiService().deleteOfflineTrack(hash, filepath ?? '');
    _downloadedHashes.remove(hash);
    await loadOfflineData();
    notifyListeners();
  }

  /// Met en cache la pochette d'un titre (disque) pour le mode hors ligne.
  Future<void> _cacheSongArtwork(Song song) async {
    final image = song.image;
    if (image == null || image.isEmpty) return;
    final api = SwingApiService();
    await prefetchArtwork(api.getArtworkUrl(image), headers: api.authHeaders);
  }

  Future<void> saveOfflinePlaylistMeta(Playlist playlist, List<Song> tracks) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${dir.path}/offline');
      // Le dossier n'existe pas encore si aucune musique n'a été téléchargée.
      if (!await offlineDir.exists()) await offlineDir.create(recursive: true);

      final file = File(
          '${offlineDir.path}/playlist_${_safePlaylistId(playlist.id)}.meta.json');
      final data = {
        'id': playlist.id,
        'name': playlist.name,
        'description': playlist.description,
        'trackCount': tracks.length,
        'imageHash': playlist.imageHash,
        'isPublic': playlist.isPublic,
        'tracks': tracks.map((t) => {
          'trackhash': t.hash,
          'title': t.title,
          'artist': t.artist,
          'album': t.album,
          'albumhash': t.albumHash,
          'artisthash': t.artistHash,
          'duration': t.duration,
          'track': t.trackNumber,
          'filepath': t.filepath,
          'image': t.image,
        }).toList(),
      };
      await file.writeAsString(json.encode(data));

      // La playlist est désormais disponible hors ligne.
      await _registerOfflinePlaylist(playlist.id);

      // Pochette de playlist (servie par /img/playlist/{id}.webp)
      final api = SwingApiService();
      await prefetchArtwork(
        '${api.baseUrl}/img/playlist/${playlist.id}.webp',
        headers: api.authHeaders,
      );
    } catch (e) {
      debugPrint('Error saving playlist offline meta: $e');
    }
  }

  Future<void> deleteOfflinePlaylistMeta(String playlistId) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(
          '${dir.path}/offline/playlist_${_safePlaylistId(playlistId)}.meta.json');
      if (file.existsSync()) await file.delete();
    } catch (e) { LoggerService.warning('Silent error caught in downloads_provider.dart', e); }
  }

  /// Titres d'une playlist réellement disponibles sur le disque.
  ///
  /// Les titres absents (téléchargement interrompu, fichier supprimé) sont
  /// ignorés, et le `filepath` renvoyé pointe vers le fichier local : la
  /// lecture fonctionne sans réseau et le mini-lecteur indique « Lecture locale ».
  Future<List<Song>> getOfflinePlaylistTracks(String playlistId) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${dir.path}/offline');
      final file = File(
          '${offlineDir.path}/playlist_${_safePlaylistId(playlistId)}.meta.json');
      if (!await file.exists()) return [];

      final content = await file.readAsString();
      final data = json.decode(content) as Map<String, dynamic>;
      final tracks = data['tracks'] as List?;
      if (tracks == null) return [];

      // Index des fichiers audio présents (hash → chemin).
      final localByHash = <String, String>{};
      if (await offlineDir.exists()) {
        await for (final entity in offlineDir.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (name.endsWith('.meta.json')) continue;
          localByHash[name.split('.').first] = entity.path;
        }
      }

      final result = <Song>[];
      for (final t in tracks) {
        if (t is! Map) continue;
        final hash = (t['trackhash'] ?? t['hash'])?.toString() ?? '';
        final localPath = localByHash[hash];
        if (localPath == null) continue; // Titre non téléchargé.
        result.add(Song(
          hash: hash,
          title: t['title'] ?? 'Unknown',
          artist: t['artist'] ?? 'Unknown Artist',
          album: t['album'] ?? 'Unknown Album',
          filepath: localPath,
          albumHash: t['albumhash'] ?? '',
          artistHash: t['artisthash'] ?? '',
          duration: t['duration'] ?? 0,
          image: t['image'] ?? hash,
        ));
      }
      return result;
    } catch (_) {
      return [];
    }
  }

  Future<void> syncPlaylist(Playlist playlist, List<Song> tracks, {BuildContext? context}) async {
    // Écrit la méta + enregistre la playlist (crée le dossier si nécessaire).
    await saveOfflinePlaylistMeta(playlist, tracks);
    await loadOfflineData();
    
    final toDownload = tracks.where((s) => !isDownloaded(s.hash)).toList();
    if (toDownload.isEmpty) return;

    if (!_isDownloadingPlaylist) {
      _isDownloadingPlaylist = true;
      notifyListeners();
    }

    for (final song in toDownload) {
      await downloadSong(song, context, showSnackBar: false);
    }

    _isDownloadingPlaylist = false;
    await loadOfflineData();
    notifyListeners();
  }

  Future<void> unsyncPlaylist(String playlistId) async {
    await _unregisterOfflinePlaylist(playlistId);
    await deleteOfflinePlaylistMeta(playlistId);
    await loadOfflineData();
    notifyListeners();
  }

  Future<void> autoSyncPlaylist(Playlist playlist, List<Song> tracks) async {
    final playlistId = playlist.id;
    if (_offlinePlaylists.contains(playlistId)) {
      await saveOfflinePlaylistMeta(playlist, tracks);
      await loadOfflineData();

      final toDownload = tracks.where((s) => !isDownloaded(s.hash)).toList();
      if (toDownload.isEmpty) return;

      if (!_isDownloadingPlaylist) {
        _isDownloadingPlaylist = true;
        notifyListeners();
      }

      for (final song in toDownload) {
        await downloadSong(song, null, showSnackBar: false);
      }

      _isDownloadingPlaylist = false;
      await loadOfflineData();
      notifyListeners();
    }
  }
}

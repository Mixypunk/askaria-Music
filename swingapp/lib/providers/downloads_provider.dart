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

/// État d'un téléchargement hors ligne en cours (affiché dans l'UI).
class OfflineDownloadProgress {
  final String hash;
  final String title;
  int received = 0;

  /// Taille totale annoncée par le serveur, `-1` si inconnue.
  int total = -1;

  OfflineDownloadProgress({required this.hash, required this.title});

  /// Progression entre 0 et 1, ou `null` tant que la taille est inconnue.
  double? get fraction {
    if (total <= 0) return null;
    return (received / total).clamp(0.0, 1.0);
  }
}

class DownloadsProvider extends ChangeNotifier {
  final Set<String> _downloadedHashes = {};
  final Set<String> _offlinePlaylists = {};
  final Map<String, OfflineDownloadProgress> _activeDownloads = {};
  final Set<String> _cancelRequested = {};
  bool _isDownloadingPlaylist = false;
  bool _ready = false;
  int _offlineBytes = 0;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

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

  /// Téléchargements en cours, indexés par hash.
  Map<String, OfflineDownloadProgress> get activeDownloads =>
      Map.unmodifiable(_activeDownloads);

  bool isDownloading(String hash) => _activeDownloads.containsKey(hash);

  void _throttledNotify() {
    final now = DateTime.now();
    if (now.difference(_lastProgressNotify) <
        const Duration(milliseconds: 250)) {
      return;
    }
    _lastProgressNotify = now;
    notifyListeners();
  }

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
        // Un `.part` est un téléchargement incomplet : on le conserve pour la
        // reprise, mais il ne compte ni dans la taille ni dans les hash locaux.
        // Passé 7 jours sans reprise, il est purgé pour ne pas occuper
        // indéfiniment l'espace de stockage.
        if (name.endsWith('.part')) {
          try {
            final age = DateTime.now().difference(f.statSync().modified);
            if (age > const Duration(days: 7)) await f.delete();
          } catch (_) {}
          continue;
        }
        // Écriture de métadonnées interrompue (`.meta.json.tmp`).
        if (name.endsWith('.tmp')) continue;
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
          final path = t['path'].toString();
          // Ignorer les métadonnées et les téléchargements partiels.
          if (!path.endsWith('.meta.json') && !path.endsWith('.part')) {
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

  Future<bool> downloadSong(Song song, BuildContext? context,
      {bool showSnackBar = true}) async {
    final api = SwingApiService();
    if (!api.canDownload) {
      if (showSnackBar && context != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Téléchargement non autorisé pour ce compte'),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ));
      }
      return false;
    }
    if (isDownloaded(song.hash)) return true;
    if (_activeDownloads.containsKey(song.hash)) return false;

    if (showSnackBar && context != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Téléchargement de ${song.title}…'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ));
    }

    final progress =
        OfflineDownloadProgress(hash: song.hash, title: song.title);
    _activeDownloads[song.hash] = progress;
    _cancelRequested.remove(song.hash);
    notifyListeners();

    String? path;
    try {
      path = await api.downloadTrack(
        song,
        onProgress: (received, total) {
          final task = _activeDownloads[song.hash];
          if (task == null) return;
          task.received = received;
          if (total > 0) task.total = total;
          _throttledNotify();
        },
      );
    } finally {
      _activeDownloads.remove(song.hash);
      _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
      notifyListeners();
    }

    final wasCancelled = _cancelRequested.remove(song.hash);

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
        final message = wasCancelled
            ? 'Téléchargement annulé'
            : (api.lastDownloadError ?? 'Échec du téléchargement');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(message),
          backgroundColor:
              wasCancelled ? const Color(0xFF282828) : Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ));
      }
      return false;
    }
  }

  /// Annule un téléchargement en cours (sans supprimer un titre déjà terminé).
  void cancelDownload(String hash) {
    if (!_activeDownloads.containsKey(hash)) return;
    _cancelRequested.add(hash);
    SwingApiService().cancelDownload(hash);
    notifyListeners();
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
    cancelDownload(hash);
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
          if (name.endsWith('.part')) continue;
          if (name.endsWith('.tmp')) continue;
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

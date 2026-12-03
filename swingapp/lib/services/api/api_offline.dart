part of '../api_service.dart';

extension ApiOffline on SwingApiService {
  // ── TÉLÉCHARGEMENT OFFLINE ───────────────────────────────────────────────────
  String getDownloadUrl(String hash) => '$_baseUrl/download/$hash';

  Future<String?> downloadTrack(Song song, {
    void Function(int received, int total)? onProgress,
  }) async {
    File? cleanup;
    IOSink? sink;
    final cleanHash = song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    try {
      if (cleanHash.isEmpty) return null;
      // Un nouveau téléchargement annule une demande d'annulation précédente.
      _cancelledDownloads.remove(cleanHash);

      final dir = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${dir.path}/offline');
      await offlineDir.create(recursive: true);

      // Utilise l'extension du filepath ; fallback sur 'mp3' si absent
      final rawExt = (song.filepath ?? '').split('.').last.toLowerCase().replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      final ext = (rawExt.isNotEmpty && rawExt.length <= 4 && rawExt != song.filepath) ? rawExt : 'mp3';
      final safe = '$cleanHash.$ext';
      final file = File('${offlineDir.path}/$safe');

      if (await file.exists()) {
        // Un fichier vide est le résidu d'un ancien téléchargement interrompu :
        // on le supprime au lieu de le considérer comme téléchargé.
        if (await file.length() > 0) {
          await _saveOfflineMeta(song, file.path, ext: ext);
          return file.path;
        }
        await file.delete();
      }

      final uri = Uri.parse(getDownloadUrl(cleanHash));
      final req  = http.Request('GET', uri);
      req.headers['Authorization'] = 'Bearer $_accessToken';

      final streamed = await _client.send(req);
      if (streamed.statusCode != 200) return null;

      final total  = streamed.contentLength ?? -1;
      int received = 0;

      // Écriture dans un fichier `.part` : un flux coupé ne laisse jamais un
      // fichier final tronqué qui serait ensuite considéré comme téléchargé.
      final partFile = File('${offlineDir.path}/$safe.part');
      cleanup = partFile;
      if (await partFile.exists()) await partFile.delete();
      sink = partFile.openWrite();

      await for (final chunk in streamed.stream) {
        if (_cancelledDownloads.contains(cleanHash)) break;
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      // Vérification d'intégrité minimale : taille annoncée vs reçue.
      if (received == 0 || (total > 0 && received != total)) {
        await partFile.delete();
        cleanup = null;
        return null;
      }

      if (await file.exists()) await file.delete();
      await partFile.rename(file.path);
      cleanup = null;

      // Sauvegarder les métadonnées pour affichage dans Downloads screen
      await _saveOfflineMeta(song, file.path, ext: ext);

      return file.path;
    } catch (e) {
      debugPrint('downloadTrack error: $e');
      return null;
    } finally {
      try { await sink?.close(); } catch (_) {}
      try {
        if (cleanup != null && await cleanup.exists()) await cleanup.delete();
      } catch (_) {}
      _cancelledDownloads.remove(cleanHash);
    }
  }

  /// Demande l'interruption d'un téléchargement en cours. Le fichier `.part`
  /// est supprimé par le `finally` de [downloadTrack] (aucun fichier final
  /// tronqué, aucun résidu).
  void cancelDownload(String hash) {
    final safe = _sanitizeHash(hash);
    if (safe.isNotEmpty) _cancelledDownloads.add(safe);
  }

  String _sanitizeHash(String hash) => hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');

  Future<void> _saveOfflineMeta(Song song, String filePath, {String ext = 'mp3'}) async {
    try {
      final safeHash = _sanitizeHash(song.hash);
      final dir      = await getApplicationDocumentsDirectory();
      final metaFile = File('${dir.path}/offline/$safeHash.meta.json');
      final meta = {
        'hash':       safeHash,
        'title':      song.title,
        'artist':     song.artist,
        'album':      song.album,
        'duration':   song.duration,
        'image':      song.image ?? safeHash,
        'filepath':   filePath,
        'ext':        ext,
        'downloaded': DateTime.now().toIso8601String(),
      };
      await metaFile.writeAsString(json.encode(meta));
    } catch (e) { debugPrint('meta error: $e'); }
  }

  Future<Map<String, dynamic>?> getOfflineMeta(String hash) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final dir      = await getApplicationDocumentsDirectory();
      final metaFile = File('${dir.path}/offline/$safeHash.meta.json');
      if (!metaFile.existsSync()) return null;
      return json.decode(metaFile.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) { return null; }
  }

  /// Retourne l'extension stockée dans le meta, ou déduit depuis filepath, ou 'mp3'.
  String _resolveExt(String filepath, [Map<String, dynamic>? meta]) {
    final fromMeta = meta?['ext'] as String?;
    if (fromMeta != null && fromMeta.isNotEmpty) return fromMeta;
    final raw = filepath.split('.').last.toLowerCase().replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    return (raw.isNotEmpty && raw.length <= 4 && raw != filepath) ? raw : 'mp3';
  }

  Future<bool> isDownloaded(String hash, String filepath) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final dir  = await getApplicationDocumentsDirectory();
      // Priorité : lire l'ext depuis le meta si disponible
      final meta = await getOfflineMeta(safeHash);
      final ext  = _resolveExt(filepath, meta);
      final file = File('${dir.path}/offline/$safeHash.$ext');
      return file.existsSync();
    } catch (_) { return false; }
  }

  Future<String?> getOfflinePath(String hash, String filepath) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final dir  = await getApplicationDocumentsDirectory();
      final meta = await getOfflineMeta(safeHash);
      // Utiliser le filepath sauvegardé dans le meta (le plus fiable)
      final savedPath = meta?['filepath'] as String?;
      if (savedPath != null && File(savedPath).existsSync()) return savedPath;
      // Fallback : reconstruire depuis le hash + extension
      final ext  = _resolveExt(filepath, meta);
      final file = File('${dir.path}/offline/$safeHash.$ext');
      return file.existsSync() ? file.path : null;
    } catch (_) { return null; }
  }

  Future<List<Map<String, dynamic>>> getDownloadedTracks() async {
    try {
      final dir      = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${dir.path}/offline');
      if (!offlineDir.existsSync()) return [];
      return offlineDir
          .listSync()
          .whereType<File>()
          .map((f) => {'path': f.path, 'hash': f.path.split('/').last.split('.').first})
          .toList();
    } catch (_) { return []; }
  }

  Future<void> deleteOfflineTrack(String hash, String filepath) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final dir  = await getApplicationDocumentsDirectory();
      final meta = await getOfflineMeta(safeHash);
      final ext  = _resolveExt(filepath, meta);
      final file = File('${dir.path}/offline/$safeHash.$ext');
      if (file.existsSync()) await file.delete();
      // Supprimer aussi le fichier meta
      final metaFile = File('${dir.path}/offline/$safeHash.meta.json');
      if (metaFile.existsSync()) await metaFile.delete();
    } catch (e) { debugPrint('delete offline error: $e'); }
  }
}

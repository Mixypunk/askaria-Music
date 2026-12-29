part of '../api_service.dart';

/// Marge de sécurité conservée libre sur le disque avant un téléchargement.
const int _downloadStorageMargin = 20 * 1024 * 1024;

extension ApiOffline on SwingApiService {
  // ── TÉLÉCHARGEMENT OFFLINE ───────────────────────────────────────────────────
  String getDownloadUrl(String hash) => '$_baseUrl/download/$hash';

  /// Télécharge via le jeton média dédié (en-tête Authorization, jamais en
  /// query) avec un retry unique si le jeton a expiré (401). Ne retombe
  /// jamais sur l'access token.
  Future<http.StreamedResponse> _sendDownloadRequest(Uri uri, int existing) async {
    Future<http.StreamedResponse> attempt() async {
      final streamToken = await _getStreamToken();
      final req = http.Request('GET', uri);
      if (streamToken.isNotEmpty) {
        req.headers['Authorization'] = 'Bearer $streamToken';
      }
      if (existing > 0) req.headers['Range'] = 'bytes=$existing-';
      return _client.send(req);
    }

    var streamed = await attempt();
    if (streamed.statusCode == 401) {
      try { await streamed.stream.drain<void>(); } catch (_) {}
      _invalidateStreamToken();
      _streamTokenInFlight = null;
      streamed = await attempt();
    }
    return streamed;
  }

  Future<String?> downloadTrack(Song song, {
    void Function(int received, int total)? onProgress,
  }) async {
    lastDownloadError = null;
    File? partFile;
    IOSink? sink;
    bool cancelled = false;
    final cleanHash = song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    try {
      if (cleanHash.isEmpty) {
        lastDownloadError = 'Titre invalide';
        return null;
      }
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

      // Reprise : un `.part` existant est complété via une requête `Range`.
      partFile = File('${offlineDir.path}/$safe.part');
      int existing = 0;
      try {
        if (await partFile.exists()) existing = await partFile.length();
      } catch (_) { existing = 0; }

      final uri = Uri.parse(getDownloadUrl(cleanHash));
      final streamed = await _sendDownloadRequest(uri, existing);

      int total;
      bool resuming = false;
      if (existing > 0 && streamed.statusCode == 206) {
        resuming = true;
        final remaining = streamed.contentLength;
        total = _totalFromContentRange(
          streamed.headers['content-range'],
          remaining == null ? -1 : existing + remaining,
        );
      } else if (streamed.statusCode == 200) {
        // Serveur sans support Range (ou fichier inconnu) : on repart de zéro.
        existing = 0;
        resuming = false;
        total = streamed.contentLength ?? -1;
      } else if (streamed.statusCode == 416 && existing > 0) {
        // Le `.part` couvre déjà tout le fichier (crash entre la fin du flux
        // et le rename) : on le finalise sans rien retélécharger.
        final full = _totalFromContentRange(
          streamed.headers['content-range'],
          -1,
        );
        if (full > 0 && existing >= full) {
          if (await file.exists()) await file.delete();
          await partFile.rename(file.path);
          await _saveOfflineMeta(song, file.path, ext: ext);
          return file.path;
        }
        lastDownloadError = 'Erreur serveur (416)';
        return null;
      } else if (streamed.statusCode == 401 || streamed.statusCode == 403) {
        lastDownloadError = 'Téléchargement non autorisé';
        return null;
      } else {
        lastDownloadError = 'Erreur serveur (${streamed.statusCode})';
        return null;
      }

      // Contrôle d'espace disque : on garde une marge de sécurité.
      final available = await getAvailableStorageBytes();
      if (available != null && total > 0) {
        final needed = total - existing;
        if (needed > 0 && needed + _downloadStorageMargin > available) {
          lastDownloadError =
              'Espace insuffisant : ${_formatMegabytes(needed)} requis';
          return null;
        }
      }

      int received = existing;
      sink = resuming
          ? partFile.openWrite(mode: FileMode.append)
          : partFile.openWrite();

      await for (final chunk in streamed.stream) {
        if (_cancelledDownloads.contains(cleanHash)) {
          cancelled = true;
          break;
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (cancelled) {
        // Annulation explicite : le `.part` ne sert plus à rien.
        lastDownloadError = 'Téléchargement annulé';
        try { await partFile.delete(); } catch (_) {}
        return null;
      }

      // Vérification d'intégrité minimale : taille annoncée vs reçue.
      // En cas d'échec on CONSERVE le `.part` : le prochain essai reprendra
      // là où le flux s'est arrêté au lieu de tout retélécharger.
      if (received == 0 || (total > 0 && received != total)) {
        lastDownloadError = received == 0
            ? 'Aucune donnée reçue'
            : 'Téléchargement incomplet — relancez pour reprendre';
        return null;
      }

      if (await file.exists()) await file.delete();
      await partFile.rename(file.path);

      // Sauvegarder les métadonnées pour affichage dans Downloads screen
      await _saveOfflineMeta(song, file.path, ext: ext);

      return file.path;
    } catch (e) {
      lastDownloadError = 'Réseau interrompu — relancez pour reprendre';
      debugPrint('downloadTrack error: $e');
      return null;
    } finally {
      try { await sink?.close(); } catch (_) {}
      // Ne jamais supprimer un `.part` non annulé : il permet la reprise.
      if (cancelled && partFile != null) {
        try { if (await partFile.exists()) await partFile.delete(); } catch (_) {}
      }
      _cancelledDownloads.remove(cleanHash);
    }
  }

  String _formatMegabytes(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} Mo';

  int _totalFromContentRange(String? header, int fallback) {
    if (header != null) {
      final slash = header.lastIndexOf('/');
      if (slash >= 0) {
        final parsed = int.tryParse(header.substring(slash + 1).trim());
        if (parsed != null && parsed > 0) return parsed;
      }
    }
    return fallback;
  }

  /// Espace libre (octets) sur le stockage de l'application.
  ///
  /// Fourni par Android via un MethodChannel ; retourne `null` sur les
  /// plateformes qui ne l'implémentent pas (le contrôle est alors ignoré).
  Future<int?> getAvailableStorageBytes() async {
    try {
      const channel = MethodChannel('com.mixypunk.askasound/storage');
      final value = await channel.invokeMethod<num>('availableBytes');
      return value?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Demande l'interruption d'un téléchargement en cours. Le fichier `.part`
  /// est supprimé (un téléchargement annulé volontairement ne doit pas être
  /// repris). Les coupures réseau, elles, conservent le `.part` pour la reprise.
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
      // Écriture atomique : un arrêt brutal ne laisse pas un meta tronqué.
      final tmp = File('${metaFile.path}.tmp');
      await tmp.writeAsString(json.encode(meta), flush: true);
      await tmp.rename(metaFile.path);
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
      final tracks = <Map<String, dynamic>>[];
      await for (final entity in offlineDir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        // Ni métadonnées, ni fichiers partiels/temporaires : uniquement l'audio final.
        if (name.endsWith('.meta.json')) continue;
        if (name.endsWith('.part')) continue;
        if (name.endsWith('.tmp')) continue;
        final hash = name.split('.').first;
        if (hash.isEmpty) continue;
        tracks.add({'path': entity.path, 'hash': hash});
      }
      return tracks;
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

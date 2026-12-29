part of '../player_provider.dart';

extension PlayerQueueExt on PlayerProvider {
  AudioSource _buildSource(Song song) {
    String? localPath = song.filepath;

    if (localPath == null || !localPath.contains('/offline/')) {
      final offlineDir = _api.offlineDirPath;
      if (offlineDir != null) {
        final extRaw = (song.filepath ?? '').split('.').last.toLowerCase();
        final ext = (extRaw.isNotEmpty && extRaw.length <= 4 && extRaw != song.filepath) ? extRaw : 'mp3';
        final safeHash = song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
        final possibleLocalPath = '$offlineDir/$safeHash.$ext';
        if (File(possibleLocalPath).existsSync()) {
          localPath = possibleLocalPath;
        }
      }
    }

    final isLocal = localPath != null && localPath.contains('/offline/');
    final isDeezerPreview = song.hash.startsWith('dz_');

    final uri = isLocal
        ? Uri.file(localPath)
        : isDeezerPreview
            ? Uri.parse(song.filepath ?? '')
            : Uri.parse(_api.getStreamUrl(song.hash, filepath: song.filepath));

    final headers = (isLocal || isDeezerPreview) ? null : _api.authHeaders;

    return AudioSource.uri(
      uri,
      headers: headers,
      tag: MediaItem(
        id:     song.hash,
        title:  song.title,
        artist: song.artist,
        album:  song.album,
        artUri: Uri.parse(_api.getArtworkUrl(song.image ?? song.hash)),
      ),
    );
  }

  /// Version async de _buildSource — obtient un stream token frais via await.
  /// À utiliser dans _restoreQueue et _rebuildPlaylist pour éviter le bug
  /// où le stream token (durée 13 min) est expiré après un redémarrage ou
  /// après 1h d'inactivité.
  Future<AudioSource> _buildSourceAsync(Song song) async {
    String? localPath = song.filepath;

    if (localPath == null || !localPath.contains('/offline/')) {
      final offlineDir = _api.offlineDirPath;
      if (offlineDir != null) {
        final extRaw = (song.filepath ?? '').split('.').last.toLowerCase();
        final ext = (extRaw.isNotEmpty && extRaw.length <= 4 && extRaw != song.filepath) ? extRaw : 'mp3';
        final safeHash = song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
        final possibleLocalPath = '$offlineDir/$safeHash.$ext';
        if (File(possibleLocalPath).existsSync()) {
          localPath = possibleLocalPath;
        }
      }
    }

    final isLocal = localPath != null && localPath.contains('/offline/');
    final isDeezerPreview = song.hash.startsWith('dz_');

    Uri uri;
    if (isLocal) {
      uri = Uri.file(localPath);
    } else if (isDeezerPreview) {
      uri = Uri.parse(song.filepath ?? '');
    } else {
      // Utilise buildStreamUrl (async) → obtient un token frais si expiré
      final streamUrl = await _api.buildStreamUrl(song.hash, filepath: song.filepath);
      uri = Uri.parse(streamUrl);
    }

    final headers = (isLocal || isDeezerPreview) ? null : _api.authHeaders;

    return AudioSource.uri(
      uri,
      headers: headers,
      tag: MediaItem(
        id:     song.hash,
        title:  song.title,
        artist: song.artist,
        album:  song.album,
        artUri: Uri.parse(_api.getArtworkUrl(song.image ?? song.hash)),
      ),
    );
  }

  // Reconstruit toute la ConcatenatingAudioSource depuis _queue
  // Utilise _buildSourceAsync pour garantir un stream token valide
  Future<void> _rebuildPlaylist({
    int startIndex = 0,
    Duration? position,
  }) async {
    try {
      final sources = await Future.wait(_queue.map(_buildSourceAsync));
      _playlist = ConcatenatingAudioSource(children: sources);

      await _player.setAudioSource(
        _playlist,
        initialIndex: startIndex,
        initialPosition: position ?? Duration.zero,
      );
    } catch (e) {
      debugPrint('_rebuildPlaylist error: $e');
    }
  }



  // ── Play ───────────────────────────────────────────────────────────────
  Future<void> playSong(Song song, {List<Song>? queue, int? index}) async {
    _error = null;
    // Toute lecture demandée explicitement par l'utilisateur doit empêcher
    // `_restoreQueue` (lancé dans le constructeur) de l'écraser en terminant
    // plus tard.
    _userStartedPlayback = true;
    _cancelCrossfade();
    _queueVersion++;

    if (queue != null) {
      _queue = List.from(queue);
      _currentIndex = index ?? queue.indexOf(song);
      if (_currentIndex < 0) _currentIndex = 0;
      await _rebuildPlaylist(startIndex: _currentIndex);
    } else if (!_queue.contains(song)) {
      _queue.add(song);
      _currentIndex = _queue.length - 1;
      if (_player.audioSource == null) {
        // Aucune source attachée (premier lancement, file non restaurée) :
        // `_playlist.add` + `seek` ne fonctionnerait pas.
        await _rebuildPlaylist(startIndex: _currentIndex);
      } else {
        await _playlist.add(await _buildSourceAsync(song));
        await _player.seek(Duration.zero, index: _currentIndex);
      }
    } else {
      _currentIndex = _queue.indexOf(song);
      await _player.seek(Duration.zero, index: _currentIndex);
    }

    _addToHistory(song);
    // IMPORTANT : ne PAS `await` play(). Avec just_audio, le Future ne se
    // complète qu'à la pause ou en fin de lecture : l'attendre bloquait
    // paroles, couleurs, persistance et hot-swap Deezer pendant toute la piste.
    _fetchLyrics();
    _fetchColors();
    _persistQueue();
    notify();
    unawaited(_player.play().catchError(_onPlayError));

    // Deezer background downloading and hot-swapping
    if (song.hash.startsWith('dz_')) {
      final deezerId = song.hash.replaceFirst('dz_', '');
      final startIndex = _currentIndex;
      _api.downloadDeezerTrack(deezerId).then((newHash) async {
        if (newHash == null || _disposed) return;
        // La piste a pu changer pendant le téléchargement : ne pas toucher à
        // la file si ce n'est plus le même titre au même index.
        if (currentSong?.hash != song.hash || _currentIndex != startIndex) return;
        final currentPos = _player.position;
        final updatedSong = Song(
          hash: newHash,
          title: song.title,
          artist: song.artist,
          album: song.album,
          albumHash: song.albumHash,
          artistHash: song.artistHash,
          duration: song.duration,
          image: song.image,
        );
        _queue[startIndex] = updatedSong;
        await _playlist.insert(startIndex + 1, await _buildSourceAsync(updatedSong));
        await _player.seek(currentPos, index: startIndex + 1);
        await _playlist.removeAt(startIndex);
        notify();
      });
    }
  }

  // ── Controls ───────────────────────────────────────────────────────────
  Future<void> playPause() async {
    _cancelCrossfade();
    if (_isPlaying) {
      await _player.pause();
    } else {
      // Après la fin de la file, just_audio reste sur `completed` : sans
      // repositionnement, `play()` ne redémarre rien.
      if (_player.processingState == ProcessingState.completed) {
        await _player.seek(Duration.zero, index: _currentIndex);
      }
      await _player.play();
    }
  }

  Future<void> next({bool restoreVolume = true}) async {
    if (_queue.isEmpty) return;
    _crossfadeTimer?.cancel();
    _crossfading = false;
    // Restaurer le volume avant de passer au titre suivant
    if (restoreVolume && _player.volume < _volume) {
      await _player.setVolume(_volume);
    }
    // En mode aléatoire, just_audio a déjà mélangé son ordre interne : on le
    // laisse avancer dans CET ordre (lecture sans répétition) au lieu de tirer
    // un index au hasard. `previous()` peut ainsi revenir au titre réellement
    // joué juste avant.
    if (_player.hasNext) {
      await _player.seekToNext();
    } else if (_repeatMode == RepeatMode.all) {
      await _player.seek(Duration.zero, index: 0);
    }
    await _player.play();
  }

  Future<void> previous() async {
    if (_queue.isEmpty) return;
    _crossfadeTimer?.cancel();
    _crossfading = false;
    if (_player.volume < _volume) await _player.setVolume(_volume);
    if (_position.inSeconds > 3) {
      await _player.seek(Duration.zero);
      return;
    }
    // Même logique pour le retour : `seekToPrevious` suit l'historique réel
    // de l'ordre courant (y compris mélangé), contrairement à un tirage random.
    if (_player.hasPrevious) {
      await _player.seekToPrevious();
    } else if (_repeatMode == RepeatMode.all) {
      await _player.seek(Duration.zero, index: _queue.length - 1);
    }
    await _player.play();
  }

  Future<void> seek(Duration position) async {
    _cancelCrossfade();
    _position = position;
    _lastPositionNotify = DateTime.now();
    notify();
    await _player.seek(position);
    _persistQueue();
  }

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    await _player.setVolume(_volume);
    notify();
  }

  void toggleRepeat() {
    _cancelCrossfade();
    _repeatMode =
        RepeatMode.values[(_repeatMode.index + 1) % RepeatMode.values.length];
    switch (_repeatMode) {
      case RepeatMode.off:
        _player.setLoopMode(LoopMode.off);
        break;
      case RepeatMode.all:
        _player.setLoopMode(LoopMode.all);
        break;
      case RepeatMode.one:
        _player.setLoopMode(LoopMode.one);
        break;
    }
    notify();
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    _player.setShuffleModeEnabled(_shuffle);
    notify();
  }

  // ── Queue management ───────────────────────────────────────────────────
  Future<void> addToQueue(Song song) async {
    if (_queue.contains(song)) return;
    final wasEmpty = _queue.isEmpty;
    _queue.add(song);
    if (wasEmpty) {
      // Aucun titre courant : attacher la file pour rendre le titre jouable.
      _currentIndex = 0;
      await _rebuildPlaylist(startIndex: 0);
    } else if (_player.audioSource != null) {
      await _playlist.add(await _buildSourceAsync(song));
    }
    _queueVersion++;
    _persistQueue();
    notify();
  }

  Future<void> addNextInQueue(Song song) async {
    final oldIndex = _queue.indexOf(song);
    // « Lire ensuite » sur le titre en cours n'a pas de sens : on l'ignore
    // pour préserver l'invariant _queue.length == _playlist.length.
    if (oldIndex == _currentIndex) return;

    if (oldIndex >= 0) {
      _queue.removeAt(oldIndex);
      if (_player.audioSource != null) {
        // Retirer aussi l'ancienne source : sinon la playlist garde un doublon
        // et les index divergent (mauvais titre affiché, RangeError ailleurs).
        await _playlist.removeAt(oldIndex);
      }
      if (oldIndex < _currentIndex) _currentIndex--;
    }

    final insertAt = (_currentIndex + 1).clamp(0, _queue.length);
    _queue.insert(insertAt, song);
    if (_player.audioSource != null) {
      await _playlist.insert(insertAt, await _buildSourceAsync(song));
    }
    if (insertAt <= _currentIndex) _currentIndex++;
    _queueVersion++;
    _persistQueue();
    notify();
  }

  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _queue.length) return;
    if (index == _currentIndex) return;
    if (index < _currentIndex) _currentIndex--;
    _queue.removeAt(index);
    if (_player.audioSource != null) {
      await _playlist.removeRange(index, index + 1);
    }
    _queueVersion++;
    _persistQueue();
    notify();
  }

  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;
    if (oldIndex < newIndex) newIndex--;
    newIndex = newIndex.clamp(0, _queue.length - 1);
    if (oldIndex == newIndex) return;

    final wasPlaying = _isPlaying;
    final position = _player.position;
    final song = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, song);
    if (oldIndex == _currentIndex) {
      _currentIndex = newIndex;
    } else if (oldIndex < _currentIndex && newIndex >= _currentIndex) {
      _currentIndex--;
    } else if (oldIndex > _currentIndex && newIndex <= _currentIndex) {
      _currentIndex++;
    }

    // Reconstruire la playlist en conservant la position de lecture : sans
    // cela, réordonner coupait la musique et repartait de zéro.
    await _rebuildPlaylist(startIndex: _currentIndex, position: position);
    if (wasPlaying) unawaited(_player.play().catchError(_onPlayError));
    _queueVersion++;
    _persistQueue();
    notify();
  }

  // ── Widget & notification ─────────────────────────────────────────────
}


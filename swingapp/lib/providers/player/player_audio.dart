part of '../player_provider.dart';

extension PlayerAudio on PlayerProvider {
  void _initPlayer() {
    _player = AudioPlayer();

    // Écouter l'index courant — just_audio gère le passage automatique entre titres
    _subs.add(_player.currentIndexStream.listen((idx) {
      if (idx != null && idx != _currentIndex && idx < _queue.length) {
        _currentIndex = idx;
        _fetchLyrics();
        _fetchColors();
        _updateWidget();
        _persistQueue();
        if (mounted) notify();
      }
    }));

    _subs.add(_player.playbackEventStream.listen(
      (_) {},
      onError: (Object e, StackTrace st) => _onPlayError(e, st),
    ));

    _subs.add(_player.playerStateStream.listen((state) {
      // À la fin de la file, just_audio garde `playing == true` tout en
      // émettant `completed` : sans ce garde-fou, le bouton restait sur
      // « pause » et ne relançait rien.
      _isPlaying = state.playing &&
          state.processingState != ProcessingState.completed;
      _isLoading = state.processingState == ProcessingState.loading ||
          state.processingState == ProcessingState.buffering;
      if (state.processingState == ProcessingState.completed) {
        // Fin de la playlist complète
        if (_repeatMode == RepeatMode.all) {
          _player.seek(Duration.zero, index: 0);
          _player.play();
        }
      }
      _updateWidget();
      if (mounted) notify();
    }));

    _subs.add(_player.positionStream.listen((pos) {
      _position = pos;
      // Déclencher le crossfade N secondes avant la fin
      if (_crossfadeSeconds > 0 &&
          !_crossfading &&
          _duration.inSeconds > _crossfadeSeconds + 2 &&
          pos.inSeconds >= _duration.inSeconds - _crossfadeSeconds &&
          _isPlaying) {
        _startCrossfade();
      }
      // Throttle : ne notifier l'UI qu'au max toutes les 500ms
      // Les widgets qui ont besoin de la position exacte l'écoutent via StreamBuilder
      if (!mounted) return;
      final now = DateTime.now();
      if (now.difference(_lastPositionNotify) >= PlayerProvider._positionNotifyThrottle) {
        _lastPositionNotify = now;
        notify();
      }
    }));

    _subs.add(_player.durationStream.listen((dur) {
      _duration = dur ?? Duration.zero;
      if (mounted) notify();
    }));

    // Configurer la répétition dans just_audio
    _player.setLoopMode(LoopMode.off);
  }

  // Erreur de lecture (401/404, réseau coupé, fichier corrompu…) : sans ce
  // handler, just_audio avalait l'exception et l'UI restait bloquée sur un
  // spinner ou un bouton muet.
  void _onPlayError(Object e, StackTrace st) {
    _isLoading = false;
    _isPlaying = false;
    _error = e.toString();
    LoggerService.error('Playback error', e, st);
    if (mounted) notify();
  }

  // ── Construction de la playlist ────────────────────────────────────────
  // Construit un AudioSource pour un titre (sync — utilise getStreamUrl)
  // Si le fichier est stocké localement (offline), utilise le chemin local
}



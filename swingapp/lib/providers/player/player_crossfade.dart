part of '../player_provider.dart';

extension PlayerCrossfade on PlayerProvider {
  Future<void> setCrossfade(int seconds) async {
    _crossfadeSeconds = seconds.clamp(0, 12);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('crossfade_seconds', _crossfadeSeconds);
    notify();
  }

  Future<void> _loadCrossfade() async {
    final prefs = await SharedPreferences.getInstance();
    _crossfadeSeconds = prefs.getInt('crossfade_seconds') ?? 0;
  }

  /// Annule un éventuel crossfade en cours (changement de titre, seek,
  /// pause…) et restaure le volume. Sans cela, un timer lancé avant l'action
  /// continuait et appelait `next()` au milieu de la nouvelle piste.
  void _cancelCrossfade() {
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    if (_crossfading) {
      _crossfading = false;
      _player.setVolume(_volume);
    }
  }

  /// Démarre le fondu sortant et enchaîne sur le titre suivant.
  /// Appelé [_crossfadeSeconds] secondes avant la fin du titre.
  Future<void> _startCrossfade() async {
    if (_crossfading || _crossfadeSeconds <= 0) return;
    // En répétition d'un seul titre, le crossfade ne doit pas passer au
    // suivant.
    if (_repeatMode == RepeatMode.one) return;
    if (!_player.hasNext && _repeatMode != RepeatMode.all) return;
    _crossfading = true;

    final steps    = _crossfadeSeconds * 20;  // 20 ticks/s
    final interval = const Duration(milliseconds: 50);
    final startVol = _volume;
    int tick = 0;

    _crossfadeTimer?.cancel();
    _crossfadeTimer = Timer.periodic(interval, (t) async {
      tick++;
      final ratio = tick / steps;
      if (ratio >= 1.0 || !mounted) {
        t.cancel();
        _crossfading = false;
        if (!mounted) return;
        // Passer au titre suivant SANS restaurer le volume (sinon saut
        // audible à plein volume), puis fondre depuis 0.
        await _player.setVolume(0);
        await next(restoreVolume: false);
        await _fadeIn(startVol);
        return;
      }
      // Fade out progressif
      await _player.setVolume(startVol * (1.0 - ratio));
    });
  }

  Future<void> _fadeIn(double targetVolume) async {
    _fadeId++;
    final currentFadeId = _fadeId;
    const steps    = 30;
    const interval = Duration(milliseconds: 50);
    for (int i = 0; i <= steps; i++) {
      if (!mounted || _fadeId != currentFadeId) return;
      await _player.setVolume(targetVolume * (i / steps));
      await Future.delayed(interval);
    }
    if (_fadeId == currentFadeId && mounted) await _player.setVolume(targetVolume);
  }

}

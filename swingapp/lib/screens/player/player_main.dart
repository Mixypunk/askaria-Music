part of '../player_screen.dart';

class PlayerScreen extends StatefulWidget {
  PlayerScreen({super.key});
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with TickerProviderStateMixin {

  // PageView controller — swipe horizontal entre Player / Paroles / Queue
  late PageController _pageController;
  int _page = 0;

  // Animation couleur
  late AnimationController _colorAnim;
  Color _prevAccent = Color(0xFF4776E6);
  Color _currAccent = Color(0xFF4776E6);

  // Fond flouté
  Uint8List? _bgImage;
  String? _bgHash;
  DynamicColors? _remoteColors;
  String? _remoteColorsHash;

  // Guard pour ne déclencher _loadBg/_animateTo qu'au vrai changement de chanson
  String? _lastSongHash;

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    _colorAnim = AnimationController(
        vsync: this, duration: Duration(milliseconds: 700));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Lire une seule fois — pas de rebuild déclenché par ce read
    final player = context.read<PlayerProvider>();
    final connect = context.read<ConnectControllerProvider>();
    final song = connect.isConnected ? connect.currentSong : player.currentSong;
    if (song == null) return;
    final hash = song.image ?? song.hash;
    // Ne déclencher que si la chanson a vraiment changé
    if (hash == _lastSongHash) return;
    _lastSongHash = hash;
    _loadBg(hash);
    _animateTo(_accentFor(player, connect, song, hash));
  }

  Color _accentFor(PlayerProvider player, ConnectControllerProvider connect,
      dynamic song, String imageKey) {
    if (!connect.isConnected) return player.dynamicColors.accent;
    if (_remoteColorsHash == imageKey && _remoteColors != null) {
      return _remoteColors!.accent;
    }
    if (player.currentSong?.hash == song.hash) {
      return player.dynamicColors.accent;
    }
    return DynamicColors.fallback().accent;
  }

  @override
  void dispose() {
    _pageController.dispose();
    _colorAnim.dispose();
    super.dispose();
  }

  Future<void> _loadBg(String imageField) async {
    if (_bgHash == imageField) return;
    _bgHash = imageField;
    if (_remoteColors != null && mounted) {
      setState(() {
        _remoteColors = null;
        _remoteColorsHash = null;
      });
    }
    // Réutiliser le cache artCache (déjà téléchargé par ArtworkWidget ou _fetchColors)
    final api = SwingApiService();
    final url = api.getThumbnailUrl(imageField);
    final cached = artCache.getSync(url);
    if (cached != null) {
      _applyBgBytes(imageField, cached);
      return;
    }
    // Fallback : télécharger seulement si pas en cache
    try {
      final r = await http.get(
        Uri.parse(url),
        headers: api.authHeaders,
      ).timeout(Duration(seconds: 6));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
        artCache.put(url, r.bodyBytes);
        if (mounted && _bgHash == imageField) {
          _applyBgBytes(imageField, r.bodyBytes);
        }
      }
    } catch (e) { debugPrint('player screen sheet error: $e'); }
  }

  Future<void> _applyBgBytes(String imageField, Uint8List bytes) async {
    if (!mounted || _bgHash != imageField) return;
    setState(() => _bgImage = bytes);
    try {
      // Couleurs dynamiques de la pochette distante (cache partagé).
      final colors = await ColorService.fromBytes(imageField, bytes);
      if (!mounted || _bgHash != imageField) return;
      setState(() {
        _remoteColors = colors;
        _remoteColorsHash = imageField;
      });
    } catch (_) {}
  }

  void _animateTo(Color newAccent) {
    if (newAccent == _currAccent) return;
    _prevAccent = _currAccent;
    _currAccent = newAccent;
    _colorAnim.forward(from: 0);
  }

  void _openLyricsSheet() {
    final connect = context.read<ConnectControllerProvider>();
    final player = context.read<PlayerProvider>();
    final remote = connect.isConnected;
    final song = remote ? connect.currentSong : player.currentSong;
    if (song == null) return;
    final imageKey = song.image ?? song.hash;
    final remoteColors =
        _remoteColorsHash == imageKey ? _remoteColors : null;
    final colors = remote
        ? (remoteColors ??
            (player.currentSong?.hash == song.hash
                ? player.dynamicColors
                : DynamicColors.fallback()))
        : player.dynamicColors;
    Navigator.push(context, PageRouteBuilder(
      opaque: false,
      barrierColor: Colors.black54,
      pageBuilder: (_, a, __) => _LyricsOverlay(
        player: player,
        connect: remote ? connect : null,
        song: song,
        accent: colors.accent,
      ),
      transitionsBuilder: (_, a, __, child) => SlideTransition(
        position: Tween(begin: Offset(0, 1), end: Offset.zero)
            .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
        child: child,
      ),
    ));
  }




  @override
  Widget build(BuildContext context) {
    // Selector2 sur l'identité de la chanson affichée et la couleur accent :
    // - en mode Connect, la source est l'appareil piloté (TV ou PC)
    // - rebuild si la chanson change ou si les couleurs arrivent
    return Selector2<PlayerProvider, ConnectControllerProvider,
        (bool, String?, String?, Color)>(
      selector: (_, p, c) => (
        c.isConnected,
        p.currentSong?.hash,
        c.isConnected ? c.currentSong?.hash : null,
        p.dynamicColors.accent,
      ),
      builder: (ctx, data, _) {
        final connected = data.$1;
        final player = context.read<PlayerProvider>();
        final connect = context.read<ConnectControllerProvider>();
        final song = connected ? connect.currentSong : player.currentSong;
        final deviceName = connect.connectedDeviceName;
        if (song == null) {
          final message = connected
              ? 'Aucune lecture en cours sur ${deviceName ?? "l'appareil"}'
              : 'Aucune musique';
          return Scaffold(
            backgroundColor: Sp.bg,
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    connected
                        ? Icons.cast_connected_rounded
                        : Icons.music_off_rounded,
                    color: Colors.white38,
                    size: 44,
                  ),
                  const SizedBox(height: 12),
                  Text(message,
                      style: const TextStyle(color: Colors.white),
                      textAlign: TextAlign.center),
                ],
              ),
            ),
          );
        }

        // Lecture non-réactive (ne déclenche pas de rebuild)
        final dc = player.dynamicColors;
        final imageKey = song.image ?? song.hash;
        final remoteColors =
            _remoteColorsHash == imageKey ? _remoteColors : null;
        final colors = connected
            ? (remoteColors ??
                (player.currentSong?.hash == song.hash
                    ? dc
                    : DynamicColors.fallback()))
            : dc;

        // Déclencher _loadBg/_animateTo si la chanson vient de changer
        // (didChangeDependencies ne suffit pas si le provider notifie après build)
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final newHash = song.image ?? song.hash;
          if (newHash != _lastSongHash) {
            _lastSongHash = newHash;
            _loadBg(newHash);
          }
          // Toujours animer vers la couleur la plus récente
          // (au cas où les couleurs distantes arrivent après le build)
          _animateTo(colors.accent);
        });

        return AnimatedBuilder(
          animation: _colorAnim,
          builder: (ctx, _) {
            final t = CurvedAnimation(parent: _colorAnim, curve: Curves.easeOut).value;
            final accent = Color.lerp(_prevAccent, _currAccent, t) ?? _currAccent;
            final dark = Color.lerp(
              HSLColor.fromColor(_prevAccent).withLightness(0.15).toColor(),
              colors.accentDark, t) ?? colors.accentDark;

            return Scaffold(
              backgroundColor: Sp.bg,
              body: Stack(children: [
                // ── Fond flouté ─────────────────────────────────────────
                if (_bgImage != null)
                  Positioned.fill(child: ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: 80, sigmaY: 80),
                    child: Image.memory(_bgImage!, fit: BoxFit.cover,
                      color: Colors.black.withValues(alpha: 0.58),
                      colorBlendMode: BlendMode.darken)))
                else
                  Positioned.fill(child: Container(
                    decoration: BoxDecoration(gradient: LinearGradient(
                      colors: [dark, Sp.bg], begin: Alignment.topCenter,
                      end: Alignment.bottomCenter, stops: [0.0, 0.65])))),
                Positioned.fill(child: Container(
                  decoration: BoxDecoration(gradient: LinearGradient(
                    colors: [dark.withValues(alpha: 0.5), Colors.transparent, Sp.bg.withValues(alpha: 0.65)],
                    begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    stops: [0.0, 0.4, 1.0])))),

                // ── Contenu principal ────────────────────────────────────
                GestureDetector(
                  onVerticalDragEnd: (d) {
                    if ((d.primaryVelocity ?? 0) > 400) {
                      Navigator.of(context).pop();
                    }
                  },
                  onHorizontalDragEnd: (d) {
                    if (_page != 0) return;
                    final v = d.primaryVelocity ?? 0;
                    if (v < -600) {
                      if (connect.isConnected) {
                        connect.next();
                      } else {
                        player.next();
                      }
                    } else if (v > 600) {
                      if (connect.isConnected) {
                        connect.previous();
                      } else {
                        player.previous();
                      }
                    }
                  },
                  child: SafeArea(child: Column(children: [

                  // Top bar : flèche bas + titre album + indicateurs de page
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Row(children: [
                      GestureDetector(
                        onTap: () => Navigator.pop(context),
                        child: Icon(Icons.keyboard_arrow_down_rounded,
                            size: 32, color: Colors.white),
                      ),
                      Expanded(child: Column(children: [
                        // Selector ciblé sur les paroles de la source active
                        Selector2<PlayerProvider, ConnectControllerProvider,
                            (bool, bool)>(
                          selector: (_, p, c) => c.isConnected
                              ? (c.hasLyrics, c.lyricsLoading)
                              : (p.hasLyrics, p.lyricsLoading),
                          builder: (_, data, __) {
                            final hasL = data.$1;
                            final loadL = data.$2;
                            final label = _page == 0
                                ? (connected
                                    ? 'LECTURE SUR ${(deviceName ?? 'APPAREIL').toUpperCase()}'
                                    : 'EN LECTURE')
                                : (hasL || loadL) && _page == 1
                                    ? 'PAROLES'
                                    : "FILE D'ATTENTE";
                            return Column(children: [
                              Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.white70, fontSize: 10,
                                    letterSpacing: 1.5, fontWeight: FontWeight.w600)),
                              SizedBox(height: 2),
                              Text(song.album, style: TextStyle(
                                  color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            ]);
                          },
                        ),
                      ])),
                      // Indicateur de page
                      Selector2<PlayerProvider, ConnectControllerProvider,
                          (bool, bool)>(
                        selector: (_, p, c) => c.isConnected
                            ? (c.hasLyrics, c.lyricsLoading)
                            : (p.hasLyrics, p.lyricsLoading),
                        builder: (_, data, __) => _PageDots(
                          current: _page,
                          accent: accent,
                          count: (data.$1 || data.$2) ? 3 : 2),
                      ),
                    ]),
                  ),

                  // PageView dynamique
                  Expanded(child: Selector2<PlayerProvider,
                      ConnectControllerProvider, (bool, bool)>(
                    selector: (_, p, c) => c.isConnected
                        ? (c.hasLyrics, c.lyricsLoading)
                        : (p.hasLyrics, p.lyricsLoading),
                    builder: (_, data, __) => PageView(
                      controller: _pageController,
                      onPageChanged: (p) => setState(() => _page = p),
                      children: [
                        // ── Page 0 : Player ────────────────────────────────
                        _PlayerPage(
                          player: player,
                          song: song,
                          accent: accent,
                          hasLyrics: data.$1,
                          onLyricsTap: _openLyricsSheet,
                        ),
                        // ── Page 1 : Paroles (seulement si dispo) ──────────
                        if (data.$1 || data.$2)
                          _LyricsPage(
                            player: player,
                            connect: connected ? connect : null,
                            accent: accent,
                          ),
                        // ── Page 2 : File d'attente ────────────────────────
                        connected
                            ? const _RemoteUnavailablePage(
                                icon: Icons.queue_music_rounded,
                                message: "File d'attente disponible sur l'appareil contrôlé",
                              )
                            : _QueuePage(player: player, accent: accent),
                      ],
                    ),
                  )),
                ])),     // Column + SafeArea
                ),        // GestureDetector
              ]),         // Stack children
            );            // Scaffold
          },              // AnimatedBuilder builder
        );                // AnimatedBuilder
      },                  // Selector2 builder
    );                    // Selector2
  }                       // build()
}                         // class

// ── Indicateur de page (3 points) ─────────────────────────────────────────────

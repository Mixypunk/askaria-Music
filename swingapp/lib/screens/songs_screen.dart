import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../main.dart';
import '../models/song.dart';
import '../services/api_service.dart';
import '../providers/player_provider.dart';
import '../widgets/song_tile.dart';

class SongsScreen extends StatefulWidget {
  SongsScreen({super.key});
  @override
  State<SongsScreen> createState() => _SongsScreenState();
}

class _SongsScreenState extends State<SongsScreen> {
  List<Song> _songs = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try { _songs = await SwingApiService().getAllSongs(); }
    catch (e) { _error = e.toString(); }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Sp.bg,
      body: CustomScrollView(slivers: [
        SliverAppBar(
          floating: true,
          backgroundColor: Sp.bg,
          title: GText('Ma Musique',
            s: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          actions: [
            if (_songs.isNotEmpty)
              IconButton(
                icon: GIcon(Icons.play_circle_fill_rounded, size: 34),
                onPressed: () => context.read<PlayerProvider>()
                    .playSong(_songs.first, queue: _songs, index: 0),
              ),
            IconButton(
              icon: Icon(Icons.logout_rounded, color: Sp.white70),
              onPressed: () => _confirmLogout(context),
            ),
          ],
        ),
        if (_loading)
          SliverFillRemaining(child: Center(
            child: CircularProgressIndicator(color: Sp.g2)))
        else if (_error != null)
          SliverFillRemaining(child: _ErrorView(onRetry: _load))
        else
          SliverList(delegate: SliverChildBuilderDelegate(
            (ctx, i) => SongTile(song: _songs[i], queue: _songs, index: i),
            childCount: _songs.length,
          )),
      ]),
    );
  }

  void _confirmLogout(BuildContext context) => showDialog(
    context: context,
    builder: (_) => AlertDialog(
      backgroundColor: Sp.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text('Déconnexion', style: TextStyle(color: Sp.white)),
      content: Text('Tu veux te déconnecter ?',
          style: TextStyle(color: Sp.white70)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context),
            child: Text('Annuler', style: TextStyle(color: Sp.white70))),
        TextButton(onPressed: () async {
          await SwingApiService().logout();
          if (!context.mounted) return;
          Navigator.of(context)
              .pushNamedAndRemoveUntil('/login', (route) => false);
        }, child: Text('Déconnexion', style: TextStyle(color: Colors.redAccent))),
      ],
    ),
  );
}

class _ErrorView extends StatelessWidget {
  final VoidCallback onRetry;
  _ErrorView({required this.onRetry});
  @override
  Widget build(BuildContext context) => Center(child: Column(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      GIcon(Icons.wifi_off_rounded, size: 64),
      SizedBox(height: 16),
      Text('Erreur de connexion', style: TextStyle(color: Sp.white, fontSize: 16)),
      SizedBox(height: 20),
      GestureDetector(
        onTap: onRetry,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 28, vertical: 12),
          decoration: BoxDecoration(gradient: kGrad, borderRadius: BorderRadius.circular(24)),
          child: Text('Réessayer', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        ),
      ),
    ],
  ));
}

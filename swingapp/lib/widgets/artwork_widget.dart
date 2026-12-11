import 'dart:typed_data';
import 'dart:async';
import 'package:flutter/material.dart';
import '../main.dart';
import 'package:http/http.dart' as http;
import '../services/api_service.dart';

import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:askaria/services/logger_service.dart';

// Cache hybride : LRU RAM (100) + Cache Disque asynchrone borné.
class _ImageCache {
  static const _maxSize = 100;
  static const _maxDiskBytes = 250 * 1024 * 1024; // 250 Mo
  static const _maxDiskFiles = 800;
  static const _trimEvery = 15;

  final String _folder;
  final bool _trimDisk;
  final _map = <String, Uint8List>{};
  final _order = <String>[];
  Directory? _cacheDir;
  bool _trimming = false;
  int _putCount = 0;
  late final Future<void> _ready;

  _ImageCache({String folder = 'art_cache', bool trimDisk = true})
      : _folder = folder,
        _trimDisk = trimDisk {
    _ready = _initDir();
  }

  Future<void> _initDir() async {
    try {
      final temp = await getTemporaryDirectory();
      _cacheDir = Directory('${temp.path}/$_folder');
      if (!await _cacheDir!.exists()) {
        await _cacheDir!.create(recursive: true);
      }
      if (_trimDisk) unawaited(_trimDiskCache());
    } catch (e) {
      LoggerService.warning('Initialisation cache images ignorée', e);
    }
  }

  String _sanitize(String key) => key.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');

  /// Tente de récupérer l'image depuis la RAM, sinon depuis le disque (si awaitable)
  Uint8List? getSync(String key) {
    if (_map.containsKey(key)) {
      _order.remove(key);
      _order.add(key);
      return _map[key];
    }
    return null;
  }

  Future<Uint8List?> getAsync(String key) async {
    final ram = getSync(key);
    if (ram != null) return ram;

    // Fallback disque (en attendant la fin de l'initialisation si nécessaire)
    await _ready;
    if (_cacheDir == null) return null;
    final file = File('${_cacheDir!.path}/${_sanitize(key)}');
    if (await file.exists()) {
      try {
        final bytes = await file.readAsBytes();
        _putRam(key, bytes); // Remet en RAM
        return bytes;
      } catch (e) { LoggerService.warning('Silent error caught in artwork_widget.dart', e); }
    }
    return null;
  }

  void _putRam(String key, Uint8List data) {
    if (_map.containsKey(key)) {
      _order.remove(key);
    } else if (_map.length >= _maxSize) {
      final oldest = _order.removeAt(0);
      _map.remove(oldest);
    }
    _map[key] = data;
    _order.add(key);
  }

  void put(String key, Uint8List data) {
    _putRam(key, data);
    // Sauvegarde disque asynchrone (attend l'init si elle est encore en cours).
    if (_cacheDir != null) {
      _writeDisk(key, data);
    } else {
      unawaited(_ready.then((_) => _writeDisk(key, data)));
    }
    if (_trimDisk) {
      _putCount++;
      if (_putCount % _trimEvery == 0) unawaited(_trimDiskCache());
    }
  }

  void _writeDisk(String key, Uint8List data) {
    final dir = _cacheDir;
    if (dir == null) return;
    final file = File('${dir.path}/${_sanitize(key)}');
    file.writeAsBytes(data, flush: true).catchError((_) => file);
  }

  /// Évince les images les plus anciennes quand le cache disque dépasse sa
  /// limite (nombre de fichiers ou octets). Le cache `offline_art` est épinglé
  /// (pas de trim) pour que les pochettes hors ligne restent disponibles.
  Future<void> _trimDiskCache() async {
    final dir = _cacheDir;
    if (_trimming || dir == null || !await dir.exists()) return;
    _trimming = true;
    try {
      final files = <File>[];
      int total = 0;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        files.add(entity);
        try { total += await entity.length(); } catch (_) {}
      }
      if (files.length <= _maxDiskFiles && total <= _maxDiskBytes) return;

      final stats = <MapEntry<File, DateTime>>[];
      for (final f in files) {
        try { stats.add(MapEntry(f, (await f.stat()).modified)); } catch (_) {}
      }
      stats.sort((a, b) => a.value.compareTo(b.value));

      int count = files.length;
      for (final entry in stats) {
        if (count <= _maxDiskFiles && total <= _maxDiskBytes) break;
        try {
          final len = await entry.key.length();
          await entry.key.delete();
          total -= len;
          count--;
        } catch (_) {}
      }
    } catch (e) {
      LoggerService.warning('Nettoyage cache images ignoré', e);
    } finally {
      _trimming = false;
    }
  }

  int get count => _map.length;

  void clear() {
    _map.clear();
    _order.clear();
    if (_cacheDir != null && _cacheDir!.existsSync()) {
      _cacheDir!.deleteSync(recursive: true);
      _cacheDir!.createSync();
    }
  }
}

final artCache = _ImageCache();
// Cache épinglé pour les pochettes nécessaires hors ligne : jamais évincé par
// le nettoyage automatique du cache visuel.
final offlineArtCache = _ImageCache(folder: 'offline_art', trimDisk: false);
final _inFlight = <String, Future<Uint8List?>>{};

/// Cherche une image dans le cache hors ligne puis dans le cache visuel normal.
Future<Uint8List?> _getCachedArtwork(String url) async {
  return await offlineArtCache.getAsync(url) ?? await artCache.getAsync(url);
}

/// Pré-télécharge une image et l'écrit dans le cache disque partagé.
///
/// Utilisé lors d'un téléchargement hors ligne : la pochette est ainsi
/// garantie disponible même si l'utilisateur ne l'a jamais affichée avant.
Future<void> prefetchArtwork(String url, {Map<String, String>? headers}) async {
  if (url.isEmpty) return;
  if (await offlineArtCache.getAsync(url) != null) return;
  try {
    final response = await http
        .get(Uri.parse(url), headers: headers)
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
      offlineArtCache.put(url, response.bodyBytes);
    }
  } catch (e) {
    LoggerService.warning('prefetchArtwork ignoré', e);
  }
}

class ArtworkWidget extends StatefulWidget {
  final String hash;
  final double size;
  final String type;
  final BorderRadius? borderRadius;

  /// Mode hors ligne : ne lit que le cache (RAM/disque), sans requête réseau.
  final bool cacheOnly;

  const ArtworkWidget({
    super.key,
    required this.hash,
    this.size = 48,
    this.type = 'track',
    this.borderRadius,
    this.cacheOnly = false,
  });

  @override
  State<ArtworkWidget> createState() => _ArtworkWidgetState();
}

class _ArtworkWidgetState extends State<ArtworkWidget> {
  Uint8List? _bytes;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ArtworkWidget old) {
    super.didUpdateWidget(old);
    if (old.hash != widget.hash) {
      setState(() { _bytes = null; _loading = true; });
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.hash.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final api = SwingApiService();
    final url = api.getArtworkUrl(widget.hash);

    // Vérifier le cache d'abord (RAM puis Disque)
    final cached = await _getCachedArtwork(url);
    if (cached != null) {
      if (mounted) setState(() { _bytes = cached; _loading = false; });
      return;
    }

    // Hors ligne : on ne tente pas le réseau (évite 8 s d'attente par tuile).
    if (widget.cacheOnly) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    // Dédupliquer les requêtes en vol
    final future = _inFlight[url] ?? _fetchImage(url, api);
    _inFlight[url] = future;

    final result = await future;
    _inFlight.remove(url);

    if (mounted) setState(() { _bytes = result; _loading = false; });
  }

  Future<Uint8List?> _fetchImage(String url, SwingApiService api) async {
    try {
      final isOurApi = url.startsWith(api.baseUrl);
      final response = await http.get(
        Uri.parse(url),
        headers: isOurApi ? api.authHeaders : null,
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
        artCache.put(url, response.bodyBytes);
        return response.bodyBytes;
      }
    } catch (e) { LoggerService.warning('Silent error caught in artwork_widget.dart', e); }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final br = widget.borderRadius ?? BorderRadius.circular(4);
    final size = widget.size;

    if (_loading) {
      return RepaintBoundary(
        child: ClipRRect(
          borderRadius: br,
          child: Container(
            width: size, height: size,
            color: Sp.card,
            child: Center(child: SizedBox(
              width: size * 0.3, height: size * 0.3,
              child: const CircularProgressIndicator(
                  strokeWidth: 1.5, color: Colors.white24))),
          ),
        ),
      );
    }
    if (_bytes == null) {
      return RepaintBoundary(
        child: ClipRRect(
          borderRadius: br,
          child: Container(
            width: size, height: size,
            color: Sp.card,
            child: Icon(Icons.music_note_rounded,
              size: size * 0.45, color: Sp.white40),
          ),
        ),
      );
    }
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: br,
        child: Image.memory(_bytes!,
          width: size, height: size,
          fit: BoxFit.cover,
          cacheWidth: size.isFinite ? (size * 2).toInt() : null,
          cacheHeight: size.isFinite ? (size * 2).toInt() : null,
          gaplessPlayback: true),
      ),
    );
  }
}

// ── Widget image réseau avec timeout + fallback ───────────────────────────────
// Utilise le même cache LRU qu'ArtworkWidget
class NetImage extends StatefulWidget {
  final String url;
  final double width;
  final double height;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final bool circular;
  final Map<String, String>? headers;
  final Widget? placeholder;
  /// Mode hors ligne : ne lit que le cache partagé, aucune requête réseau.
  final bool cacheOnly;

  const NetImage({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.circular = false,
    this.headers,
    this.placeholder,
    this.cacheOnly = false,
  });

  @override
  State<NetImage> createState() => _NetImageState();
}

class _NetImageState extends State<NetImage> {
  Uint8List? _bytes;
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  @override
  void didUpdateWidget(NetImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      setState(() { _bytes = null; _loading = true; });
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.url.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    // Cache LRU partagé
    final cached = await _getCachedArtwork(widget.url);
    if (cached != null) {
      if (mounted) setState(() { _bytes = cached; _loading = false; });
      return;
    }
    if (widget.cacheOnly) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    // Déduplication in-flight : partage le même Future si la même URL est déjà en cours
    final future = _inFlight[widget.url] ?? _doFetch(widget.url);
    _inFlight[widget.url] = future;
    final result = await future;
    _inFlight.remove(widget.url);
    if (mounted) setState(() { _bytes = result; _loading = false; });
  }

  Future<Uint8List?> _doFetch(String url) async {
    try {
      final r = await http.get(
        Uri.parse(url),
        headers: widget.headers ?? {},
      ).timeout(const Duration(seconds: 8));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
        artCache.put(url, r.bodyBytes);
        return r.bodyBytes;
      }
    } catch (e) { LoggerService.warning('Silent error caught in artwork_widget.dart', e); }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (_loading) {
      child = Container(
        width: widget.width, height: widget.height,
        color: Sp.cardHi,
        child: Center(child: SizedBox(
          width: widget.width * 0.25, height: widget.width * 0.25,
          child: CircularProgressIndicator(
              strokeWidth: 1.5, color: Sp.white40))));
    } else if (_bytes == null) {
      child = widget.placeholder ?? Container(
        width: widget.width, height: widget.height,
        color: Sp.cardHi,
        child: Icon(Icons.music_note_rounded,
          size: widget.width * 0.4, color: Sp.white40));
    } else {
      child = Image.memory(_bytes!,
        width: widget.width, height: widget.height,
        fit: widget.fit,
        cacheWidth: (widget.width * 2).toInt(),
        cacheHeight: (widget.height * 2).toInt(),
        gaplessPlayback: true);
    }

    if (widget.circular) {
      return ClipOval(child: child);
    }
    if (widget.borderRadius != null) {
      return ClipRRect(borderRadius: widget.borderRadius!, child: child);
    }
    return child;
  }
}

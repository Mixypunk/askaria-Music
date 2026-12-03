part of '../api_service.dart';

extension ApiMusic on SwingApiService {
  // ── SONGS (POST /folder) ───────────────────────────────────────────────
  Future<List<Song>> getSongs({int start = 0, int limit = 500}) async {
    final response = await _authedPost(Uri.parse('$_baseUrl/folder'),
      body: json.encode({
        'folder': '/music/',
        'start': start,
        'limit': limit,
        'tracks_only': true,
        'sorttracksby': 'default',
        'tracksort_reverse': false,
        'foldersort_reverse': false,
        'sortfoldersby': 'lastmod',
      }),
    );
    if (response.statusCode != 200) {
      throw Exception('getSongs HTTP ${response.statusCode}');
    }
    // Décodage dans un isolate → pas de freeze UI même avec 500 titres
    return compute(_decodeSongs, response.body);
  }

  /// Récupère **toute** la bibliothèque en enchaînant les pages.
  ///
  /// Les endpoints plafonnent à `limit` (souvent 500) : sans pagination, une
  /// bibliothèque plus grande était silencieusement tronquée. La boucle
  /// s'arrête dès qu'une page est incomplète, qu'un hash est déjà connu
  /// (serveur ignorant `start`) ou après `maxPages` (garde-fou).
  Future<List<Song>> getAllSongs({int pageSize = 500, int maxPages = 40}) async {
    final all = <Song>[];
    final seen = <String>{};
    for (var page = 0; page < maxPages; page++) {
      final batch = await getSongs(start: all.length, limit: pageSize);
      var added = 0;
      for (final s in batch) {
        if (seen.add(s.hash)) {
          all.add(s);
          added++;
        }
      }
      if (batch.length < pageSize || added == 0) break;
    }
    return all;
  }

  // ── SEARCH ─────────────────────────────────────────────────────────────
  Future<List<Song>> searchSongs(String query) async {
    try {
      final uri = Uri.parse('$_baseUrl/search/').replace(
        queryParameters: {'q': query, 'limit': '-1', 'itemtype': 'tracks'},
      );
      final response = await _authedGet(uri, useCache: true);
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final tracks = data['tracks'] ?? data['results'] ?? (data is List ? data : []);
        return (tracks as List).map((e) => Song.fromJson(e)).toList();
      }
    } catch (e) { LoggerService.warning('Silent error caught in api_music.dart', e); }
    return [];
  }

  Future<Map<String, dynamic>> searchTop(String query) async {
    try {
      final uri = Uri.parse('$_baseUrl/search/top').replace(
        queryParameters: {'q': query, 'limit': '5'},
      );
      final response = await _authedGet(uri, useCache: true);
      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      }
    } catch (e) { LoggerService.warning('Silent error caught in api_music.dart', e); }
    return {};
  }

  // ── ALBUMS ─────────────────────────────────────────────────────────────
  Future<List<Album>> getAlbums({int start = 0, int limit = 500, bool forceRefresh = false}) async {
    final uri = Uri.parse('$_baseUrl/getall/albums').replace(
      queryParameters: {
        'start': '$start',
        'limit': '$limit',
        'sortby': 'created_date',
        'reverse': '1',
      },
    );
    var response = await _authedGet(uri, useCache: true, forceRefresh: forceRefresh);
    if (response.statusCode != 200) {
      throw Exception('getAlbums HTTP ${response.statusCode}');
    }
    var albums = await compute(_decodeAlbums, response.body);
    // Si le cache a retourné 0 album mais qu'on n'était pas en forceRefresh,
    // invalider le cache et tenter une requête directe réseau pour éviter le blocage offline
    if (albums.isEmpty && !forceRefresh) {
      await ApiCacheService.instance.deleteCachedResponse(uri.toString());
      try {
        response = await _authedGet(uri, useCache: false);
        if (response.statusCode == 200) {
          albums = await compute(_decodeAlbums, response.body);
          if (albums.isNotEmpty) {
            await ApiCacheService.instance.saveResponse(uri.toString(), response.body);
          }
        }
      } catch (_) {}
    }
    return albums;
  }

  /// Récupère tous les albums par pagination (même logique que [getAllSongs]).
  Future<List<Album>> getAllAlbums({int pageSize = 200, int maxPages = 40, bool forceRefresh = false}) async {
    final all = <Album>[];
    final seen = <String>{};
    for (var page = 0; page < maxPages; page++) {
      final batch = await getAlbums(
          start: all.length, limit: pageSize, forceRefresh: page == 0 && forceRefresh);
      var added = 0;
      for (final a in batch) {
        if (seen.add(a.hash)) {
          all.add(a);
          added++;
        }
      }
      if (batch.length < pageSize || added == 0) break;
    }
    return all;
  }

  // POST /album avec {albumhash: hash}
  Future<List<Song>> getAlbumTracks(String albumHash) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/album/$albumHash/tracks'));
    if (response.statusCode != 200) {
      throw Exception('Album tracks HTTP ${response.statusCode}');
    }
    final data = json.decode(response.body);
    final tracks = data is List ? data : (data['tracks'] ?? []);
    return (tracks as List).map((e) => Song.fromJson(e)).toList();
  }

  // ── ARTISTS ────────────────────────────────────────────────────────────
  Future<List<Artist>> getArtists({int start = 0, int limit = 500, bool forceRefresh = false}) async {
    final uri = Uri.parse('$_baseUrl/getall/artists').replace(
      queryParameters: {
        'start': '$start',
        'limit': '$limit',
        'sortby': 'name',
        'reverse': '0',
      },
    );
    var response = await _authedGet(uri, useCache: true, forceRefresh: forceRefresh);
    if (response.statusCode != 200) {
      throw Exception('getArtists HTTP ${response.statusCode}');
    }
    var artists = await compute(_decodeArtists, response.body);
    if (artists.isEmpty && !forceRefresh) {
      await ApiCacheService.instance.deleteCachedResponse(uri.toString());
      try {
        response = await _authedGet(uri, useCache: false);
        if (response.statusCode == 200) {
          artists = await compute(_decodeArtists, response.body);
          if (artists.isNotEmpty) {
            await ApiCacheService.instance.saveResponse(uri.toString(), response.body);
          }
        }
      } catch (_) {}
    }
    return artists;
  }

  /// Récupère tous les artistes par pagination (même logique que [getAllSongs]).
  Future<List<Artist>> getAllArtists({int pageSize = 500, int maxPages = 40, bool forceRefresh = false}) async {
    final all = <Artist>[];
    final seen = <String>{};
    for (var page = 0; page < maxPages; page++) {
      final batch = await getArtists(
          start: all.length, limit: pageSize, forceRefresh: page == 0 && forceRefresh);
      var added = 0;
      for (final a in batch) {
        if (seen.add(a.hash)) {
          all.add(a);
          added++;
        }
      }
      if (batch.length < pageSize || added == 0) break;
    }
    return all;
  }

  Future<List<Song>> getArtistTracks(String artistHash) async {
    final response = await _authedGet(Uri.parse('$_baseUrl/artist/$artistHash/tracks'));
    if (response.statusCode != 200) return [];
    final data = json.decode(response.body);
    final tracks = data is List ? data : (data['tracks'] ?? []);
    return (tracks as List).map((e) => Song.fromJson(e)).toList();
  }

  /// Cherche un artiste par nom — utile quand artistHash est vide
  Future<Artist?> searchArtistByName(String name) async {
    try {
      final data = await searchTop(name);
      final artists = data['artists'] ?? data['top_result']?['artists'] ?? [];
      if (artists is List && artists.isNotEmpty) {
        return Artist.fromJson(artists.first as Map<String, dynamic>);
      }
      // Fallback : chercher dans getArtists
      final all = await getArtists(limit: 500);
      final match = all.where((a) =>
        a.name.toLowerCase() == name.toLowerCase()).toList();
      if (match.isNotEmpty) return match.first;
    } catch (e) { LoggerService.warning('Silent error caught in api_music.dart', e); }
    return null;
  }

  Future<List<Album>> getArtistAlbums(String artistHash) async {
    try {
      final response = await _authedGet(
          Uri.parse('$_baseUrl/artist/$artistHash/albums'));
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      final items = data is List ? data : (data['albums'] ?? data['items'] ?? []);
      return (items as List).map((e) => Album.fromJson(e)).toList();
    } catch (_) { return []; }
  }

}

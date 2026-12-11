import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/song.dart';
import '../models/album.dart';

import 'logger_service.dart';
import 'resilient_http_client.dart';
import 'api_cache_service.dart';
import 'server_status.dart';
import 'widget_service.dart';
import 'network_quality_service.dart';
import 'avatar_store.dart';
import 'color_service.dart';
import '../widgets/artwork_widget.dart' show artCache, offlineArtCache;

part 'api/api_music.dart';
part 'api/api_playlists.dart';
part 'api/api_media.dart';
part 'api/api_stats.dart';
part 'api/api_profile.dart';
part 'api/api_radio.dart';
part 'api/api_offline.dart';
part 'api/api_recovery.dart';


// ── Fonctions top-level pour compute() ────────────────────────────────────────
// Doivent être top-level (pas des méthodes) pour être envoyées dans un isolate.

List<Album> _decodeAlbums(String body) {
  try {
    final decoded = json.decode(body);
    if (decoded is Map<String, dynamic>) {
      final items = decoded['items'] ?? decoded['albums'] ?? [];
      if (items is List) {
        return items
            .whereType<Map<String, dynamic>>()
            .map((e) => Album.fromJson(e))
            .toList();
      }
    }
  } catch (e) {
    debugPrint('_decodeAlbums parse error: $e');
  }
  return [];
}

List<Artist> _decodeArtists(String body) {
  try {
    final decoded = json.decode(body);
    if (decoded is Map<String, dynamic>) {
      final items = decoded['items'] ?? decoded['artists'] ?? [];
      if (items is List) {
        return items
            .whereType<Map<String, dynamic>>()
            .map((e) => Artist.fromJson(e))
            .toList();
      }
    }
  } catch (e) {
    debugPrint('_decodeArtists parse error: $e');
  }
  return [];
}

List<Song> _decodeSongs(String body) {
  try {
    final decoded = json.decode(body);
    if (decoded is Map<String, dynamic>) {
      final tracks = decoded['tracks'] ?? decoded['items'] ?? [];
      if (tracks is List) {
        return tracks
            .whereType<Map<String, dynamic>>()
            .map((e) => Song.fromJson(e))
            .toList();
      }
    }
  } catch (e) {
    debugPrint('_decodeSongs parse error: $e');
  }
  return [];
}



class SwingApiService {
  static final SwingApiService _instance = SwingApiService._internal();
  factory SwingApiService() => _instance;
  SwingApiService._internal();

  final _client = ResilientHttpClient();


  String _baseUrl = 'https://askaria-music.duckdns.org';
  final _secure = const FlutterSecureStorage();
  String? _accessToken;
  String? _refreshToken;
  String? _streamToken;
  DateTime? _streamTokenExpiry;
  bool _canDownload = false;

  /// Incrémenté quand le serveur rejette définitivement la session (refresh
  /// impossible). `main.dart` écoute et renvoie vers l'écran de connexion.
  static final ValueNotifier<int> sessionExpired = ValueNotifier<int>(0);

  Future<bool>? _refreshInFlight;
  Future<String>? _streamTokenInFlight;
  bool _sessionExpiryNotified = false;

  /// Hashes dont le téléchargement hors ligne doit être interrompu.
  final Set<String> _cancelledDownloads = {};

  /// Dernière erreur rencontrée par [downloadTrack] (affichée par l'UI).
  String? lastDownloadError;

  /// Cache du chemin du répertoire hors-ligne (initialisé au démarrage)
  String? offlineDirPath;

  String get baseUrl => _baseUrl;
  bool get isLoggedIn => _accessToken != null;
  bool get canDownload => _canDownload;

  // Headers avec Bearer token (format utilisé par l'app officielle)
  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
  };

  /// Retourne un token court (15min) dédié au streaming audio.
  /// Évite d'exposer l'access token principal dans les URLs.
  ///
  /// Un seul appel réseau est effectué même si plusieurs titres demandent le
  /// token en parallèle (sinon une file de 500 titres lançait 500 requêtes).
  Future<String> _getStreamToken() {
    final existing = _streamTokenInFlight;
    if (existing != null) return existing;
    final future = _fetchStreamToken();
    _streamTokenInFlight = future;
    return future.whenComplete(() { _streamTokenInFlight = null; });
  }

  Future<String> _fetchStreamToken() async {
    final now = DateTime.now();
    // Réutiliser si encore valide (marge de 2 minutes)
    if (_streamToken != null &&
        _streamTokenExpiry != null &&
        _streamTokenExpiry!.isAfter(now.add(const Duration(minutes: 2)))) {
      return _streamToken!;
    }
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/auth/stream-token'));
      if (r.statusCode == 200) {
        final data = json.decode(r.body);
        _streamToken = data['stream_token'] as String?;
        _streamTokenExpiry = now.add(const Duration(minutes: 13));
        if (_streamToken != null) return _streamToken!;
      }
    } catch (e) { LoggerService.warning('Silent error caught in api_service.dart', e); }
    // Pas de repli sur l'access token : il ne doit JAMAIS apparaître dans une
    // URL (logs serveur, liens partagés, crash reports). Les requêtes de
    // lecture restent authentifiées par l'en-tête Authorization.
    LoggerService.warning('Stream token indisponible — URL générée sans token');
    return '';
  }

  // ── SETTINGS ───────────────────────────────────────────────────────────
  Future<void> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    _baseUrl = prefs.getString('server_url') ?? 'https://askaria-music.duckdns.org';
    if (_baseUrl.endsWith('/')) _baseUrl = _baseUrl.substring(0, _baseUrl.length - 1);
    
    try {
      final dir = await getApplicationDocumentsDirectory();
      offlineDirPath = '${dir.path}/offline';
    } catch (e) { LoggerService.warning('Silent error caught in api_service.dart', e); }

    // Tokens chiffrés dans SecureStorage
    _accessToken  = await _secure.read(key: 'access_token');
    _refreshToken = await _secure.read(key: 'refresh_token');
    // Migration : lire l'ancien token non chiffré si présent
    if (_accessToken == null) {
      _accessToken = prefs.getString('access_token');
      if (_accessToken != null) {
        await _secure.write(key: 'access_token', value: _accessToken!);
        await prefs.remove('access_token');
      }
    }
  }

  /// Valide et persiste l'URL du serveur. Retourne `false` si elle est
  /// invalide (schéma/hôte), pour ne jamais enregistrer un QR piégé.
  Future<bool> saveUrl(String url) async {
    final normalized = url.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    _baseUrl = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', _baseUrl);
    return true;
  }

  Future<void> _storeTokens(String access, String? refresh) async {
    _accessToken = access;
    _refreshToken = refresh;
    // Stockage chiffré via Keystore Android
    await _secure.write(key: 'access_token',  value: access);
    if (refresh != null) {
      await _secure.write(key: 'refresh_token', value: refresh);
    }
  }

  // ── AUTH ───────────────────────────────────────────────────────────────
  Future<bool> login(String username, String password) async {
    try {
      final response = await _client.post(
        Uri.parse('$_baseUrl/auth/login'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({'username': username, 'password': password}),
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        // L'app officielle utilise "accesstoken" (sans underscore)
        final token = data['accesstoken'] ?? data['access_token'] ?? data['token'];
        if (token != null) {
          if (data['user'] != null && data['user']['can_download'] != null) {
            _canDownload = data['user']['can_download'];
          }
          await _storeTokens(token.toString(), 
            (data['refreshtoken'] ?? data['refresh_token'])?.toString());
          _sessionExpiryNotified = false;
          return true;
        }
      }
      return false;
    } on TimeoutException {
      debugPrint('Login timeout — serveur inaccessible');
      return false;
    } catch (e) {
      debugPrint('Login error: $e');
      return false;
    }
  }

  // QR Code: GET /auth/pair?code={code}
  Future<bool> pairWithCode(String serverUrl, String code) async {
    final normalized = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(normalized);
    if (parsed == null ||
        parsed.host.isEmpty ||
        (parsed.scheme != 'http' && parsed.scheme != 'https')) {
      return false;
    }
    try {
      final uri = Uri.parse('$normalized/auth/pair').replace(
        queryParameters: {'code': code},
      );
      final response = await _client.get(uri).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final token = data['accesstoken'] ?? data['access_token'] ?? data['token'];
        if (token != null) {
          if (data['user'] != null && data['user']['can_download'] != null) {
            _canDownload = data['user']['can_download'];
          }
          await _storeTokens(token.toString(),
            (data['refreshtoken'] ?? data['refresh_token'])?.toString());
          // Persister l'URL seulement après un appairage réussi : un QR
          // invalide ne doit pas bloquer l'app sur un mauvais serveur.
          await saveUrl(normalized);
          return true;
        }
      }
    } catch (e) { LoggerService.warning('Silent error caught in api_service.dart', e); }
    return false;
  }

  /// [Mobile → TV] Valide un code TV à 6 chiffres depuis le mobile connecté.
  /// Retourne le message de confirmation du serveur.
  /// Lance une Exception avec message lisible en cas d'erreur.
  Future<String> confirmTvPair(String code) async {
    final cleanCode = code.trim().replaceAll(' ', '');
    if (cleanCode.length != 6 || int.tryParse(cleanCode) == null) {
      throw Exception('Le code doit contenir exactement 6 chiffres.');
    }
    final r = await _client.post(
      Uri.parse('$_baseUrl/auth/tv/confirm'),
      headers: _headers,
      body: json.encode({'code': cleanCode}),
    ).timeout(const Duration(seconds: 10));

    if (r.statusCode == 200) {
      final data = json.decode(r.body) as Map<String, dynamic>;
      return data['message']?.toString() ?? 'TV connectée ✓';
    } else if (r.statusCode == 404) {
      throw Exception('Code introuvable. Vérifiez le code affiché sur la TV.');
    } else if (r.statusCode == 410) {
      throw Exception('Code expiré. La TV doit en générer un nouveau.');
    } else if (r.statusCode == 409) {
      throw Exception('Ce code a déjà été utilisé.');
    } else {
      String detail = 'Erreur serveur (HTTP ${r.statusCode}).';
      try {
        final err = json.decode(r.body);
        if (err['detail'] != null) detail = err['detail'].toString();
      } catch (e) { LoggerService.warning('Silent error caught in api_service.dart', e); }
      throw Exception(detail);
    }
  }


  Future<void> logout() async {
    // 1. Tenter d'invalider la session côté serveur
    try {
      if (_accessToken != null) {
        await _client.post(
          Uri.parse('$_baseUrl/auth/logout'),
          headers: _headers,
        ).timeout(const Duration(seconds: 4));
      }
    } catch (_) {}

    // 2. Nettoyer les tokens en mémoire
    _accessToken = null;
    _refreshToken = null;
    _streamToken = null;
    _streamTokenExpiry = null;
    _canDownload = false;
    _sessionExpiryNotified = false;

    // 3. Purger le stockage sécurisé
    try {
      await _secure.deleteAll();
    } catch (e) {
      LoggerService.warning('Erreur lors du nettoyage de SecureStorage', e);
    }

    // 4. Nettoyer SharedPreferences + profil chiffré
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('access_token');
    await prefs.remove('refresh_token');
    await prefs.remove('cached_profile');
    await prefs.remove('cached_profile_at');
    try {
      await _secure.delete(key: 'cached_profile');
      await _secure.delete(key: 'cached_profile_at');
    } catch (_) {}

    // 5. Purger le cache des requêtes JSON
    await ApiCacheService.instance.clearCache();

    // 5 bis. Purger les caches visuels : avatars, couleurs, pochettes.
    // Sinon les données du compte précédent restent visibles sur un appareil
    // partagé (et ColorService fuit de la mémoire).
    try {
      await AvatarStore.instance.clearAll();
    } catch (_) {}
    ColorService.clearCache();
    artCache.clear();
    offlineArtCache.clear();

    // 6. Réinitialiser le widget Android natif
    await WidgetService.instance.clear();
  }

  // ── Refresh token automatique ────────────────────────────────────────
  /// Un seul refresh à la fois : plusieurs requêtes qui reçoivent 401 en
  /// parallèle ne doivent pas déclencher plusieurs rotations de token.
  Future<bool> _refreshAccessToken() {
    final existing = _refreshInFlight;
    if (existing != null) return existing;
    final future = _doRefreshAccessToken();
    _refreshInFlight = future;
    return future.whenComplete(() { _refreshInFlight = null; });
  }

  Future<bool> _doRefreshAccessToken() async {
    if (_refreshToken == null) return false;
    try {
      final r = await _client.post(
        Uri.parse('$_baseUrl/auth/refresh'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({'token': _refreshToken}),
      ).timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        final data = json.decode(r.body);
        final token = data['accesstoken'] ?? data['access_token'] ?? data['token'];
        if (token != null) {
          // Le serveur peut renvoyer un nouveau refresh token (rotation) :
          // réutiliser l'ancien casserait la session à terme.
          final newRefresh =
              (data['refreshtoken'] ?? data['refresh_token'])?.toString();
          await _storeTokens(token.toString(), newRefresh ?? _refreshToken);
          return true;
        }
      }
    } catch (e) { LoggerService.warning('Silent error caught in api_service.dart', e); }
    return false;
  }

  /// La session est définitivement invalide (refresh impossible) : purge les
  /// tokens et prévient l'UI pour revenir au login.
  void _notifySessionExpired() {
    if (_sessionExpiryNotified || _accessToken == null) return;
    _sessionExpiryNotified = true;
    _accessToken = null;
    _refreshToken = null;
    _streamToken = null;
    _streamTokenExpiry = null;
    sessionExpired.value++;
  }

  // Requête GET avec retry automatique si 401 et Cache-First optionnel
  Future<http.Response> _authedGet(
    Uri uri, {
    bool useCache = false,
    bool forceRefresh = false,
    Duration cacheMaxAge = const Duration(hours: 4),
  }) async {
    final urlStr = uri.toString();

    // 1. Stratégie Cache-First (sauf si forceRefresh)
    if (useCache && !forceRefresh) {
      final cachedBody = await ApiCacheService.instance.getCachedResponse(urlStr, maxAge: cacheMaxAge);
      if (cachedBody != null) {
        // Stale-While-Revalidate : on lance la requête réseau en fond pour MAJ le cache
        _fetchAndCacheInBackground(uri, urlStr);
        // On retourne immédiatement le cache à l'UI.
        // `http.Response(String,…)` sans header encode en latin-1 par défaut,
        // ce qui lève une ArgumentError dès qu'un titre contient un caractère
        // > U+00FF (cyrillique, CJK, emoji…). On encode donc explicitement en
        // UTF-8 en déclarant le Content-Type JSON.
        return http.Response.bytes(
          utf8.encode(cachedBody),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
    }

    // 2. Fetch Réseau classique avec gestion 401
    return await _fetchWith401Retry(uri, urlStr, useCache);
  }

  /// Vérifie rapidement si le serveur Askaria répond sur le réseau.
  /// Délégué à [ServerStatus] : l'état est partagé par toute l'application.
  Future<bool> isServerReachable() => ServerStatus.instance.check();

  Future<void> _fetchAndCacheInBackground(Uri uri, String urlStr) async {
    try {
      await _fetchWith401Retry(uri, urlStr, true);
    } catch (_) {
      // Ignoré en fond (le cache est déjà affiché)
    }
  }

  Future<http.Response> _fetchWith401Retry(Uri uri, String urlStr, bool saveToCache) async {
    http.Response r;
    try {
      r = await _client.get(uri, headers: _headers).timeout(const Duration(seconds: 10));
    } catch (_) {
      // Panne réseau / serveur injoignable : l'UI passe en mode hors ligne.
      ServerStatus.instance.markOffline();
      rethrow;
    }
    // Le serveur a répondu : il est joignable (même en cas d'erreur HTTP).
    ServerStatus.instance.markOnline();
    if (r.statusCode == 401) {
      final refreshed = await _refreshAccessToken();
      if (refreshed) {
        r = await _client.get(uri, headers: _headers).timeout(const Duration(seconds: 10));
      }
      if (r.statusCode == 401) _notifySessionExpired();
    }
    // Sauvegarder dans le cache si succès et demandé
    if (r.statusCode == 200 && saveToCache) {
      await ApiCacheService.instance.saveResponse(urlStr, r.body);
    }
    return r;
  }

  // Requête POST avec retry automatique si 401
  Future<http.Response> _authedPost(Uri uri, {Object? body}) async {
    var r = await _client.post(uri, headers: _headers, body: body)
        .timeout(const Duration(seconds: 10));
    if (r.statusCode == 401) {
      final refreshed = await _refreshAccessToken();
      if (refreshed) {
        r = await _client.post(uri, headers: _headers, body: body)
            .timeout(const Duration(seconds: 10));
      }
      if (r.statusCode == 401) _notifySessionExpired();
    }
    return r;
  }

  Future<bool> checkAuth() async {
    // Pas de token du tout → login obligatoire
    if (_accessToken == null) return false;
    try {
      final response = await _authedGet(Uri.parse('$_baseUrl/auth/user'))
          .timeout(const Duration(seconds: 6));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        _canDownload = data['can_download'] ?? false;
        return true;
      }
      if (response.statusCode == 401) {
        // Token potentiellement expiré → tenter un refresh avant de déconnecter
        final refreshed = await _refreshAccessToken();
        if (refreshed) return true;
        return false; // Vraiment invalide
      }
      // 5xx, 502, 503, 504, etc. → serveur indisponible mais token présent → mode offline
      debugPrint('checkAuth server error ${response.statusCode} — mode offline');
      return true;
    } on TimeoutException catch (_) {
      // Timeout = serveur inaccessible mais token présent → mode offline
      debugPrint('checkAuth timeout — mode offline');
      return true;
    } catch (_) {
      // Toute autre erreur réseau (SocketException, etc.) → mode offline si token présent
      debugPrint('checkAuth network error — mode offline');
      return true;
    }
  }

  // Récupère les utilisateurs disponibles sur le serveur (avant login)
  Future<List<String>> getUsers(String serverUrl) async {
    try {
      final url = serverUrl.endsWith('/') ? serverUrl.substring(0, serverUrl.length - 1) : serverUrl;
      final response = await _client.get(
        Uri.parse('$url/auth/users'),
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final users = data['users'] ?? data['items'] ?? (data is List ? data : []);
        return (users as List).map((u) => (u['username'] ?? u['name'] ?? '').toString()).toList();
      }
    } catch (e) { LoggerService.warning('Silent error caught in api_service.dart', e); }
    return [];
  }

}

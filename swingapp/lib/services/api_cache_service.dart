import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'logger_service.dart';

class ApiCacheService {
  static final ApiCacheService instance = ApiCacheService._();
  ApiCacheService._();

  /// Taille maximale du cache JSON sur disque (50 Mo).
  static const int _maxBytes = 50 * 1024 * 1024;

  /// Durée de conservation maximale d'une réponse.
  static const Duration _maxAge = Duration(days: 14);

  Directory? _cacheDir;
  bool _initDone = false;
  bool _trimming = false;
  DateTime _lastTrim = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _init() async {
    if (_initDone) return;
    try {
      final temp = await getTemporaryDirectory();
      _cacheDir = Directory('${temp.path}/json_cache');
      if (!await _cacheDir!.exists()) {
        await _cacheDir!.create(recursive: true);
      }
      _initDone = true;
      unawaited(_maybeEnforceLimits());
    } catch (e) {
      LoggerService.warning('Impossible d\'initialiser le cache JSON', e);
    }
  }

  String _hash(String url) {
    final bytes = utf8.encode(url);
    return md5.convert(bytes).toString();
  }

  /// Récupère la réponse mise en cache pour une URL donnée.
  /// Si maxAge est fourni et que le fichier est plus vieux, retourne null (cache expiré).
  /// Valide l'intégrité du JSON : si le fichier est corrompu ou vide, il est supprimé.
  Future<String?> getCachedResponse(String url, {Duration? maxAge}) async {
    await _init();
    if (_cacheDir == null) return null;

    final file = File('${_cacheDir!.path}/${_hash(url)}.json');
    if (await file.exists()) {
      try {
        if (maxAge != null) {
          final stat = await file.stat();
          if (DateTime.now().difference(stat.modified) > maxAge) {
            return null; // Expiré
          }
        }
        final content = await file.readAsString();
        final trimmed = content.trim();
        if (trimmed.isEmpty || (!trimmed.startsWith('{') && !trimmed.startsWith('['))) {
          // Contenu invalide, supprimer le cache empoisonné
          await deleteCachedResponse(url);
          return null;
        }

        // Vérification syntaxique rapide pour éviter d'empoisonner l'UI
        try {
          final decoded = json.decode(trimmed);
          if (decoded is Map && (decoded.containsKey('detail') || decoded.containsKey('error'))) {
            // C'était une erreur serveur enregistrée par mégarde
            await deleteCachedResponse(url);
            return null;
          }
        } catch (_) {
          await deleteCachedResponse(url);
          return null;
        }

        return content;
      } catch (e) {
        LoggerService.warning('Erreur lecture cache JSON: $url', e);
        await deleteCachedResponse(url);
      }
    }
    return null;
  }

  /// Sauvegarde la réponse JSON dans le cache de manière atomique.
  /// Ne sauvegarde que si le corps est un JSON valide et ne contient pas d'erreur.
  Future<void> saveResponse(String url, String body) async {
    await _init();
    if (_cacheDir == null) return;

    final trimmed = body.trim();
    if (trimmed.isEmpty || (!trimmed.startsWith('{') && !trimmed.startsWith('['))) {
      return; // Ne pas cacher des réponses non-JSON ou vides
    }

    // Vérifier que c'est du JSON valide et pas une réponse d'erreur
    try {
      final decoded = json.decode(trimmed);
      if (decoded is Map && (decoded.containsKey('detail') || decoded.containsKey('error'))) {
        return; // Ne pas cacher les erreurs API
      }
    } catch (_) {
      return; // JSON malformé, ne pas cacher
    }

    final targetPath = '${_cacheDir!.path}/${_hash(url)}.json';
    final tempPath = '$targetPath.tmp';
    try {
      final tempFile = File(tempPath);
      await tempFile.writeAsString(body, flush: true);
      await tempFile.rename(targetPath);
      unawaited(_maybeEnforceLimits());
    } catch (e) {
      LoggerService.warning('Erreur écriture cache JSON: $url', e);
      // Nettoyer le fichier temporaire en cas d'erreur
      try {
        final tmp = File(tempPath);
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  /// Supprime le fichier de cache associé à une URL spécifique.
  Future<void> deleteCachedResponse(String url) async {
    await _init();
    if (_cacheDir == null) return;

    try {
      final file = File('${_cacheDir!.path}/${_hash(url)}.json');
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// Applique les limites au plus une fois toutes les 30 secondes.
  Future<void> _maybeEnforceLimits() async {
    if (_trimming) return;
    final now = DateTime.now();
    if (now.difference(_lastTrim) < const Duration(seconds: 30)) return;
    _lastTrim = now;
    _trimming = true;
    try {
      await _enforceLimits();
    } catch (e) {
      LoggerService.warning('Nettoyage cache JSON ignoré', e);
    } finally {
      _trimming = false;
    }
  }

  /// Supprime les réponses expirées puis les plus anciennes jusqu'à repasser
  /// sous [_maxBytes]. Sans cela, le cache JSON grossissait indéfiniment.
  Future<void> _enforceLimits() async {
    final dir = _cacheDir;
    if (dir == null || !await dir.exists()) return;

    final entries = <MapEntry<File, FileStat>>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      try {
        final stat = await entity.stat();
        if (name.endsWith('.tmp')) {
          // Écriture interrompue : nettoyer après 10 minutes.
          if (DateTime.now().difference(stat.modified) >
              const Duration(minutes: 10)) {
            await entity.delete();
          }
          continue;
        }
        if (!name.endsWith('.json')) continue;
        if (DateTime.now().difference(stat.modified) > _maxAge) {
          await entity.delete();
          continue;
        }
        entries.add(MapEntry(entity, stat));
      } catch (_) {}
    }

    int total = entries.fold(0, (sum, e) => sum + e.value.size);
    if (total <= _maxBytes) return;

    entries.sort((a, b) => a.value.modified.compareTo(b.value.modified));
    for (final entry in entries) {
      if (total <= _maxBytes) break;
      try {
        await entry.key.delete();
        total -= entry.value.size;
      } catch (_) {}
    }
  }

  /// Vide l'intégralité du cache JSON.
  Future<void> clearCache() async {
    await _init();
    if (_cacheDir != null && await _cacheDir!.exists()) {
      try {
        await _cacheDir!.delete(recursive: true);
        await _cacheDir!.create(recursive: true);
      } catch (_) {}
    }
  }
}

part of '../api_service.dart';

/// Récupération de compte : mot de passe et/ou nom d'utilisateur oubliés.
///
/// Flux :
///   1. `POST /auth/recover`        → email contenant le nom d'utilisateur
///                                     + un code à 6 chiffres ;
///   2. `POST /auth/reset-password` → code + nouveau mot de passe.
///
/// La réponse de l'étape 1 est volontairement générique (pas d'énumération
/// des comptes). Le code expire après 15 minutes et est à usage unique.
extension ApiRecovery on SwingApiService {
  Map<String, dynamic> _recoveryJson(http.Response r) {
    try {
      final decoded = json.decode(r.body);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (e) {
      LoggerService.warning('Silent error caught in api_recovery.dart', e);
    }
    return {};
  }

  /// Indique si le serveur a configuré l'envoi d'emails.
  /// Retourne `null` si le serveur est injoignable (état inconnu).
  Future<bool?> isAccountRecoveryEnabled() async {
    try {
      final r = await _client
          .get(Uri.parse('$_baseUrl/auth/recover/status'))
          .timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        return _recoveryJson(r)['enabled'] == true;
      }
    } catch (e) {
      LoggerService.warning('Silent error caught in api_recovery.dart', e);
    }
    return null;
  }

  /// Demande l'envoi du nom d'utilisateur + code de réinitialisation.
  ///
  /// Retourne le message générique du serveur. Lève une [Exception] avec un
  /// message lisible en cas d'erreur (email invalide, trop de demandes, etc.).
  Future<String> requestAccountRecovery(String email) async {
    final r = await _client.post(
      Uri.parse('$_baseUrl/auth/recover'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({'email': email.trim()}),
    ).timeout(const Duration(seconds: 20));

    final data = _recoveryJson(r);
    if (r.statusCode == 200) {
      return data['message']?.toString() ??
          'Si un compte est associé à cette adresse, un email vient d\'être envoyé.';
    }
    if (r.statusCode == 503) {
      throw Exception(data['detail']?.toString() ??
          'La récupération par email n\'est pas configurée sur ce serveur.');
    }
    if (r.statusCode == 429) {
      throw Exception(data['detail']?.toString() ??
          'Trop de demandes. Réessaie dans quelques minutes.');
    }
    throw Exception(data['detail']?.toString() ??
        'Impossible d\'envoyer la demande (HTTP ${r.statusCode}).');
  }

  /// Vérifie le code reçu par email et définit le nouveau mot de passe.
  ///
  /// En cas de succès, les nouveaux jetons sont enregistrés : l'utilisateur
  /// est directement connecté.
  Future<bool> resetPasswordWithCode({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    final r = await _client.post(
      Uri.parse('$_baseUrl/auth/reset-password'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({
        'email': email.trim(),
        'code': code.trim().replaceAll(' ', ''),
        'new_password': newPassword,
      }),
    ).timeout(const Duration(seconds: 25));

    final data = _recoveryJson(r);
    if (r.statusCode == 200) {
      final token =
          data['accesstoken'] ?? data['access_token'] ?? data['token'];
      if (token == null) {
        throw Exception('Réponse du serveur invalide.');
      }
      if (data['user'] is Map) {
        final u = data['user'] as Map;
        if (u['can_download'] != null) {
          _canDownload = u['can_download'] == true;
        }
      }
      await _storeTokens(
        token.toString(),
        (data['refreshtoken'] ?? data['refresh_token'])?.toString(),
      );
      return true;
    }
    if (r.statusCode == 429) {
      throw Exception(data['detail']?.toString() ??
          'Trop de tentatives. Réessaie dans quelques minutes.');
    }
    throw Exception(data['detail']?.toString() ??
        'Code invalide ou expiré. Demande un nouveau code.');
  }
}

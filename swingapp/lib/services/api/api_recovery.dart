part of '../api_service.dart';

/// Paramètres de récupération exposés par `GET /auth/recover/status`.
///
/// L'interface mobile s'appuie dessus pour rester alignée sur la
/// configuration réelle du serveur (longueur minimale du mot de passe,
/// durée de vie du code, délai avant de pouvoir redemander un email).
class AccountRecoveryStatus {
  final bool enabled;
  final int codeTtlMinutes;
  final int minPasswordLength;
  final int requestCooldownSeconds;

  const AccountRecoveryStatus({
    required this.enabled,
    required this.codeTtlMinutes,
    required this.minPasswordLength,
    required this.requestCooldownSeconds,
  });

  factory AccountRecoveryStatus.fromJson(Map<String, dynamic> json) {
    return AccountRecoveryStatus(
      enabled: json['enabled'] == true,
      codeTtlMinutes: _recoveryAsInt(json['code_ttl_minutes'], 15),
      minPasswordLength: _recoveryAsInt(json['min_password_length'], 8),
      requestCooldownSeconds:
          _recoveryAsInt(json['request_cooldown_seconds'], 60),
    );
  }
}

int _recoveryAsInt(dynamic value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse('${value ?? ''}') ?? fallback;
}

/// Récupération de compte : mot de passe et/ou nom d'utilisateur oubliés.
///
/// Flux :
///   1. `POST /auth/recover`        → email contenant le nom d'utilisateur
///                                     + un code à 6 chiffres ;
///   2. `POST /auth/reset-password` → code + nouveau mot de passe.
///
/// La réponse de l'étape 1 est volontairement générique (pas d'énumération
/// des comptes). Le code est à usage unique et sa durée de vie vient de
/// `GET /auth/recover/status`.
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

  /// Récupère la configuration de récupération du serveur.
  /// Retourne `null` si le serveur est injoignable (état inconnu).
  Future<AccountRecoveryStatus?> fetchAccountRecoveryStatus() async {
    try {
      final r = await _client
          .get(Uri.parse('$_baseUrl/auth/recover/status'))
          .timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        return AccountRecoveryStatus.fromJson(_recoveryJson(r));
      }
    } catch (e) {
      LoggerService.warning('Silent error caught in api_recovery.dart', e);
    }
    return null;
  }

  /// Indique si le serveur a configuré l'envoi d'emails.
  /// Retourne `null` si le serveur est injoignable (état inconnu).
  Future<bool?> isAccountRecoveryEnabled() async {
    final status = await fetchAccountRecoveryStatus();
    return status?.enabled;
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
      _onNewSession();
      unawaited(_getStreamToken());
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

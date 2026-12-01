import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../main.dart';
import '../services/api_service.dart';
import '../services/server_status.dart';

/// Récupération de compte : mot de passe et/ou nom d'utilisateur oubliés.
///
/// Étape 1 : l'utilisateur saisit l'email de son compte. Le serveur envoie
///           (si le compte existe) le nom d'utilisateur + un code à 6 chiffres.
/// Étape 2 : code + nouveau mot de passe. En cas de succès, l'utilisateur est
///           directement connecté et toutes ses anciennes sessions sont révoquées.
class AccountRecoveryScreen extends StatefulWidget {
  const AccountRecoveryScreen({super.key});

  @override
  State<AccountRecoveryScreen> createState() => _AccountRecoveryScreenState();
}

class _AccountRecoveryScreenState extends State<AccountRecoveryScreen> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _pwd = TextEditingController();
  final _pwd2 = TextEditingController();

  int _step = 0;
  bool _loading = false;
  bool _obscure = true;
  bool? _serverEnabled;
  String? _error;
  String? _info;

  // Paramètres lus depuis GET /auth/recover/status (valeurs par défaut si le
  // serveur est injoignable ou trop ancien).
  int _minPasswordLength = 8;
  int _codeTtlMinutes = 15;
  int _cooldownSeconds = 60;

  // Compte à rebours avant de pouvoir redemander un code.
  Timer? _resendTimer;
  int _resendIn = 0;

  @override
  void initState() {
    super.initState();
    _checkServer();
  }

  @override
  void dispose() {
    _resendTimer?.cancel();
    _email.dispose();
    _code.dispose();
    _pwd.dispose();
    _pwd2.dispose();
    super.dispose();
  }

  Future<void> _checkServer() async {
    final status = await SwingApiService().fetchAccountRecoveryStatus();
    if (!mounted) return;
    setState(() {
      _serverEnabled = status?.enabled;
      if (status != null) {
        _minPasswordLength = status.minPasswordLength;
        _codeTtlMinutes = status.codeTtlMinutes;
        _cooldownSeconds = status.requestCooldownSeconds;
      }
    });
  }

  void _startCooldown() {
    _resendTimer?.cancel();
    if (_cooldownSeconds <= 0) {
      setState(() => _resendIn = 0);
      return;
    }
    setState(() => _resendIn = _cooldownSeconds);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _resendIn = _resendIn > 0 ? _resendIn - 1 : 0;
      });
      if (_resendIn <= 0) timer.cancel();
    });
  }

  void _cancelCooldown() {
    _resendTimer?.cancel();
    _resendIn = 0;
  }

  bool _validEmail(String value) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value);

  String _cleanError(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ')
        ? text.substring('Exception: '.length)
        : text;
  }

  Future<void> _sendCode() async {
    FocusScope.of(context).unfocus();
    final email = _email.text.trim();

    if (!_validEmail(email)) {
      setState(() => _error = 'Adresse email invalide.');
      return;
    }
    if (ServerStatus.instance.isOffline) {
      setState(() => _error = 'Connexion requise : vérifie ton réseau.');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _info = null;
    });

    try {
      final message = await SwingApiService().requestAccountRecovery(email);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _step = 1;
        _info = message;
      });
      _startCooldown();
    } catch (e) {
      if (!mounted) return;
      final text = _cleanError(e);
      setState(() {
        _loading = false;
        _error = text;
      });
      // Le serveur applique un délai entre deux demandes : on évite de
      // laisser l'utilisateur relancer immédiatement dans le vide.
      if (text.toLowerCase().contains('trop de demandes')) {
        _startCooldown();
      }
    }
  }

  Future<void> _resetPassword() async {
    FocusScope.of(context).unfocus();
    final code = _code.text.trim().replaceAll(' ', '');

    if (code.length != 6 || int.tryParse(code) == null) {
      setState(() => _error = 'Le code doit contenir exactement 6 chiffres.');
      return;
    }
    if (_pwd.text.length < _minPasswordLength) {
      setState(() => _error =
          'Le nouveau mot de passe doit contenir au moins '
          '$_minPasswordLength caractères.');
      return;
    }
    if (_pwd.text != _pwd2.text) {
      setState(() => _error = 'Les deux mots de passe ne correspondent pas.');
      return;
    }
    if (ServerStatus.instance.isOffline) {
      setState(() => _error = 'Connexion requise : vérifie ton réseau.');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      await SwingApiService().resetPasswordWithCode(
        email: _email.text.trim(),
        code: code,
        newPassword: _pwd.text,
      );
      if (!mounted) return;
      // Les jetons sont déjà enregistrés : on entre directement dans l'app.
      Navigator.of(context).pushNamedAndRemoveUntil('/root', (_) => false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _cleanError(e);
      });
    }
  }

  void _restart() {
    _cancelCooldown();
    setState(() {
      _step = 0;
      _code.clear();
      _pwd.clear();
      _pwd2.clear();
      _error = null;
      _info = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: dark
                ? [const Color(0xFF0D0D0D), const Color(0xFF0F0A1E),
                   const Color(0xFF0D0D0D)]
                : [const Color(0xFFF5F5F5), const Color(0xFFEDE7F6),
                   const Color(0xFFF5F5F5)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0, 0.4, 1],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 16, 0),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(Icons.arrow_back_rounded, color: Sp.white),
                      onPressed: () => Navigator.of(context).pop(),
                      tooltip: 'Retour',
                    ),
                    Expanded(
                      child: Text(
                        'Récupération de compte',
                        style: TextStyle(
                          color: Sp.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Header(step: _step),
                      const SizedBox(height: 24),
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Sp.card,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: Sp.white12),
                        ),
                        child: _step == 0 ? _buildEmailStep() : _buildCodeStep(),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 14),
                        _MessageBox.error(_error!),
                      ],
                      if (_info != null && _step == 1) ...[
                        const SizedBox(height: 14),
                        _MessageBox.info(_info!),
                      ],
                      if (_serverEnabled == false) ...[
                        const SizedBox(height: 14),
                        _MessageBox.warning(
                          'La récupération par email n\'est pas configurée sur '
                          'ce serveur. Contacte l\'administrateur pour '
                          'réinitialiser ton mot de passe.',
                        ),
                      ],
                      const SizedBox(height: 24),
                      _buildButton(),
                      if (_step == 1) ...[
                        const SizedBox(height: 4),
                        _buildResendRow(),
                      ],
                      const SizedBox(height: 20),
                      _buildHelpText(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmailStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Mot de passe ou nom d\'utilisateur oublié ?',
          style: TextStyle(
            color: Sp.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Indique l\'adresse email associée à ton compte. Tu recevras ton '
          'nom d\'utilisateur et un code à 6 chiffres pour choisir un nouveau '
          'mot de passe.',
          style: TextStyle(color: Sp.white70, fontSize: 13, height: 1.45),
        ),
        const SizedBox(height: 20),
        _RecoveryField(
          controller: _email,
          hint: 'Adresse email du compte',
          icon: Icons.alternate_email_rounded,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) {
            if (!_loading) _sendCode();
          },
        ),
      ],
    );
  }

  Widget _buildCodeStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Consulte ta boîte mail',
                style: TextStyle(
                  color: Sp.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            TextButton(
              onPressed: _loading ? null : _restart,
              child: Text(
                'Changer d\'email',
                style: TextStyle(color: Sp.g2, fontSize: 12),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Si un compte existe, un code a été envoyé à ${_email.text.trim()}',
          style: TextStyle(color: Sp.white70, fontSize: 12),
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 18),
        _RecoveryField(
          controller: _code,
          hint: '000000',
          icon: Icons.pin_rounded,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.next,
          maxLength: 6,
          textAlign: TextAlign.center,
          letterSpacing: 8,
          fontSize: 22,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        ),
        const SizedBox(height: 12),
        _RecoveryField(
          controller: _pwd,
          hint: 'Nouveau mot de passe ($_minPasswordLength caractères min.)',
          icon: Icons.lock_outline_rounded,
          obscureText: _obscure,
          textInputAction: TextInputAction.next,
          suffix: IconButton(
            icon: Icon(
              _obscure
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              color: Sp.white70,
              size: 20,
            ),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
        const SizedBox(height: 12),
        _RecoveryField(
          controller: _pwd2,
          hint: 'Confirme le nouveau mot de passe',
          icon: Icons.lock_reset_rounded,
          obscureText: _obscure,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) {
            if (!_loading) _resetPassword();
          },
        ),
        const SizedBox(height: 14),
        Text(
          'Le code expire après $_codeTtlMinutes minutes et ne peut être '
          'utilisé qu\'une seule fois.',
          style: TextStyle(color: Sp.white40, fontSize: 11, height: 1.4),
        ),
      ],
    );
  }

  Widget _buildButton() {
    if (_step == 0) {
      return GBtn(
        'Recevoir mon code',
        onTap: _loading ? null : _sendCode,
        loading: _loading,
      );
    }
    return GBtn(
      'Réinitialiser et me connecter',
      onTap: _loading ? null : _resetPassword,
      loading: _loading,
    );
  }

  Widget _buildResendRow() {
    final canResend = !_loading && _resendIn == 0;
    return Center(
      child: TextButton.icon(
        onPressed: canResend ? _sendCode : null,
        icon: Icon(
          Icons.refresh_rounded,
          size: 18,
          color: canResend ? Sp.g2 : Sp.white40,
        ),
        label: Text(
          _resendIn > 0
              ? 'Renvoyer le code dans ${_resendIn}s'
              : 'Renvoyer le code',
          style: TextStyle(
            color: canResend ? Sp.g2 : Sp.white40,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildHelpText() {
    return Text(
      _step == 0
          ? 'Aucune adresse email sur ton compte ? Demande à l\'administrateur '
            'du serveur de réinitialiser ton mot de passe.'
          : 'Pense à vérifier tes spams. Si le code n\'arrive pas, tu peux '
            'renvoyer une demande une fois le délai écoulé.',
      textAlign: TextAlign.center,
      style: TextStyle(color: Sp.white40, fontSize: 12, height: 1.45),
    );
  }
}

// ── En-tête (icône + explication) ─────────────────────────────────────────────

class _Header extends StatelessWidget {
  final int step;
  const _Header({required this.step});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: kGradV,
            boxShadow: [
              BoxShadow(
                color: Sp.g2.withValues(alpha: 0.35),
                blurRadius: 22,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Icon(
            step == 0 ? Icons.lock_open_rounded : Icons.mark_email_read_rounded,
            color: Colors.white,
            size: 34,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          step == 0 ? 'Retrouve ton compte' : 'Nouveau mot de passe',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Sp.white,
            fontSize: 22,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          step == 0
              ? 'Un email sécurisé, valable quelques minutes.'
              : 'Saisis le code reçu et choisis un mot de passe solide.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Sp.white70, fontSize: 13),
        ),
      ],
    );
  }
}

// ── Champ stylé ────────────────────────────────────────────────────────────────

class _RecoveryField extends StatefulWidget {
  final TextEditingController controller;
  final String hint;
  final IconData icon;
  final bool obscureText;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffix;
  final int? maxLength;
  final TextAlign? textAlign;
  final double? letterSpacing;
  final double? fontSize;
  final List<TextInputFormatter>? inputFormatters;

  const _RecoveryField({
    required this.controller,
    required this.hint,
    required this.icon,
    this.obscureText = false,
    this.keyboardType,
    this.textInputAction,
    this.onSubmitted,
    this.suffix,
    this.maxLength,
    this.textAlign,
    this.letterSpacing,
    this.fontSize,
    this.inputFormatters,
  });

  @override
  State<_RecoveryField> createState() => _RecoveryFieldState();
}

class _RecoveryFieldState extends State<_RecoveryField> {
  final _focus = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (mounted) setState(() => _focused = _focus.hasFocus);
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      height: 54,
      decoration: BoxDecoration(
        color: Sp.bg2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _focused ? Sp.g2.withValues(alpha: 0.6) : Sp.white12,
          width: _focused ? 1.5 : 0.8,
        ),
      ),
      child: Row(
        children: [
          const SizedBox(width: 4),
          Icon(
            widget.icon,
            color: _focused ? Sp.g2 : Sp.white70,
            size: 20,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: TextField(
              controller: widget.controller,
              focusNode: _focus,
              obscureText: widget.obscureText,
              keyboardType: widget.keyboardType,
              textInputAction: widget.textInputAction,
              onSubmitted: widget.onSubmitted,
              maxLength: widget.maxLength,
              textAlign: widget.textAlign ?? TextAlign.start,
              inputFormatters: widget.inputFormatters,
              style: TextStyle(
                color: Sp.white,
                fontSize: widget.fontSize ?? 15,
                letterSpacing: widget.letterSpacing,
              ),
              decoration: InputDecoration(
                hintText: widget.hint,
                hintStyle: TextStyle(
                  color: Sp.white40,
                  letterSpacing: widget.letterSpacing == null ? null : 0,
                ),
                border: InputBorder.none,
                counterText: '',
                contentPadding: const EdgeInsets.symmetric(vertical: 16),
              ),
            ),
          ),
          if (widget.suffix != null) widget.suffix!,
        ],
      ),
    );
  }
}

// ── Bandeaux d'information ────────────────────────────────────────────────────

class _MessageBox extends StatelessWidget {
  final String text;
  final IconData icon;
  final Color color;
  const _MessageBox._(this.text, this.icon, this.color);

  factory _MessageBox.error(String text) =>
      _MessageBox._(text, Icons.error_outline_rounded, Colors.redAccent);

  factory _MessageBox.info(String text) =>
      _MessageBox._(text, Icons.mark_email_read_outlined, Sp.g2);

  factory _MessageBox.warning(String text) =>
      _MessageBox._(text, Icons.info_outline_rounded, Colors.orangeAccent);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color, fontSize: 12.5, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

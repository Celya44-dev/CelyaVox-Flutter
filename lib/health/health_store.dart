import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import '../voip/voip_events.dart';

/// Mémorise sur le téléphone (jamais envoyé au serveur) les informations dont
/// l'écran « État de l'application » a besoin : dernier REGISTER SIP et dernier
/// jeton push envoyé au serveur.
class HealthStore {
  HealthStore._();

  static final HealthStore instance = HealthStore._();

  static const _regTextKey = 'health_last_registration_text';
  static const _regAtKey = 'health_last_registration_at';
  static const _tokenSentKey = 'health_last_sent_token';
  static const _tokenSentAtKey = 'health_last_sent_token_at';

  StreamSubscription<VoipEvent>? _sub;

  /// Écoute les évènements "registration" (Android et iOS émettent le même format).
  void init() {
    _sub ??= VoipEvents.stream.listen((event) {
      if (event is RegistrationEvent) {
        unawaited(_recordRegistration(event.statusText));
      }
    });
  }

  Future<void> _recordRegistration(String statusText) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_regTextKey, statusText);
      await prefs.setInt(_regAtKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {
      // Diagnostic seulement : ne jamais gêner le flux d'appel.
    }
  }

  Future<void> recordTokenSent(String token) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_tokenSentKey, token);
      await prefs.setInt(_tokenSentAtKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  Future<({String? text, DateTime? at})> lastRegistration() async {
    final prefs = await SharedPreferences.getInstance();
    return (text: prefs.getString(_regTextKey), at: _date(prefs.getInt(_regAtKey)));
  }

  Future<({String? token, DateTime? at})> lastTokenSent() async {
    final prefs = await SharedPreferences.getInstance();
    return (token: prefs.getString(_tokenSentKey), at: _date(prefs.getInt(_tokenSentAtKey)));
  }

  static DateTime? _date(int? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
}

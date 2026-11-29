import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../voip/voip_events.dart';
import 'health_model.dart';

/// Une étape du test réseau.
class NetworkTestStep {
  const NetworkTestStep({
    required this.name,
    required this.status,
    required this.detail,
    this.durationMs,
  });

  final String name;
  final HealthStatus status;
  final String detail;
  final int? durationMs;
}

class NetworkTestResult {
  NetworkTestResult({required this.startedAt, required this.steps, this.refusal});

  final DateTime startedAt;
  final List<NetworkTestStep> steps;

  /// Raison pour laquelle le test n'a pas été lancé (appel en cours…).
  final String? refusal;

  HealthStatus get status {
    var worst = HealthStatus.ok;
    for (final s in steps) {
      if (s.status.severity > worst.severity) worst = s.status;
    }
    return worst;
  }
}

/// Seuils de la spécification (version 2). Le total compte : au-delà de 3 s, un appel
/// reçu par push bascule en notification d'appel manqué (INVITE_WAIT_TIMEOUT_MS).
class NetworkTestRules {
  NetworkTestRules._();

  static HealthStatus dns(int ms) => _grade(ms, 300, 1000);
  static HealthStatus register(int ms) => _grade(ms, 1000, 2000);
  static HealthStatus total(int ms) => _grade(ms, 1500, 3000);

  static HealthStatus _grade(int ms, int okBelow, int warnUpTo) {
    if (ms < okBelow) return HealthStatus.ok;
    if (ms <= warnUpTo) return HealthStatus.warning;
    return HealthStatus.critical;
  }

  /// Code SIP en tête du message "registration" (ex. "200 OK", "403 Registration failed").
  static int? sipCode(String text) =>
      int.tryParse(RegExp(r'^\d{3}').stringMatch(text.trim()) ?? '');
}

/// Test réseau à la demande : DNS du domaine SIP, puis aller-retour d'un vrai REGISTER.
/// Le transport SIP est UDP sur les deux plateformes : il n'y a pas de connexion à
/// établir, l'étape « Connexion au proxy » est donc sans objet.
class NetworkTest {
  NetworkTest(this._channel);

  final MethodChannel _channel;

  static const _dnsTimeout = Duration(seconds: 3);
  static const _registerTimeout = Duration(seconds: 6);

  Future<NetworkTestResult> run(String? sipDomain) async {
    final startedAt = DateTime.now();
    if (VoipEvents.hasActiveCall) {
      return NetworkTestResult(
        startedAt: startedAt,
        steps: const [],
        refusal: 'Test impossible pendant un appel en cours.',
      );
    }
    final host = _host(sipDomain);
    if (host.isEmpty) {
      return NetworkTestResult(
        startedAt: startedAt,
        steps: const [],
        refusal: 'Domaine SIP absent : configuration non reçue.',
      );
    }

    final steps = <NetworkTestStep>[];
    var totalMs = 0;

    // 1. Résolution DNS.
    final dnsWatch = Stopwatch()..start();
    try {
      final addresses = await InternetAddress.lookup(host).timeout(_dnsTimeout);
      final ms = dnsWatch.elapsedMilliseconds;
      totalMs += ms;
      steps.add(NetworkTestStep(
        name: 'Résolution DNS',
        status: NetworkTestRules.dns(ms),
        durationMs: ms,
        detail: '$host → ${addresses.map((a) => a.address).take(2).join(', ')}',
      ));
    } catch (e) {
      steps.add(NetworkTestStep(
        name: 'Résolution DNS',
        status: HealthStatus.critical,
        durationMs: dnsWatch.elapsedMilliseconds,
        detail: '$host : échec ($e)',
      ));
      return NetworkTestResult(startedAt: startedAt, steps: steps);
    }

    // 2. Connexion : UDP, rien à établir.
    steps.add(const NetworkTestStep(
      name: 'Connexion au proxy',
      status: HealthStatus.notApplicable,
      detail: 'UDP : pas de connexion à établir',
    ));

    // 3. Aller-retour REGISTER : on écoute avant d'envoyer pour ne pas rater la réponse.
    final completer = Completer<String>();
    final sub = VoipEvents.stream.listen((event) {
      if (event is RegistrationEvent && !completer.isCompleted) {
        // "0 Unregistered" n'est pas la réponse à notre REGISTER.
        if (NetworkTestRules.sipCode(event.statusText) != null &&
            !event.statusText.startsWith('0')) {
          completer.complete(event.statusText);
        }
      }
    });
    final regWatch = Stopwatch()..start();
    try {
      final sent = await _channel.invokeMethod<bool>('forceRegister') ?? false;
      if (!sent) {
        steps.add(NetworkTestStep(
          name: 'Aller-retour REGISTER',
          status: HealthStatus.critical,
          durationMs: regWatch.elapsedMilliseconds,
          detail: 'REGISTER non envoyé (configuration ou moteur SIP indisponible)',
        ));
        return NetworkTestResult(startedAt: startedAt, steps: steps);
      }
      final text = await completer.future.timeout(_registerTimeout);
      final ms = regWatch.elapsedMilliseconds;
      final code = NetworkTestRules.sipCode(text) ?? 0;
      final ok = code >= 200 && code < 300;
      totalMs += ms;
      steps.add(NetworkTestStep(
        name: 'Aller-retour REGISTER',
        status: ok ? NetworkTestRules.register(ms) : HealthStatus.critical,
        durationMs: ms,
        detail: 'SIP $text',
      ));
      if (!ok) return NetworkTestResult(startedAt: startedAt, steps: steps);
    } on TimeoutException {
      steps.add(NetworkTestStep(
        name: 'Aller-retour REGISTER',
        status: HealthStatus.critical,
        durationMs: regWatch.elapsedMilliseconds,
        detail: 'pas de réponse du serveur en ${_registerTimeout.inSeconds} s',
      ));
      return NetworkTestResult(startedAt: startedAt, steps: steps);
    } finally {
      await sub.cancel();
    }

    steps.add(NetworkTestStep(
      name: 'Total',
      status: NetworkTestRules.total(totalMs),
      durationMs: totalMs,
      detail: 'seuil critique : 3 s (attente de l\'INVITE après un push)',
    ));
    return NetworkTestResult(startedAt: startedAt, steps: steps);
  }

  /// "sip.example.com:5060" → "sip.example.com" (IPv6 entre crochets conservé).
  static String _host(String? domain) {
    final d = (domain ?? '').trim();
    if (d.startsWith('[')) {
      final end = d.indexOf(']');
      return end > 0 ? d.substring(1, end) : d;
    }
    final colon = d.indexOf(':');
    return colon > 0 ? d.substring(0, colon) : d;
  }
}

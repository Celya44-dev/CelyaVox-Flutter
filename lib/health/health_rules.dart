import 'health_model.dart';

/// Données connues côté Flutter (pas besoin du natif).
class HealthLocalData {
  const HealthLocalData({
    this.sipUsername,
    this.sipDomain,
    this.currentToken,
    this.lastSentToken,
    this.lastSentAt,
    this.lastRegistrationText,
    this.lastRegistrationAt,
  });

  final String? sipUsername;
  final String? sipDomain;
  final String? currentToken;
  final String? lastSentToken;
  final DateTime? lastSentAt;
  final String? lastRegistrationText;
  final DateTime? lastRegistrationAt;
}

/// Transforme les valeurs brutes (natif + Flutter) en contrôles vert/orange/rouge.
/// Fonctions pures : aucune dépendance aux plateformes, testables sans téléphone.
class HealthRules {
  HealthRules._();

  static HealthSnapshot build(
    Map<String, dynamic> raw,
    HealthLocalData local, {
    DateTime? now,
  }) {
    final platform = raw['platform'] as String? ?? 'unknown';
    final isIos = platform == 'ios';
    final device = _map(raw['device']);
    final reception = _map(raw['reception']);
    final audio = _map(raw['audio']);
    final network = _map(raw['network']);

    final checks = <HealthCheck>[
      ..._reception(reception, local, isIos),
      ..._audio(audio, isIos),
      ..._account(local),
      ..._network(network, isIos),
    ];

    return HealthSnapshot(
      generatedAt: now ?? DateTime.now(),
      device: HealthDevice(
        platform: platform,
        manufacturer: '${device['manufacturer'] ?? ''}',
        model: '${device['model'] ?? ''}',
        osVersion: '${device['osVersion'] ?? ''}',
        appVersion: '${device['appVersion'] ?? ''}',
        appBuild: '${device['appBuild'] ?? ''}',
      ),
      checks: checks,
    );
  }

  // ------------------------------------------------------------ réception

  static List<HealthCheck> _reception(
    Map<String, dynamic> r,
    HealthLocalData local,
    bool isIos,
  ) {
    const s = HealthSection.reception;
    final checks = <HealthCheck>[];

    if (!isIos) {
      final code = r['playServicesStatus'] as int?;
      checks.add(switch (code) {
        0 => const HealthCheck(
            id: 'play_services', section: s, title: 'Services Google Play',
            status: HealthStatus.ok, rawValue: 'SUCCESS'),
        null || -1 => const HealthCheck(
            id: 'play_services', section: s, title: 'Services Google Play',
            status: HealthStatus.notApplicable, rawValue: 'non vérifiable'),
        _ => HealthCheck(
            id: 'play_services', section: s, title: 'Services Google Play',
            status: HealthStatus.critical, rawValue: _playServicesName(code),
            message: 'Sans services Google Play à jour, aucun push FCM ne peut arriver.'),
      });
    }

    final tokenPresent = r['pushTokenPresent'] == true ||
        (local.currentToken?.isNotEmpty ?? false);
    final tokenName = isIos ? 'Jeton VoIP PushKit' : 'Jeton push FCM';
    checks.add(tokenPresent
        ? HealthCheck(
            id: 'push_token', section: s, title: tokenName,
            status: HealthStatus.ok, rawValue: _truncate(local.currentToken) ?? 'présent')
        : HealthCheck(
            id: 'push_token', section: s, title: tokenName,
            status: HealthStatus.critical, rawValue: 'absent',
            message: 'Le serveur ne peut pas réveiller l\'application.'));

    final current = local.currentToken ?? '';
    final sent = local.lastSentToken ?? '';
    if (current.isEmpty) {
      checks.add(const HealthCheck(
          id: 'token_sent', section: s, title: 'Jeton envoyé au serveur',
          status: HealthStatus.notApplicable, rawValue: 'pas de jeton'));
    } else if (sent.isEmpty) {
      checks.add(const HealthCheck(
          id: 'token_sent', section: s, title: 'Jeton envoyé au serveur',
          status: HealthStatus.critical, rawValue: 'jamais envoyé',
          message: 'Le serveur ne connaît pas ce téléphone.',
          action: 'resend_token'));
    } else if (sent != current) {
      checks.add(HealthCheck(
          id: 'token_sent', section: s, title: 'Jeton envoyé au serveur',
          status: HealthStatus.warning,
          rawValue: 'ancien jeton envoyé le ${formatDate(local.lastSentAt)}',
          message: 'Le jeton a changé depuis le dernier envoi.',
          action: 'resend_token'));
    } else {
      checks.add(HealthCheck(
          id: 'token_sent', section: s, title: 'Jeton envoyé au serveur',
          status: HealthStatus.ok, rawValue: 'envoyé le ${formatDate(local.lastSentAt)}'));
    }

    if (isIos) {
      final status = r['notificationStatus'] as String? ?? 'unknown';
      final ok = const {'authorized', 'provisional', 'ephemeral'}.contains(status);
      checks.add(HealthCheck(
          id: 'notifications', section: s, title: 'Notifications',
          status: ok ? HealthStatus.ok : HealthStatus.warning, rawValue: status,
          message: ok ? null : 'Les notifications d\'appel manqué ne s\'afficheront pas.',
          action: ok ? null : 'notifications'));
      checks.add(const HealthCheck(
          id: 'callkit', section: s, title: 'CallKit',
          status: HealthStatus.ok, rawValue: 'actif'));
      return checks;
    }

    final notifs = r['notificationsEnabled'] == true;
    checks.add(HealthCheck(
        id: 'notifications', section: s, title: 'Notifications',
        status: notifs ? HealthStatus.ok : HealthStatus.critical,
        rawValue: notifs ? 'autorisées' : 'refusées',
        message: notifs ? null : 'Les appels entrants ne peuvent pas s\'afficher.',
        action: notifs ? null : 'notifications'));

    // Importance Android : 0 = NONE, 4 = HIGH (nécessaire au plein écran).
    final importance = r['callChannelImportance'] as int?;
    const channelTitle = 'Canal de notification d\'appel';
    if (importance == null) {
      checks.add(const HealthCheck(
          id: 'call_channel', section: s, title: channelTitle,
          status: HealthStatus.notApplicable, rawValue: 'pas encore créé'));
    } else if (importance == 0) {
      checks.add(const HealthCheck(
          id: 'call_channel', section: s, title: channelTitle,
          status: HealthStatus.critical, rawValue: 'IMPORTANCE_NONE',
          message: 'Le canal « VoIP Calls » est désactivé.', action: 'call_channel'));
    } else if (importance < 4) {
      checks.add(HealthCheck(
          id: 'call_channel', section: s, title: channelTitle,
          status: HealthStatus.warning, rawValue: 'importance $importance',
          message: 'Importance inférieure à « élevée » : pas d\'affichage en plein écran.',
          action: 'call_channel'));
    } else {
      checks.add(HealthCheck(
          id: 'call_channel', section: s, title: channelTitle,
          status: HealthStatus.ok, rawValue: 'importance $importance'));
    }

    checks.add(_boolCheck(
      id: 'full_screen', section: s, title: 'Affichage plein écran',
      value: r['fullScreenIntentAllowed'] as bool?,
      failStatus: HealthStatus.critical,
      failMessage: 'L\'écran d\'appel ne s\'ouvre pas sur l\'écran verrouillé.',
      action: 'full_screen',
    ));

    checks.add(_boolCheck(
      id: 'overlay', section: s, title: 'Superposition',
      value: r['canDrawOverlays'] as bool?,
      failStatus: HealthStatus.critical,
      failMessage: 'L\'app ne peut pas s\'afficher par-dessus les autres.',
      action: 'overlay',
    ));

    final role = r['selfManagedRole'] as String?;
    checks.add(switch (role) {
      'held' => const HealthCheck(
          id: 'role', section: s, title: 'Rôle d\'appels système',
          status: HealthStatus.ok, rawValue: 'attribué'),
      'not_held' => const HealthCheck(
          id: 'role', section: s, title: 'Rôle d\'appels système',
          status: HealthStatus.warning, rawValue: 'non attribué',
          message: 'Les appels ne sont pas intégrés au système de téléphonie.',
          action: 'role'),
      _ => HealthCheck(
          id: 'role', section: s, title: 'Rôle d\'appels système',
          status: HealthStatus.notApplicable, rawValue: role ?? 'Android < 10'),
    });

    checks.add(_boolCheck(
      id: 'battery', section: s, title: 'Optimisation de batterie',
      value: r['ignoringBatteryOptimizations'] as bool?,
      okText: 'exemptée', failText: 'active',
      failStatus: HealthStatus.warning,
      failMessage: 'Un appel peut être manqué si le réseau répond lentement.',
      action: 'battery',
    ));

    final restricted = r['backgroundRestricted'] as bool?;
    checks.add(restricted == null
        ? const HealthCheck(
            id: 'background', section: s, title: 'Restriction d\'arrière-plan',
            status: HealthStatus.notApplicable, rawValue: 'Android < 9')
        : HealthCheck(
            id: 'background', section: s, title: 'Restriction d\'arrière-plan',
            status: restricted ? HealthStatus.critical : HealthStatus.ok,
            rawValue: restricted ? 'active' : 'aucune',
            message: restricted ? 'Les appels risquent de ne pas sonner.' : null,
            action: restricted ? 'app_details' : null));

    final brand = r['oemBrand'] as String?;
    final oemDone = r['oemStepDone'] == true;
    checks.add(brand == null
        ? const HealthCheck(
            id: 'oem', section: s, title: 'Réglage du fabricant',
            status: HealthStatus.notApplicable, rawValue: 'non concerné')
        : HealthCheck(
            id: 'oem', section: s, title: 'Réglage du fabricant',
            status: oemDone ? HealthStatus.ok : HealthStatus.warning,
            rawValue: '$brand · ${oemDone ? 'étape faite' : 'jamais faite'}',
            message: oemDone ? null : 'Le fabricant peut bloquer l\'app en arrière-plan.',
            action: oemDone ? null : 'oem'));

    return checks;
  }

  // ---------------------------------------------------------------- audio

  static List<HealthCheck> _audio(Map<String, dynamic> a, bool isIos) {
    const s = HealthSection.audio;
    if (isIos) {
      final mic = a['micStatus'] as String? ?? 'unknown';
      return [
        HealthCheck(
            id: 'mic', section: s, title: 'Micro',
            status: switch (mic) {
              'granted' => HealthStatus.ok,
              'denied' => HealthStatus.critical,
              _ => HealthStatus.warning,
            },
            rawValue: mic,
            message: mic == 'granted' ? null : 'Le correspondant ne vous entendra pas.',
            action: mic == 'granted' ? null : 'app_details'),
        const HealthCheck(
            id: 'ringer', section: s, title: 'Mode du téléphone',
            status: HealthStatus.notApplicable, rawValue: 'géré par iOS (CallKit)'),
      ];
    }

    final checks = <HealthCheck>[
      _boolCheck(
        id: 'mic', section: s, title: 'Micro',
        value: a['micGranted'] as bool?,
        failStatus: HealthStatus.critical,
        failMessage: 'Le correspondant ne vous entendra pas.',
        action: 'app_details',
      ),
    ];

    final mode = a['ringerMode'] as String? ?? 'normal';
    final dndOk = a['dndAllowsCalls'] != false;
    final vibrate = a['vibrateWhenRinging'] == true ? ' + vibreur' : '';
    checks.add(!dndOk
        ? const HealthCheck(
            id: 'ringer', section: s, title: 'Mode du téléphone',
            status: HealthStatus.warning, rawValue: 'Ne pas déranger',
            message: 'Ne pas déranger bloque les appels : ils ne sonneront pas.')
        : switch (mode) {
            'silent' => const HealthCheck(
                id: 'ringer', section: s, title: 'Mode du téléphone',
                status: HealthStatus.warning, rawValue: 'RINGER_MODE_SILENT',
                message: 'Silencieux : les appels ne sonneront pas.'),
            'vibrate' => const HealthCheck(
                id: 'ringer', section: s, title: 'Mode du téléphone',
                status: HealthStatus.warning, rawValue: 'RINGER_MODE_VIBRATE',
                message: 'Vibreur : les appels vibrent sans sonner.'),
            _ => HealthCheck(
                id: 'ringer', section: s, title: 'Mode du téléphone',
                status: HealthStatus.ok, rawValue: 'RINGER_MODE_NORMAL$vibrate'),
          });

    final volume = a['ringVolume'] as int? ?? 0;
    final max = a['ringVolumeMax'] as int? ?? 0;
    checks.add(HealthCheck(
        id: 'ring_volume', section: s, title: 'Volume de sonnerie',
        status: volume > 0 ? HealthStatus.ok : HealthStatus.warning,
        rawValue: '$volume / $max',
        message: volume > 0 ? null : 'Volume de sonnerie à zéro.'));

    final phoneOk = a['readPhoneStateGranted'] == true && a['callPhoneGranted'] == true;
    checks.add(HealthCheck(
        id: 'phone_permissions', section: s, title: 'Permissions téléphone',
        status: phoneOk ? HealthStatus.ok : HealthStatus.warning,
        rawValue: 'READ_PHONE_STATE=${a['readPhoneStateGranted']} '
            'CALL_PHONE=${a['callPhoneGranted']}',
        message: phoneOk ? null : 'Gestion des appels GSM simultanés dégradée.',
        action: phoneOk ? null : 'app_details'));

    return checks;
  }

  // -------------------------------------------------------------- compte

  static List<HealthCheck> _account(HealthLocalData local) {
    const s = HealthSection.account;
    final user = local.sipUsername ?? '';
    final domain = local.sipDomain ?? '';
    final provisioned = user.isNotEmpty && domain.isNotEmpty;
    final checks = <HealthCheck>[
      HealthCheck(
          id: 'provisioning', section: s, title: 'Configuration reçue',
          status: provisioned ? HealthStatus.ok : HealthStatus.critical,
          rawValue: provisioned ? '$user@$domain' : 'incomplète',
          message: provisioned ? null : 'Identifiant ou domaine SIP manquant.'),
    ];

    final text = local.lastRegistrationText?.trim() ?? '';
    if (text.isEmpty) {
      checks.add(const HealthCheck(
          id: 'registration', section: s, title: 'Dernier enregistrement SIP',
          status: HealthStatus.notApplicable,
          rawValue: 'aucun depuis l\'installation de cette version'));
      return checks;
    }
    final code = int.tryParse(RegExp(r'^\d{3}').stringMatch(text) ?? '');
    final when = formatDate(local.lastRegistrationAt);
    final (status, message) = switch (code) {
      final c? when c >= 200 && c < 300 => (HealthStatus.ok, null),
      401 || 403 => (HealthStatus.critical, 'Identifiants SIP refusés par le serveur.'),
      404 => (HealthStatus.critical, 'Compte SIP inconnu du serveur.'),
      408 || 503 => (HealthStatus.warning, 'Serveur SIP injoignable ou indisponible.'),
      _ => (HealthStatus.warning, 'Réponse inattendue du serveur SIP.'),
    };
    checks.add(HealthCheck(
        id: 'registration', section: s, title: 'Dernier enregistrement SIP',
        status: status, rawValue: 'SIP $text · $when', message: message));
    return checks;
  }

  // -------------------------------------------------------------- réseau

  static List<HealthCheck> _network(Map<String, dynamic> n, bool isIos) {
    const s = HealthSection.network;
    final transport = n['transport'] as String? ?? 'unknown';
    final airplane = n['airplaneMode'] == true;
    final connected = !airplane && transport != 'none';
    final checks = <HealthCheck>[
      HealthCheck(
          id: 'connection', section: s, title: 'Connexion',
          status: connected ? HealthStatus.ok : HealthStatus.critical,
          rawValue: airplane ? 'mode avion' : transport,
          message: connected ? null : 'Aucune connexion : aucun appel possible.'),
    ];
    if (!connected) return checks;

    final validated = n['validated'] == true;
    checks.add(HealthCheck(
        id: 'internet', section: s, title: 'Accès Internet vérifié',
        status: validated ? HealthStatus.ok : HealthStatus.critical,
        rawValue: validated ? 'oui' : 'non',
        message: validated ? null : 'Connexion sans accès Internet (portail captif ?).'));

    final vpn = n['vpn'] == true;
    checks.add(HealthCheck(
        id: 'vpn', section: s, title: 'VPN',
        status: vpn ? HealthStatus.warning : HealthStatus.ok,
        rawValue: vpn ? 'actif' : 'aucun',
        message: vpn ? 'Un VPN peut bloquer SIP ou la voix (RTP).' : null));

    final saver = n['dataSaver'] as bool?;
    checks.add(saver == null
        ? const HealthCheck(
            id: 'data_saver', section: s, title: 'Économie de données',
            status: HealthStatus.notApplicable, rawValue: 'non lisible')
        : HealthCheck(
            id: 'data_saver', section: s, title: 'Économie de données',
            status: saver ? HealthStatus.warning : HealthStatus.ok,
            rawValue: saver ? 'active' : 'inactive',
            message: saver ? 'Le système peut limiter l\'app en arrière-plan.' : null));
    return checks;
  }

  // ------------------------------------------------------------- outils

  static HealthCheck _boolCheck({
    required String id,
    required HealthSection section,
    required String title,
    required bool? value,
    required HealthStatus failStatus,
    required String failMessage,
    String okText = 'autorisé',
    String failText = 'refusé',
    String? action,
  }) {
    if (value == null) {
      return HealthCheck(
          id: id, section: section, title: title,
          status: HealthStatus.notApplicable, rawValue: 'non applicable');
    }
    return HealthCheck(
        id: id, section: section, title: title,
        status: value ? HealthStatus.ok : failStatus,
        rawValue: value ? okText : failText,
        message: value ? null : failMessage,
        action: value ? null : action);
  }

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? value.map((k, v) => MapEntry('$k', v)) : <String, dynamic>{};

  static String _playServicesName(int code) => switch (code) {
        1 => 'SERVICE_MISSING',
        2 => 'SERVICE_VERSION_UPDATE_REQUIRED',
        3 => 'SERVICE_DISABLED',
        9 => 'SERVICE_INVALID',
        _ => 'code $code',
      };

  /// 6 premiers et 6 derniers caractères (spécification : jetons tronqués).
  static String? _truncate(String? token) {
    if (token == null || token.isEmpty) return null;
    if (token.length <= 12) return '***';
    return '${token.substring(0, 6)}…${token.substring(token.length - 6)}';
  }

  static String formatDate(DateTime? date) {
    if (date == null) return 'date inconnue';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(date.day)}/${two(date.month)}/${date.year} '
        '${two(date.hour)}:${two(date.minute)}';
  }
}

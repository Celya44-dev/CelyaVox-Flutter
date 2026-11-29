/// Modèle de l'écran « État de l'application ».
library;

enum HealthStatus { ok, warning, critical, notApplicable }

extension HealthStatusX on HealthStatus {
  /// Gravité pour calculer le pire état (notApplicable ne compte pas).
  int get severity => switch (this) {
        HealthStatus.notApplicable => 0,
        HealthStatus.ok => 1,
        HealthStatus.warning => 2,
        HealthStatus.critical => 3,
      };

  String get label => switch (this) {
        HealthStatus.ok => 'OK',
        HealthStatus.warning => 'Dégradé',
        HealthStatus.critical => 'Critique',
        HealthStatus.notApplicable => 'N/A',
      };
}

enum HealthSection { reception, audio, account, network }

extension HealthSectionX on HealthSection {
  String get title => switch (this) {
        HealthSection.reception => 'Réception des appels',
        HealthSection.audio => 'Sonnerie et audio',
        HealthSection.account => 'Compte et serveur',
        HealthSection.network => 'Réseau',
      };
}

class HealthCheck {
  const HealthCheck({
    required this.id,
    required this.section,
    required this.title,
    required this.status,
    required this.rawValue,
    this.message,
    this.action,
  });

  final String id;
  final HealthSection section;
  final String title;
  final HealthStatus status;

  /// Valeur technique affichée telle quelle (ex. `RINGER_MODE_VIBRATE`, `SIP 403`).
  final String rawValue;

  /// Explication, renseignée quand le statut n'est pas OK.
  final String? message;

  /// Action de correction (`openHealthSetting`, ou `resend_token` géré en Dart).
  final String? action;
}

class HealthDevice {
  const HealthDevice({
    required this.platform,
    required this.manufacturer,
    required this.model,
    required this.osVersion,
    required this.appVersion,
    required this.appBuild,
  });

  final String platform;
  final String manufacturer;
  final String model;
  final String osVersion;
  final String appVersion;
  final String appBuild;

  String get summary {
    final os = platform == 'ios' ? 'iOS' : 'Android';
    return '$manufacturer $model · $os $osVersion · CelyaVox $appVersion ($appBuild)';
  }
}

class HealthSnapshot {
  HealthSnapshot({
    required this.generatedAt,
    required this.device,
    required this.checks,
  });

  final DateTime generatedAt;
  final HealthDevice device;
  final List<HealthCheck> checks;

  HealthStatus get globalStatus {
    var worst = HealthStatus.ok;
    for (final check in checks) {
      if (check.status.severity > worst.severity) worst = check.status;
    }
    return worst;
  }

  List<HealthCheck> inSection(HealthSection section) =>
      checks.where((c) => c.section == section).toList();
}

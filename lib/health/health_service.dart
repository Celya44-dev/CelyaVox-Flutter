import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../log/app_logger.dart';
import '../provisioning/provisioning_channel.dart';
import '../voip/fcm_token_manager.dart';
import '../voip/fcm_token_sync.dart';
import 'call_quality.dart';
import 'health_model.dart';
import 'network_test.dart';
import 'health_rules.dart';
import 'health_store.dart';

/// Assemble l'état (natif + Flutter) et produit le rapport pour le support.
class HealthService {
  HealthService._();

  static final HealthService instance = HealthService._();

  static const _channel = MethodChannel('celyavox/health');

  Future<HealthSnapshot> snapshot() async {
    final raw = await _channel.invokeMapMethod<String, dynamic>('getHealthSnapshot') ??
        <String, dynamic>{};
    final registration = await HealthStore.instance.lastRegistration();
    final sent = await HealthStore.instance.lastTokenSent();
    final local = HealthLocalData(
      sipUsername: await _safe(ProvisioningChannel.getSipUsername),
      sipDomain: await _safe(ProvisioningChannel.getSipDomain),
      currentToken: await FcmTokenManager.instance.getToken(),
      lastSentToken: sent.token,
      lastSentAt: sent.at,
      lastRegistrationText: registration.text,
      lastRegistrationAt: registration.at,
    );
    return HealthRules.build(raw, local);
  }

  /// Journal natif Android (logcat de l'app) copié dans un fichier, pour les
  /// rapports envoyés par mail. null sur iOS ou en cas d'échec.
  Future<String?> nativeLogFile() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('dumpNativeLogs');
    } catch (_) {
      return null;
    }
  }

  /// Version 2 : DNS du domaine SIP puis aller-retour d'un vrai REGISTER.
  Future<NetworkTestResult> runNetworkTest() async {
    final domain = await _safe(ProvisioningChannel.getSipDomain);
    final result = await NetworkTest(_channel).run(domain);
    await AppLogger.instance.log(
      'Health network test: ${result.refusal ?? result.steps.map((s) => '${s.name}=${s.durationMs}ms/${s.status.label}').join(', ')}',
    );
    return result;
  }

  /// Version 3 : qualité des 10 derniers appels (stockée côté natif).
  Future<List<CallQuality>> callQualityHistory() async {
    final raw = await _channel.invokeListMethod<String>('getCallQualityHistory') ?? const [];
    return raw.map(CallQuality.tryParse).whereType<CallQuality>().toList();
  }

  /// Exécute l'action de correction d'un contrôle.
  Future<void> runAction(String action) async {
    await AppLogger.instance.log('Health action: $action');
    if (action == 'resend_token') {
      await FcmTokenSync.instance.syncCachedToken();
      return;
    }
    await _channel.invokeMethod<bool>('openHealthSetting', {'action': action});
  }

  /// Écrit le rapport texte dans le dossier temporaire (partagé comme les logs).
  Future<File> writeReport(
    HealthSnapshot snap, {
    NetworkTestResult? networkTest,
    List<CallQuality> calls = const [],
  }) async {
    final buffer = StringBuffer()
      ..writeln('CelyaVox — État de l\'application')
      ..writeln('Date : ${HealthRules.formatDate(snap.generatedAt)}')
      ..writeln('Appareil : ${snap.device.summary}')
      ..writeln('État global : ${snap.globalStatus.label}')
      ..writeln();
    for (final section in HealthSection.values) {
      final checks = snap.inSection(section);
      if (checks.isEmpty) continue;
      buffer.writeln('== ${section.title} ==');
      for (final c in checks) {
        buffer.writeln('[${c.status.label}] ${c.title} : ${c.rawValue}');
        if (c.message != null) buffer.writeln('    ${c.message}');
      }
      buffer.writeln();
    }
    buffer.writeln('== Test réseau ==');
    if (networkTest == null) {
      buffer.writeln('non lancé');
    } else if (networkTest.refusal != null) {
      buffer.writeln('${HealthRules.formatDate(networkTest.startedAt)} : ${networkTest.refusal}');
    } else {
      buffer.writeln('${HealthRules.formatDate(networkTest.startedAt)} : ${networkTest.status.label}');
      for (final s in networkTest.steps) {
        final ms = s.durationMs == null ? '' : ' ${s.durationMs} ms';
        buffer.writeln('[${s.status.label}] ${s.name}$ms : ${s.detail}');
      }
    }
    buffer.writeln();
    buffer.writeln('== Qualité des derniers appels ==');
    if (calls.isEmpty) buffer.writeln('aucun appel mesuré');
    for (final c in calls) {
      buffer.writeln('[${c.status.label}] ${HealthRules.formatDate(c.endedAt)} · '
          '${c.incoming ? 'entrant' : 'sortant'} · ${c.durationSec} s · ${c.codec} · '
          '${c.network ?? 'réseau inconnu'}');
      buffer.writeln('    ${c.describe()}');
    }
    buffer.writeln();
    final dir = await getTemporaryDirectory();
    final d = snap.generatedAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${d.year}${two(d.month)}${two(d.day)}-${two(d.hour)}${two(d.minute)}';
    final file = File('${dir.path}/celyavox-etat-$stamp.txt');
    await file.writeAsString(buffer.toString());
    return file;
  }

  static Future<String?> _safe(Future<String?> Function() read) async {
    try {
      return await read();
    } catch (_) {
      return null;
    }
  }
}

import 'dart:convert';
import 'dart:math' as math;

import 'health_model.dart';

/// Résumé de qualité d'un appel, à partir du JSON produit par PJSIP
/// (on_stream_destroyed, Android et iOS). Stocké uniquement sur le téléphone.
class CallQuality {
  CallQuality({
    required this.endedAt,
    required this.durationSec,
    required this.incoming,
    required this.codec,
    required this.network,
    required this.rxPkt,
    required this.rxLoss,
    required this.txPkt,
    required this.txLoss,
    required this.jitterUs,
    required this.rttUs,
  });

  final DateTime? endedAt;
  final int durationSec;
  final bool incoming;
  final String codec;
  final String? network;
  final int rxPkt;
  final int rxLoss;
  final int txPkt;
  final int txLoss;

  /// -1 = aucune mesure.
  final int jitterUs;
  final int rttUs;

  static CallQuality? tryParse(String json) {
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      int i(String k) => (m[k] as num?)?.toInt() ?? 0;
      final ended = m['endedAt'] as num?;
      return CallQuality(
        endedAt: ended == null ? null : DateTime.fromMillisecondsSinceEpoch(ended.toInt()),
        durationSec: i('durationSec'),
        incoming: m['incoming'] == true,
        codec: m['codec'] as String? ?? '',
        network: m['network'] as String?,
        rxPkt: i('rxPkt'),
        rxLoss: i('rxLoss'),
        txPkt: i('txPkt'),
        txLoss: i('txLoss'),
        jitterUs: (m['jitterUs'] as num?)?.toInt() ?? -1,
        rttUs: (m['rttUs'] as num?)?.toInt() ?? -1,
      );
    } catch (_) {
      return null;
    }
  }

  /// Perte en réception (mesurée localement), en %.
  double? get rxLossPct {
    final expected = rxPkt + rxLoss;
    return expected > 0 ? rxLoss * 100 / expected : null;
  }

  /// Perte en émission (rapportée par le correspondant via RTCP), en %.
  double? get txLossPct => txPkt > 0 ? txLoss * 100 / txPkt : null;

  /// Pire des deux sens.
  double? get lossPct {
    final values = [rxLossPct, txLossPct].whereType<double>();
    return values.isEmpty ? null : values.reduce(math.max);
  }

  double? get jitterMs => jitterUs >= 0 ? jitterUs / 1000 : null;
  double? get rttMs => rttUs >= 0 ? rttUs / 1000 : null;

  /// Note estimée (MOS) : modèle E simplifié (UIT-T G.107) à partir de la latence
  /// (RTT/2), de la gigue et de la perte. Sans mesure de perte, pas de note.
  double? get mos {
    final loss = lossPct;
    if (loss == null) return null;
    final latency = (rttMs ?? 0) / 2 + (jitterMs ?? 0) * 2 + 10;
    var r = latency < 160 ? 93.2 - latency / 40 : 93.2 - (latency - 120) / 10;
    r -= loss * 2.5;
    r = r.clamp(0, 100).toDouble();
    final m = 1 + 0.035 * r + 0.000007 * r * (r - 60) * (100 - r);
    return m.clamp(1, 4.5).toDouble();
  }

  HealthStatus get rttStatus => CallQualityRules.rtt(rttMs);
  HealthStatus get jitterStatus => CallQualityRules.jitter(jitterMs);
  HealthStatus get lossStatus => CallQualityRules.loss(lossPct);
  HealthStatus get mosStatus => CallQualityRules.mos(mos);

  /// Pire mesure de l'appel.
  HealthStatus get status {
    var worst = HealthStatus.notApplicable;
    for (final s in [rttStatus, jitterStatus, lossStatus, mosStatus]) {
      if (s.severity > worst.severity) worst = s;
    }
    return worst;
  }

  /// Ligne courte : la pire mesure, pour la liste.
  String get worstMeasure {
    final candidates = <(HealthStatus, String)>[
      (mosStatus, 'MOS ${mos?.toStringAsFixed(1) ?? '–'}'),
      (lossStatus, 'perte ${_pct(lossPct)}'),
      (rttStatus, 'RTT ${_ms(rttMs)}'),
      (jitterStatus, 'gigue ${_ms(jitterMs)}'),
    ];
    candidates.sort((a, b) => b.$1.severity.compareTo(a.$1.severity));
    return candidates.first.$2;
  }

  String describe() => [
        'RTT ${_ms(rttMs)} [${rttStatus.label}]',
        'gigue ${_ms(jitterMs)} [${jitterStatus.label}]',
        'perte réception ${_pct(rxLossPct)}, émission ${_pct(txLossPct)} [${lossStatus.label}]',
        'MOS ${mos?.toStringAsFixed(2) ?? '–'} [${mosStatus.label}]',
      ].join(' · ');

  static String _ms(double? v) => v == null ? '–' : '${v.round()} ms';
  static String _pct(double? v) => v == null ? '–' : '${v.toStringAsFixed(1)} %';
}

/// Seuils de la spécification (version 3).
class CallQualityRules {
  CallQualityRules._();

  static HealthStatus rtt(double? ms) => _lowerIsBetter(ms, 150, 300);
  static HealthStatus jitter(double? ms) => _lowerIsBetter(ms, 30, 50);
  static HealthStatus loss(double? pct) => _lowerIsBetter(pct, 1, 5);

  static HealthStatus mos(double? value) {
    if (value == null) return HealthStatus.notApplicable;
    if (value >= 4.0) return HealthStatus.ok;
    if (value >= 3.6) return HealthStatus.warning;
    return HealthStatus.critical;
  }

  static HealthStatus _lowerIsBetter(double? v, double okBelow, double warnUpTo) {
    if (v == null) return HealthStatus.notApplicable;
    if (v < okBelow) return HealthStatus.ok;
    if (v <= warnUpTo) return HealthStatus.warning;
    return HealthStatus.critical;
  }
}

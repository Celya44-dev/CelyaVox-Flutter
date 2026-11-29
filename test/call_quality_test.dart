import 'package:celyavox_flutter/health/call_quality.dart';
import 'package:celyavox_flutter/health/health_model.dart';
import 'package:celyavox_flutter/health/network_test.dart';
import 'package:flutter_test/flutter_test.dart';

CallQuality _call({
  int rxPkt = 3000,
  int rxLoss = 0,
  int txPkt = 3000,
  int txLoss = 0,
  int jitterUs = 10000,
  int rttUs = 80000,
}) =>
    CallQuality.tryParse('{"durationSec":60,"incoming":true,"codec":"PCMA",'
        '"rxPkt":$rxPkt,"rxLoss":$rxLoss,"txPkt":$txPkt,"txLoss":$txLoss,'
        '"jitterUs":$jitterUs,"rttUs":$rttUs,"endedAt":1764400000000}')!;

void main() {
  group('CallQuality', () {
    test('appel propre : tout est vert, MOS ≥ 4', () {
      final c = _call();
      expect(c.lossPct, 0);
      expect(c.jitterMs, 10);
      expect(c.rttMs, 80);
      expect(c.mos!, greaterThanOrEqualTo(4.0));
      expect(c.status, HealthStatus.ok);
    });

    test('3 % de perte : perte dégradée', () {
      final c = _call(rxPkt: 970, rxLoss: 30);
      expect(c.lossPct, closeTo(3.0, 0.01));
      expect(c.lossStatus, HealthStatus.warning);
    });

    test('perte en émission rapportée par le correspondant prise en compte', () {
      final c = _call(txPkt: 1000, txLoss: 80);
      expect(c.lossPct, closeTo(8.0, 0.01));
      expect(c.lossStatus, HealthStatus.critical);
      expect(c.status, HealthStatus.critical);
    });

    test('RTT 400 ms : critique', () {
      expect(_call(rttUs: 400000).rttStatus, HealthStatus.critical);
    });

    test('sans RTCP (rtt = -1) : RTT non applicable, MOS calculée quand même', () {
      final c = _call(rttUs: -1);
      expect(c.rttMs, isNull);
      expect(c.rttStatus, HealthStatus.notApplicable);
      expect(c.mos, isNotNull);
    });

    test('JSON invalide ignoré', () {
      expect(CallQuality.tryParse('pas du json'), isNull);
    });
  });

  group('NetworkTestRules', () {
    test('seuils DNS, REGISTER et total', () {
      expect(NetworkTestRules.dns(120), HealthStatus.ok);
      expect(NetworkTestRules.dns(600), HealthStatus.warning);
      expect(NetworkTestRules.dns(1500), HealthStatus.critical);
      expect(NetworkTestRules.register(1500), HealthStatus.warning);
      expect(NetworkTestRules.total(3200), HealthStatus.critical);
    });

    test('code SIP lu en tête du message', () {
      expect(NetworkTestRules.sipCode('200 OK'), 200);
      expect(NetworkTestRules.sipCode('403 Registration failed'), 403);
      expect(NetworkTestRules.sipCode('0 Unregistered'), isNull);
    });
  });
}

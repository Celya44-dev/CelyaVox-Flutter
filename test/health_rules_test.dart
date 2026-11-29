import 'package:celyavox_flutter/health/health_model.dart';
import 'package:celyavox_flutter/health/health_rules.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _android({
  Map<String, dynamic> reception = const {},
  Map<String, dynamic> audio = const {},
  Map<String, dynamic> network = const {},
}) =>
    {
      'platform': 'android',
      'device': {'manufacturer': 'Google', 'model': 'Pixel', 'osVersion': '15'},
      'reception': {
        'playServicesStatus': 0,
        'pushTokenPresent': true,
        'notificationsEnabled': true,
        'callChannelImportance': 4,
        'fullScreenIntentAllowed': true,
        'canDrawOverlays': true,
        'selfManagedRole': 'held',
        'ignoringBatteryOptimizations': true,
        'backgroundRestricted': false,
        'oemBrand': null,
        'oemStepDone': false,
        ...reception,
      },
      'audio': {
        'micGranted': true,
        'ringerMode': 'normal',
        'dndAllowsCalls': true,
        'ringVolume': 5,
        'ringVolumeMax': 7,
        'readPhoneStateGranted': true,
        'callPhoneGranted': true,
        ...audio,
      },
      'network': {
        'airplaneMode': false,
        'transport': 'wifi',
        'validated': true,
        'vpn': false,
        'dataSaver': false,
        ...network,
      },
    };

const _local = HealthLocalData(
  sipUsername: '101',
  sipDomain: 'sip.example.com',
  currentToken: 'abcdefghijklmnopqrstuvwxyz',
  lastSentToken: 'abcdefghijklmnopqrstuvwxyz',
  lastRegistrationText: '200 OK',
);

HealthCheck _check(HealthSnapshot s, String id) => s.checks.firstWhere((c) => c.id == id);

void main() {
  test('Android sain : état global OK', () {
    final snap = HealthRules.build(_android(), _local);
    expect(snap.globalStatus, HealthStatus.ok);
  });

  test('notifications refusées : critique avec action', () {
    final snap = HealthRules.build(_android(reception: {'notificationsEnabled': false}), _local);
    final check = _check(snap, 'notifications');
    expect(check.status, HealthStatus.critical);
    expect(check.action, 'notifications');
    expect(snap.globalStatus, HealthStatus.critical);
  });

  test('jeton changé depuis le dernier envoi : dégradé', () {
    const local = HealthLocalData(
      sipUsername: '101',
      sipDomain: 'sip.example.com',
      currentToken: 'nouveau-jeton-1234567890',
      lastSentToken: 'ancien-jeton-1234567890',
    );
    final check = _check(HealthRules.build(_android(), local), 'token_sent');
    expect(check.status, HealthStatus.warning);
    expect(check.action, 'resend_token');
  });

  test('REGISTER 403 : critique ; 408 : dégradé', () {
    HealthCheck reg(String text) => _check(
          HealthRules.build(
            _android(),
            HealthLocalData(sipUsername: '101', sipDomain: 'd', lastRegistrationText: text),
          ),
          'registration',
        );
    expect(reg('403 Forbidden').status, HealthStatus.critical);
    expect(reg('408 Request Timeout').status, HealthStatus.warning);
    expect(reg('200 OK').status, HealthStatus.ok);
  });

  test('mode vibreur et canal d\'importance basse : dégradé', () {
    final snap = HealthRules.build(
      _android(audio: {'ringerMode': 'vibrate'}, reception: {'callChannelImportance': 3}),
      _local,
    );
    expect(_check(snap, 'ringer').status, HealthStatus.warning);
    expect(_check(snap, 'call_channel').status, HealthStatus.warning);
    expect(snap.globalStatus, HealthStatus.warning);
  });

  test('mode avion : critique, pas de contrôles réseau suivants', () {
    final snap = HealthRules.build(_android(network: {'airplaneMode': true}), _local);
    expect(_check(snap, 'connection').status, HealthStatus.critical);
    expect(snap.checks.where((c) => c.id == 'vpn'), isEmpty);
  });

  test('iOS : micro refusé critique, notifications refusées dégradées', () {
    final snap = HealthRules.build({
      'platform': 'ios',
      'device': {'manufacturer': 'Apple', 'model': 'iPhone15,2', 'osVersion': '18.1'},
      'reception': {'pushTokenPresent': true, 'notificationStatus': 'denied'},
      'audio': {'micStatus': 'denied'},
      'network': {'transport': 'cellular', 'validated': true, 'vpn': false, 'dataSaver': false},
    }, _local);
    expect(_check(snap, 'mic').status, HealthStatus.critical);
    expect(_check(snap, 'notifications').status, HealthStatus.warning);
    expect(snap.checks.where((c) => c.id == 'overlay'), isEmpty);
  });

  test('jeton affiché tronqué', () {
    final check = _check(HealthRules.build(_android(), _local), 'push_token');
    expect(check.rawValue, 'abcdef…uvwxyz');
  });
}

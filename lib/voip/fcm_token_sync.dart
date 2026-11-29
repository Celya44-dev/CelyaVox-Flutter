import 'dart:async';
import 'dart:io' show Platform;

import 'package:shared_preferences/shared_preferences.dart';

import '../api/celyavox_api.dart';
import '../health/health_store.dart';
import '../provisioning/provisioning_channel.dart';
import '../log/app_logger.dart';
import 'fcm_token_manager.dart';
import 'voip_events.dart';
import 'voip_engine.dart';

class FcmTokenSync {
  FcmTokenSync._();

  static final FcmTokenSync instance = FcmTokenSync._();

  static const _legacyLastTokenKey = 'fcm_token_last_sent';
  static const _legacyLastSentAtKey = 'fcm_token_last_sent_at';

  final _api = CelyaVoxApiClient();
  StreamSubscription<VoipEvent>? _sub;

  Future<void> init(VoipEngine engine) async {
    print('[FcmTokenSync.init] ===== START =====');
    print('[FcmTokenSync.init] Waiting 1 second for plugins to initialize...');
    try {
      // Wait for platform channels to be ready (increased delay)
      await Future.delayed(const Duration(milliseconds: 1000));
      print('[FcmTokenSync.init] 1 second delay completed');
      print('[FcmTokenSync.init] Calling SharedPreferences.getInstance()...');
      
      final prefs = await SharedPreferences.getInstance();
      print('[FcmTokenSync.init] ✅ SharedPreferences.getInstance() succeeded!');
      print('[FcmTokenSync.init] Removing legacy keys...');
      await prefs.remove(_legacyLastTokenKey);
      await prefs.remove(_legacyLastSentAtKey);
      await _maybeSendCachedToken();
      print('[FcmTokenSync.init] Setting up stream...');
      _sub ??= VoipEvents.stream.listen((event) {
        if (event is FcmTokenEvent) {
          _sendTokenIfNeeded(event.token);
        }
      });
      print('[FcmTokenSync.init] ===== SUCCESS =====');
    } catch (e) {
      print('[FcmTokenSync.init] ❌ ERROR: $e');
      print('[FcmTokenSync.init] ERROR type: ${e.runtimeType}');
      print('[FcmTokenSync.init] ERROR toString: ${e.toString()}');
      // Retry once after longer delay if it failed
      print('[FcmTokenSync.init] Retrying after 2 seconds...');
      await Future.delayed(const Duration(seconds: 2));
      try {
        print('[FcmTokenSync.init] 2 second delay completed');
        print('[FcmTokenSync.init] Calling SharedPreferences.getInstance() on retry...');
        final prefs = await SharedPreferences.getInstance();
        print('[FcmTokenSync.init] ✅ SharedPreferences.getInstance() succeeded on retry!');
        await prefs.remove(_legacyLastTokenKey);
        await prefs.remove(_legacyLastSentAtKey);
        await _maybeSendCachedToken();
        print('[FcmTokenSync.init] ===== RETRY SUCCESS =====');
      } catch (retryError) {
        print('[FcmTokenSync.init] ❌ Retry FAILED: $retryError');
        print('[FcmTokenSync.init] Retry ERROR type: ${retryError.runtimeType}');
        print('[FcmTokenSync.init] ===== FINAL FAILURE =====');
      }
    }
  }

  Future<void> syncCachedToken() async {
    await _maybeSendCachedToken();
  }

  Future<void> _maybeSendCachedToken() async {
    final token = await FcmTokenManager.instance.getToken();
    if (token == null || token.isEmpty) {
      await AppLogger.instance.log('FCM sync skipped: no cached token');
      return;
    }
    await _sendTokenIfNeeded(token);
  }

  Future<void> _sendTokenIfNeeded(String token) async {
    final domain = await ProvisioningChannel.getSipDomain();
    final apiKey = await ProvisioningChannel.getApiKey();
    if (domain == null || domain.isEmpty || apiKey == null || apiKey.isEmpty) {
      // Provisioning not ready; try again on next token event.
      await AppLogger.instance.log('FCM sync skipped: provisioning not ready');
      return;
    }

    await AppLogger.instance.log('FCM sync start: domain=$domain');

    final response = await _api.callProvisioned(
      apiClass: 'fcm',
      function: 'settoken',
      params: {
        'token_fcm': token,
        // Sur iOS, le jeton est un jeton PushKit (APNs VoIP), pas un jeton FCM :
        // le serveur doit envoyer le push via APNs (topic "<bundle id>.voip").
        if (Platform.isIOS) 'platform': 'ios',
        if (Platform.isIOS) 'push_type': 'apns_voip',
      },
      includeExtension: true,
    );

    if (response.isOk) {
      await AppLogger.instance.log('FCM sync OK');
      await HealthStore.instance.recordTokenSent(token);
    } else {
      await AppLogger.instance.log('FCM sync ERROR: ${response.message}');
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
  }
}
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import 'provisioning/provisioning_page.dart';
import 'provisioning/provisioning_state.dart';
import 'theme/theme_controller.dart';
import 'ui/dialpad_page.dart';
import 'log/app_logger.dart';
import 'voip/fcm_token_manager.dart';
import 'voip/fcm_token_sync.dart';
import 'voip/voip_engine.dart';

final VoipEngine voipEngine = const VoipEngine();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  print('[MAIN] Starting app...');

  // Wait for iOS platform channels to be registered by SceneDelegate
  // shared_preferences_foundation needs extra time to initialize
  if (Platform.isIOS) {
    await Future.delayed(const Duration(milliseconds: 2000));
    print('[MAIN] Platform channels initialization delay completed');
  }

  await AppLogger.instance.clearLogs();
  print('[MAIN] Logs cleared');

  await AppLogger.instance.init();
  print('[MAIN] Logger initialized');

  await AppLogger.instance.log('App start');
  print('[MAIN] App start logged');

  // L'interface s'affiche tout de suite : sinon, au décroché depuis l'écran natif
  // (app lancée à froid), l'utilisateur reste plusieurs secondes sur une page blanche
  // pendant les délais et l'appel réseau de l'initialisation FCM.
  print('[MAIN] Running app...');
  runApp(const VoipApp());

  unawaited(_initFcm());
}

Future<void> _initFcm() async {
  await FcmTokenManager.instance.init(voipEngine);
  print('[MAIN] FcmTokenManager initialized');

  await FcmTokenSync.instance.init(voipEngine);
  print('[MAIN] FcmTokenSync initialized');
}

class VoipApp extends StatefulWidget {
  const VoipApp({super.key});

  @override
  State<VoipApp> createState() => _VoipAppState();
}

class _VoipAppState extends State<VoipApp> with WidgetsBindingObserver {
  final ThemeController _themeController = ThemeController();

  @override
  void initState() {
    print('[VoipApp.initState] Starting initialization');
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    print('[VoipApp.initState] Observer added');
    
    FcmTokenSync.instance.syncCachedToken();
    print('[VoipApp.initState] FcmTokenSync synced');
    
    _themeController.load();
    print('[VoipApp.initState] ThemeController loaded');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      FcmTokenSync.instance.syncCachedToken();
      voipEngine.registerProvisioned();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      voipEngine.unregister();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _themeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    print('[VoipApp.build] Building UI');
    return ThemeControllerScope(
      controller: _themeController,
      child: AnimatedBuilder(
        animation: _themeController,
        builder: (context, _) {
          print('[VoipApp.builder] Building MaterialApp');
          return MaterialApp(
            title: 'VoIP Demo',
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: Colors.blue,
                brightness: Brightness.light,
              ),
              useMaterial3: true,
            ),
            darkTheme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: Colors.blue,
                brightness: Brightness.dark,
              ),
              useMaterial3: true,
            ),
            themeMode: _themeController.mode,
            home: FutureBuilder<bool>(
              future: ProvisioningState.isProvisioned(),
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Scaffold(
                    body: Center(child: CircularProgressIndicator()),
                  );
                }
                final isProvisioned = snapshot.data ?? false;
                return isProvisioned
                    ? DialpadPage(engine: voipEngine)
                    : const ProvisioningPage();
              },
            ),
          );
        },
      ),
    );
  }
}

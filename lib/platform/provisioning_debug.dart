import 'package:flutter/services.dart';

class ProvisioningDebug {
  static const platform = MethodChannel('com.celya.voip/provisioning_debug');

  static Stream<String> get logs {
    return EventChannel('com.celya.voip/provisioning_debug_logs')
        .receiveBroadcastStream()
        .cast<String>();
  }

  static Future<void> startListening() async {
    try {
      logs.listen((log) {
        print('[PROVISIONING_NATIVE] $log');
      });
    } catch (e) {
      print('[ProvisioningDebug] Error listening to logs: $e');
    }
  }
}

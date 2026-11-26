import 'package:flutter/services.dart';

class MicrophonePermission {
  static const platform = MethodChannel('com.celyavox/microphone_permission');

  static Future<bool> requestMicrophonePermission() async {
    try {
      print('[MicrophonePermission] Requesting microphone permission via native channel...');
      final bool result = await platform.invokeMethod('requestMicrophonePermission');
      print('[MicrophonePermission] Request result: $result');
      return result;
    } catch (e) {
      print('[MicrophonePermission] Error requesting permission: $e');
      return false;
    }
  }

  static Future<String> getMicrophonePermissionStatus() async {
    try {
      print('[MicrophonePermission] Checking microphone permission status...');
      final String status = await platform.invokeMethod('getMicrophonePermissionStatus');
      print('[MicrophonePermission] Status: $status');
      return status;
    } catch (e) {
      print('[MicrophonePermission] Error checking status: $e');
      return 'error';
    }
  }
}

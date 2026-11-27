import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class MicrophonePermission {
  // Canal natif implémenté uniquement côté iOS (SceneDelegate.swift).
  static const platform = MethodChannel('com.celyavox/microphone_permission');

  static Future<bool> requestMicrophonePermission() async {
    try {
      if (Platform.isAndroid) {
        print('[MicrophonePermission] Requesting microphone permission via permission_handler (Android)...');
        final status = await Permission.microphone.request();
        print('[MicrophonePermission] Request result: $status');
        return status.isGranted;
      }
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
      if (Platform.isAndroid) {
        final status = await Permission.microphone.status;
        print('[MicrophonePermission] Status: $status');
        return _statusToString(status);
      }
      print('[MicrophonePermission] Checking microphone permission status...');
      final String status = await platform.invokeMethod('getMicrophonePermissionStatus');
      print('[MicrophonePermission] Status: $status');
      return status;
    } catch (e) {
      print('[MicrophonePermission] Error checking status: $e');
      return 'error';
    }
  }

  static String _statusToString(PermissionStatus status) {
    if (status.isGranted || status.isLimited) return 'granted';
    if (status.isRestricted) return 'restricted';
    return 'denied';
  }
}

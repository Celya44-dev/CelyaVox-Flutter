import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class CameraPermission {
  // Canal natif implémenté uniquement côté iOS (SceneDelegate.swift).
  static const platform = MethodChannel('com.celyavox/camera_permission');

  static Future<bool> requestCameraPermission() async {
    try {
      if (Platform.isAndroid) {
        print('[CameraPermission] Requesting camera permission via permission_handler (Android)...');
        final status = await Permission.camera.request();
        print('[CameraPermission] Request result: $status');
        return status.isGranted;
      }
      print('[CameraPermission] Requesting camera permission via native channel...');
      final bool result = await platform.invokeMethod('requestCameraPermission');
      print('[CameraPermission] Request result: $result');
      return result;
    } catch (e) {
      print('[CameraPermission] Error requesting permission: $e');
      return false;
    }
  }

  static Future<String> getCameraPermissionStatus() async {
    try {
      if (Platform.isAndroid) {
        final status = await Permission.camera.status;
        print('[CameraPermission] Status: $status');
        return _statusToString(status);
      }
      print('[CameraPermission] Checking camera permission status...');
      final String status = await platform.invokeMethod('getCameraPermissionStatus');
      print('[CameraPermission] Status: $status');
      return status;
    } catch (e) {
      print('[CameraPermission] Error checking status: $e');
      return 'error';
    }
  }

  static String _statusToString(PermissionStatus status) {
    if (status.isGranted || status.isLimited) return 'granted';
    if (status.isRestricted) return 'restricted';
    return 'denied';
  }
}

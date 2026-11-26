import 'package:flutter/services.dart';

class CameraPermission {
  static const platform = MethodChannel('com.celyavox/camera_permission');

  static Future<bool> requestCameraPermission() async {
    try {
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
      print('[CameraPermission] Checking camera permission status...');
      final String status = await platform.invokeMethod('getCameraPermissionStatus');
      print('[CameraPermission] Status: $status');
      return status;
    } catch (e) {
      print('[CameraPermission] Error checking status: $e');
      return 'error';
    }
  }
}

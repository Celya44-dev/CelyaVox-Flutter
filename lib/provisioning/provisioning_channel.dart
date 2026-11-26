import 'package:flutter/services.dart';

class ProvisioningChannel {
  static const platform = MethodChannel('com.celya.voip/provisioning');

  static Future<void> startProvisioning(String url) async {
    try {
      await platform.invokeMethod('start', {'url': url});
    } catch (e) {
      print('[ProvisioningChannel] Error: $e');
      rethrow;
    }
  }

  static Future<String?> getSipUsername() async {
    try {
      return await platform.invokeMethod('getSipUsername');
    } catch (e) {
      print('[ProvisioningChannel] Error: $e');
      return null;
    }
  }

  static Future<String?> getSipDomain() async {
    try {
      return await platform.invokeMethod('getSipDomain');
    } catch (e) {
      print('[ProvisioningChannel] Error: $e');
      return null;
    }
  }

  static Future<String?> getApiKey() async {
    try {
      return await platform.invokeMethod('getApiKey');
    } catch (e) {
      print('[ProvisioningChannel] Error: $e');
      return null;
    }
  }

  static Future<Map<String, String>> getProvisioningDump() async {
    try {
      final result = await platform.invokeMethod('getProvisioningDump');
      if (result == null) return {};
      return Map<String, String>.from(result as Map);
    } catch (e) {
      print('[ProvisioningChannel] Error: $e');
      return {};
    }
  }

  static Future<String?> getApiPrefixe() async {
    try {
      return await platform.invokeMethod('getApiPrefixe');
    } catch (e) {
      print('[ProvisioningChannel] Error: $e');
      return null;
    }
  }

  static Future<void> resetProvisioning() async {
    try {
      await platform.invokeMethod('resetProvisioning');
    } catch (e) {
      print('[ProvisioningChannel] Error: $e');
      rethrow;
    }
  }
}

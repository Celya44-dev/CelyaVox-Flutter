import 'package:shared_preferences/shared_preferences.dart';

class ProvisioningState {
  static const String _provisionedKey = 'is_provisioned';

  ProvisioningState._();

  static Future<bool> isProvisioned() async {
    print('[ProvisioningState.isProvisioned] Checking...');
    try {
      // Wait for platform channels to be ready
      await Future.delayed(const Duration(milliseconds: 200));
      final prefs = await SharedPreferences.getInstance();
      final result = prefs.getBool(_provisionedKey) ?? false;
      print('[ProvisioningState.isProvisioned] Result: $result');
      return result;
    } catch (e) {
      print('[ProvisioningState.isProvisioned] ERROR: $e');
      return false;
    }
  }

  static Future<void> setProvisioned(bool value) async {
    try {
      await Future.delayed(const Duration(milliseconds: 100));
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_provisionedKey, value);
      print('[ProvisioningState.setProvisioned] Set to $value');
    } catch (e) {
      print('[ProvisioningState.setProvisioned] ERROR: $e');
    }
  }

  static Future<void> clear() async {
    try {
      await Future.delayed(const Duration(milliseconds: 100));
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_provisionedKey);
      print('[ProvisioningState.clear] Cleared');
    } catch (e) {
      print('[ProvisioningState.clear] ERROR: $e');
    }
  }
}

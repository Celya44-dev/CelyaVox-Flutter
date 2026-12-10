import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../health/health_page.dart';
import '../health/health_service.dart';
import '../log/app_logger.dart';
import '../provisioning/provisioning_channel.dart';
import '../provisioning/provisioning_page.dart';
import '../provisioning/provisioning_state.dart';
import '../support/report_mailer.dart';
import '../theme/theme_controller.dart';
import 'widgets/celya_widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _loadingDump = false;
  bool _resetting = false;
  bool _exportingLogs = false;

  Future<void> _exportLogs() async {
    if (_exportingLogs) return;
    setState(() => _exportingLogs = true);
    try {
      await AppLogger.instance.log('User requested log export');
      final file = await AppLogger.instance.getLogFile();
      if (!await file.exists()) {
        throw StateError('Log file missing: ${file.path}');
      }
      final dump = await ProvisioningChannel.getProvisioningDump();
      final dumpFile = await _writeProvisioningDump(dump);
      final paths = <String>[file.path];
      if (dumpFile != null) {
        paths.add(dumpFile.path);
      }
      final nativeLogs = await HealthService.instance.nativeLogFile();
      if (nativeLogs != null) paths.add(nativeLogs);
      await ReportMailer.send(
        subject: 'CelyaVox - Logs + Dump provisioning',
        body: 'Logs CelyaVox et dump provisioning en pièces jointes.',
        attachmentPaths: paths,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur export logs: $e')),
      );
    } finally {
      if (mounted) setState(() => _exportingLogs = false);
    }
  }

  Future<File?> _writeProvisioningDump(Map<String, String> dump) async {
    if (dump.isEmpty) return null;
    final entries = dump.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final text = entries
        .map((e) => '${e.key}: ${_maskForExport(e.key, e.value)}')
        .join('\n');
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/provisioning_dump.txt');
    await file.writeAsString(text);
    return file;
  }

  /// Export : le mot de passe SIP et la clé API restent en clair.
  String _maskForExport(String key, String value) {
    const maskedKeys = {'ldap_password', 'token_fcm', 'token'};
    if (!maskedKeys.contains(key)) return value;
    if (value.length <= 8) return '***';
    return '${value.substring(0, 4)}***${value.substring(value.length - 4)}';
  }

  /// Affichage à l'écran : le mot de passe SIP et la clé API sont masqués.
  String _maskForDisplay(String key, String value) {
    const hiddenKeys = {'sip_password', 'api_key'};
    if (!hiddenKeys.contains(key) || value.isEmpty) return value;
    return '••••••••';
  }

  Future<void> _showDump() async {
    setState(() => _loadingDump = true);
    try {
      final dump = await ProvisioningChannel.getProvisioningDump();
      if (!mounted) return;
      final entries = dump.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      final text = entries.isEmpty
          ? 'Aucune donnée de provisioning.'
          : entries
              .map((e) => '${e.key}: ${_maskForDisplay(e.key, e.value)}')
              .join('\n');
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Dump provisioning'),
          content: SingleChildScrollView(
            child: SelectableText(text),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Fermer'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur: $e')),
      );
    } finally {
      if (mounted) setState(() => _loadingDump = false);
    }
  }

  Future<void> _resetProvisioning() async {
    if (_resetting) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Réinitialiser le provisioning'),
        content: const Text(
          'Cette action supprimera les variables de provisioning. Continuer ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Confirmer'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _resetting = true);
    try {
      await ProvisioningChannel.resetProvisioning();
      await ProvisioningState.setProvisioned(false);
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const ProvisioningPage()),
        (_) => false,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur: $e')),
      );
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  Widget _progress() => const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );

  @override
  Widget build(BuildContext context) {
    final themeController = ThemeControllerScope.of(context);
    final error = Theme.of(context).colorScheme.error;
    return Scaffold(
      appBar: const CelyaAppBar(title: Text('Paramètres')),
      // Bord à bord : le bas de la liste ne passe pas sous la barre de navigation.
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const SectionHeader('Apparence'),
            Card(
              child: SwitchListTile(
                secondary: Icon(themeController.isDark
                    ? Icons.dark_mode
                    : Icons.light_mode),
                title: const Text('Thème sombre'),
                value: themeController.isDark,
                onChanged: (_) => themeController.toggle(),
              ),
            ),
            const SectionHeader('Diagnostic'),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.monitor_heart_outlined),
                    title: const Text('État de l\'application'),
                    subtitle:
                        const Text('Permissions, push, compte SIP et réseau'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const HealthPage()),
                    ),
                  ),
                  const Divider(indent: 16, endIndent: 16),
                  ListTile(
                    leading: const Icon(Icons.receipt_long),
                    title: const Text('Dump provisioning'),
                    subtitle: const Text('Afficher la configuration reçue'),
                    trailing: _loadingDump
                        ? _progress()
                        : const Icon(Icons.chevron_right),
                    onTap: _loadingDump ? null : _showDump,
                  ),
                  const Divider(indent: 16, endIndent: 16),
                  ListTile(
                    leading: const Icon(Icons.share),
                    title: const Text('Envoyer les logs'),
                    subtitle: const Text(
                        'Par mail : logs de l\'application et dump provisioning'),
                    trailing: _exportingLogs
                        ? _progress()
                        : const Icon(Icons.chevron_right),
                    onTap: _exportingLogs ? null : _exportLogs,
                  ),
                ],
              ),
            ),
            const SectionHeader('Compte'),
            Card(
              child: ListTile(
                leading: Icon(Icons.restart_alt, color: error),
                title:
                    Text('Reset provisioning', style: TextStyle(color: error)),
                subtitle: const Text('Supprime la configuration du compte'),
                trailing: _resetting ? _progress() : null,
                onTap: _resetting ? null : _resetProvisioning,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

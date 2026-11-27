import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import '../ui/dialpad_page.dart';
import '../voip/voip_engine.dart';
import '../voip/fcm_token_sync.dart';
import 'provisioning_channel.dart';
import 'provisioning_state.dart';
import '../platform/camera_permission.dart';
import '../ui/widgets/celya_widgets.dart';

class ProvisioningPage extends StatefulWidget {
  const ProvisioningPage({super.key});

  @override
  State<ProvisioningPage> createState() => _ProvisioningPageState();
}

class _ProvisioningPageState extends State<ProvisioningPage> {
  final TextEditingController _urlController = TextEditingController();
  bool _isProvisioned = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final provisioned = await ProvisioningState.isProvisioned();
    if (mounted) {
      setState(() {
        _isProvisioned = provisioned;
      });
    }
  }

  Future<void> _submit() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      setState(() => _error = 'Provisioning URL is required');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      print('[ProvisioningPage._submit] Starting provisioning from: $url');
      await ProvisioningChannel.startProvisioning(url);
      print('[ProvisioningPage._submit] ✓ Provisioning completed');
      
      await ProvisioningState.setProvisioned(true);
      await FcmTokenSync.instance.syncCachedToken();
      if (!mounted) return;
      setState(() {
        _isProvisioned = true;
      });
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => DialpadPage(engine: const VoipEngine()),
        ),
        (_) => false,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
        });
      }
    }
  }

  Future<void> _scanQr() async {
    if (_submitting) return;
    
    try {
      print('[ProvisioningPage._scanQr] ===== START SCAN QR (NATIVE HANDLER) =====');
      
      // Use native iOS handler instead of permission_handler plugin
      print('[ProvisioningPage._scanQr] Requesting camera permission via native iOS handler...');
      final granted = await CameraPermission.requestCameraPermission();
      
      print('[ProvisioningPage._scanQr] Camera permission result: $granted');
      
      if (!granted) {
        print('[ProvisioningPage._scanQr] ❌ Camera permission denied');
        if (mounted) {
          showDialog(
            context: context,
            builder: (dialogContext) {
              return AlertDialog(
                title: const Text('Camera Permission Required'),
                content: const Text('Please enable camera access in Settings > Celyavox Flutter > Camera'),
                actions: [
                  TextButton(
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      print('[ProvisioningPage._scanQr] Opening app settings');
                      openAppSettings();
                    },
                    child: const Text('Open Settings'),
                  ),
                ],
              );
            },
          );
        }
        return;
      }
      
      print('[ProvisioningPage._scanQr] ✅ Camera permission granted, opening scanner...');
      
      bool didScan = false;
      final scannedValue = await showDialog<String>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) {
          return AlertDialog(
            contentPadding: EdgeInsets.zero,
            content: SizedBox(
              width: 320,
              height: 420,
              child: Stack(
                children: [
                  MobileScanner(
                    onDetect: (capture) {
                      if (didScan) return;
                      final barcode = capture.barcodes.firstOrNull;
                      final value = barcode?.rawValue?.trim();
                      if (value == null || value.isEmpty) {
                        return;
                      }
                      didScan = true;
                      Navigator.of(dialogContext).pop(value);
                    },
                  ),
                  Positioned(
                    top: 12,
                    right: 12,
                    child: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    final value = scannedValue?.trim();
    if (value == null || value.isEmpty) {
      return;
    }
    _urlController.text = value;
    await _submit();
    } catch (e) {
      print('[ProvisioningPage._scanQr] ERROR: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e')),
        );
      }
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isProvisioned) {
      return DialpadPage(engine: const VoipEngine());
    }

    return Scaffold(
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          // En-tête aux couleurs de l'écran d'appel natif
          CallGradientBackground(
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 40, 24, 48),
                child: Column(
                  children: [
                    const CallerAvatar(name: '', icon: Icons.call, size: 96),
                    const SizedBox(height: 20),
                    const Text(
                      'CelyaVox',
                      style: TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Configurez votre compte pour commencer',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 16),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton.icon(
                      onPressed: _submitting ? null : _scanQr,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Scanner un QR code'),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        const Expanded(child: Divider()),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            'ou',
                            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        ),
                        const Expanded(child: Divider()),
                      ],
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _urlController,
                      decoration: const InputDecoration(
                        labelText: 'Adresse de provisioning',
                        hintText: 'https://example.com/provisioning.xml',
                        prefixIcon: Icon(Icons.link),
                      ),
                      keyboardType: TextInputType.url,
                      autofillHints: const [AutofillHints.url],
                      onSubmitted: (_) => _submitting ? null : _submit(),
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          _error!,
                          style: TextStyle(color: Theme.of(context).colorScheme.error),
                        ),
                      ),
                    const SizedBox(height: 16),
                    OutlinedButton(
                      onPressed: _submitting ? null : _submit,
                      child: _submitting
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Valider'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

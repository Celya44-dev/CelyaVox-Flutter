import 'dart:async';

import 'package:flutter/material.dart';

import '../api/celyavox_api.dart';
import '../log/app_logger.dart';
import '../provisioning/provisioning_channel.dart';
import '../theme/app_theme.dart';
import '../voip/voip_engine.dart';
import 'widgets/celya_widgets.dart';

/// Transfert de l'appel en cours : saisie d'un numéro au clavier, ou recherche
/// d'un contact (API ldap/contacts dès 3 caractères).
///
/// Le transfert est demandé à l'IPBX en DTMF dans la communication active :
/// code `atxfer` du provisioning, puis le numéro de destination.
/// Renvoie le numéro transféré (via Navigator.pop) si le transfert a été envoyé.
class TransferPage extends StatefulWidget {
  const TransferPage({super.key, required this.engine, required this.callId});

  final VoipEngine engine;

  /// Numéro d'appel PJSIP ("0".."3") de la communication à transférer.
  final String callId;

  @override
  State<TransferPage> createState() => _TransferPageState();
}

class _TransferPageState extends State<TransferPage> {
  final TextEditingController _controller = TextEditingController();
  final CelyaVoxApiClient _apiClient = CelyaVoxApiClient();

  Timer? _searchDebounce;
  int _searchRequestId = 0;
  bool _isSearching = false;
  String? _searchError;
  List<Map<String, dynamic>> _results = const [];
  bool _isTransferring = false;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  String get _query => _controller.text.trim();

  /// Recherche de contact : au moins 3 caractères dont des lettres
  /// (une saisie purement numérique reste un numéro à composer).
  static bool _isContactQuery(String query) =>
      query.length >= 3 && RegExp(r'[^0-9+*#\s().\-]').hasMatch(query);

  /// Affiche la liste des contacts à la place du clavier.
  bool get _showResults => _isContactQuery(_query);

  // ---------------------------------------------------------------------------
  // Saisie
  // ---------------------------------------------------------------------------

  void _appendDigit(String digit) {
    _controller.text += digit;
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
    _onQueryChanged(_controller.text);
  }

  void _backspace() {
    final text = _controller.text;
    if (text.isEmpty) return;
    _controller.text = text.substring(0, text.length - 1);
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
    _onQueryChanged(_controller.text);
  }

  void _clear() {
    _controller.clear();
    _onQueryChanged('');
  }

  void _onQueryChanged(String value) {
    setState(() {}); // met à jour la croix d'effacement et le bouton
    _searchDebounce?.cancel();
    final query = value.trim();
    if (!_isContactQuery(query)) {
      _searchRequestId++; // ignore une réponse encore en vol
      setState(() {
        _isSearching = false;
        _searchError = null;
        _results = const [];
      });
      return;
    }
    _searchDebounce =
        Timer(const Duration(milliseconds: 300), () => _searchContacts(query));
  }

  Future<void> _searchContacts(String query) async {
    final requestId = ++_searchRequestId;
    setState(() {
      _isSearching = true;
      _searchError = null;
    });

    try {
      final response = await _apiClient.callProvisionedEndpoint(
        endpoint: 'ldap/contacts',
        params: {'sn': query},
        includeExtension: false,
      );
      if (!mounted || requestId != _searchRequestId) return;

      if (!response.isOk) {
        setState(() {
          _searchError =
              response.message.isEmpty ? 'Erreur API' : response.message;
          _results = const [];
          _isSearching = false;
        });
        return;
      }

      final contacts = <Map<String, dynamic>>[];
      final decoded = response.decodedData;
      if (decoded is List) {
        for (final item in decoded) {
          if (item is Map) {
            contacts.add(item.map((k, v) => MapEntry(k.toString(), v)));
          }
        }
      }
      setState(() {
        _results = contacts;
        _isSearching = false;
      });
    } catch (e) {
      if (!mounted || requestId != _searchRequestId) return;
      setState(() {
        _searchError = 'Erreur: $e';
        _results = const [];
        _isSearching = false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Transfert
  // ---------------------------------------------------------------------------

  /// Ne garde que les caractères qu'un DTMF peut transporter ; "+" initial → "00".
  static String _toDtmf(String raw) {
    var value = raw.trim();
    if (value.startsWith('+')) value = '00${value.substring(1)}';
    return value.toUpperCase().replaceAll(RegExp(r'[^0-9*#A-D]'), '');
  }

  /// Code de transfert assisté lu dans le provisioning (clé `atxfer`).
  static Future<String> _loadTransferCode() async {
    final dump = await ProvisioningChannel.getProvisioningDump();
    for (final entry in dump.entries) {
      if (entry.key.trim().toLowerCase() == 'atxfer') return entry.value.trim();
    }
    return '';
  }

  Future<void> _transfer(String rawNumber) async {
    if (_isTransferring) return;
    final number = _toDtmf(rawNumber);
    if (number.isEmpty) {
      _showMessage('Saisissez un numéro ou choisissez un contact.');
      return;
    }

    setState(() => _isTransferring = true);
    try {
      final code = _toDtmf(await _loadTransferCode());
      if (code.isEmpty) {
        _showMessage('Code de transfert (atxfer) absent du provisioning.');
        return;
      }
      AppLogger.instance.log(
          '>>> Transfert callId=${widget.callId}: code=$code, destination=$number');
      // Code de transfert et numéro envoyés d'une traite, sans délai entre les deux.
      await widget.engine.sendDtmf(widget.callId, '$code$number');
      if (!mounted) return;
      Navigator.of(context).pop(number);
    } catch (e) {
      AppLogger.instance.log('>>> Transfert échoué: $e');
      _showMessage('Transfert échoué: $e');
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: CallGradientBackground(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
            child: Column(
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                      tooltip: 'Retour à l’appel',
                      onPressed: _isTransferring
                          ? null
                          : () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      'Transférer l’appel',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _buildInput(),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: _showResults
                        ? _buildResults()
                        : _TransferKeypad(
                            key: const ValueKey('keypad'),
                            onDigit: _appendDigit,
                            onBackspace: _backspace,
                            onTransfer: _isTransferring
                                ? null
                                : () => _transfer(_controller.text),
                            transferring: _isTransferring,
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInput() {
    return TextField(
      controller: _controller,
      onChanged: _onQueryChanged,
      enabled: !_isTransferring,
      textAlign: TextAlign.center,
      style: const TextStyle(
          color: Colors.white, fontSize: 26, fontWeight: FontWeight.w500),
      cursorColor: Colors.white,
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'Numéro ou nom',
        hintStyle:
            TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 20),
        filled: true,
        fillColor: Colors.white.withValues(alpha: 0.1),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        prefixIcon: const SizedBox(width: 48),
        suffixIcon: _controller.text.isEmpty
            ? const SizedBox(width: 48)
            : IconButton(
                icon: Icon(Icons.close,
                    color: Colors.white.withValues(alpha: 0.8)),
                tooltip: 'Effacer',
                onPressed: _isTransferring ? null : _clear,
              ),
      ),
    );
  }

  Widget _buildResults() {
    final Widget content;
    if (_isSearching && _results.isEmpty) {
      content =
          const Center(child: CircularProgressIndicator(color: Colors.white));
    } else if (_searchError != null) {
      content = _message(_searchError!);
    } else if (_results.isEmpty) {
      content = _message('Aucun contact');
    } else {
      content = ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: _results.length,
        separatorBuilder: (_, __) =>
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.12)),
        itemBuilder: (context, index) => _buildContactTile(_results[index]),
      );
    }
    return Column(
      key: const ValueKey('results'),
      children: [
        if (_isSearching && _results.isNotEmpty)
          const LinearProgressIndicator(
              minHeight: 2,
              color: Colors.white,
              backgroundColor: Colors.transparent),
        Expanded(child: content),
      ],
    );
  }

  Widget _message(String text) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
              color: Colors.white.withValues(alpha: 0.75), fontSize: 15),
        ),
      ),
    );
  }

  Widget _buildContactTile(Map<String, dynamic> contact) {
    final name = contact['name']?.toString().trim() ?? '';
    final number = contact['telephoneNumber']?.toString().trim() ?? '';
    final ou = contact['ou']?.toString().trim() ?? '';
    final subtitle =
        [if (ou.isNotEmpty) ou, if (number.isNotEmpty) number].join('\n');
    final canTransfer = number.isNotEmpty && !_isTransferring;

    return ListTile(
      leading: ListAvatar(name: name),
      title: Text(
        name.isEmpty ? 'Sans nom' : name,
        style:
            const TextStyle(color: Colors.white, fontWeight: FontWeight.w500),
      ),
      subtitle: subtitle.isEmpty
          ? null
          : Text(subtitle,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.7))),
      isThreeLine: ou.isNotEmpty && number.isNotEmpty,
      trailing: IconButton.filled(
        icon: const Icon(Icons.phone_forwarded),
        tooltip: 'Transférer',
        style: IconButton.styleFrom(
          backgroundColor: CelyaColors.of(context).accept,
          foregroundColor: Colors.white,
          disabledBackgroundColor: Colors.white.withValues(alpha: 0.14),
        ),
        onPressed: canTransfer ? () => _transfer(number) : null,
      ),
    );
  }
}

/// Clavier de numérotation avec, sur le côté, le bouton Transférer et l'effacement.
class _TransferKeypad extends StatelessWidget {
  const _TransferKeypad({
    super.key,
    required this.onDigit,
    required this.onBackspace,
    required this.onTransfer,
    required this.transferring,
  });

  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final VoidCallback? onTransfer;
  final bool transferring;

  @override
  Widget build(BuildContext context) {
    const digits = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'];
    const keySize = 68.0;
    const gap = 14.0;

    // scaleDown : le clavier se réduit si le clavier système réduit la place disponible.
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: keySize * 3 + gap * 2,
              child: GridView.count(
                crossAxisCount: 3,
                mainAxisSpacing: gap,
                crossAxisSpacing: gap,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (final digit in digits)
                    // Chiffre pris à l'appui : un onTap se perd en frappe rapide.
                    Listener(
                      onPointerDown: (_) => onDigit(digit),
                      child: Material(
                        color: Colors.white.withValues(alpha: 0.14),
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () {}, // effet visuel uniquement
                          child: Center(
                            child: Text(
                              digit,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 28,
                                  fontWeight: FontWeight.w500),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 20),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RoundCallButton(
                  icon: Icons.phone_forwarded,
                  color: CelyaColors.of(context).accept,
                  label: transferring ? 'Envoi…' : 'Transférer',
                  onPressed: onTransfer,
                ),
                const SizedBox(height: 28),
                IconButton(
                  icon: Icon(Icons.backspace_outlined,
                      color: Colors.white.withValues(alpha: 0.85)),
                  iconSize: 28,
                  tooltip: 'Effacer',
                  onPressed: transferring ? null : onBackspace,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

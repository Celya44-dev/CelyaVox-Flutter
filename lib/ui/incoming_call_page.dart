import 'dart:async';

import 'package:flutter/material.dart';

import '../contacts/saved_contacts_store.dart';
import '../log/app_logger.dart';
import '../voip/voip_engine.dart';
import '../voip/voip_events.dart';
import '../platform/microphone_permission.dart';
import '../theme/app_theme.dart';
import 'call_screens.dart';
import 'in_call_page.dart';
import 'widgets/celya_widgets.dart';

class IncomingCallPage extends StatefulWidget {
  const IncomingCallPage({
    super.key,
    required this.engine,
    required this.callId,
    required this.callerId,
    this.callerNumber = '',
  });

  final VoipEngine engine;

  /// Numéro d'appel PJSIP ("0".."3").
  final String callId;

  /// Appelant déjà mis en forme pour l'affichage (ex. "Jean (101)").
  final String callerId;

  /// Numéro seul, pour retrouver le contact enregistré.
  final String callerNumber;

  @override
  State<IncomingCallPage> createState() => _IncomingCallPageState();
}

class _IncomingCallPageState extends State<IncomingCallPage> {
  bool _isProcessing = false;
  /// true quand CETTE page a réservé l'écran d'appel (décroché ici).
  bool _claimedCallScreen = false;
  String? _savedContactName;
  StreamSubscription<VoipEvent>? _eventsSub;

  @override
  void initState() {
    super.initState();

    // Page empilée pendant que l'app était en arrière-plan et construite seulement au
    // retour au premier plan : si l'appel est déjà terminé (non décroché, rejeté depuis
    // la notification), ne pas sonner et fermer la page.
    if (!VoipEvents.isCallActive(widget.callId)) {
      AppLogger.instance.log('>>> IncomingCallPage: call ${widget.callId} already ended; closing without ringing');
      WidgetsBinding.instance.addPostFrameCallback((_) => _closeThisPage());
      return;
    }

    _startRinging();
    _loadSavedContact();
    _listenCallEvents();
  }

  @override
  void dispose() {
    _eventsSub?.cancel();
    _stopRinging();
    super.dispose();
  }

  void _startRinging() {
    widget.engine.startInAppRinging();
  }

  void _stopRinging() {
    widget.engine.stopInAppRinging();
  }

  String _displayNumber(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    final atIndex = value.indexOf('@');
    return atIndex > 0 ? value.substring(0, atIndex) : value;
  }

  Future<void> _loadSavedContact() async {
    // callerId est mis en forme ("Jean (101)") : on cherche avec le numéro seul.
    final number = widget.callerNumber.isNotEmpty
        ? widget.callerNumber
        : _displayNumber(widget.callerId);
    if (number.isEmpty) return;
    try {
      final saved = await SavedContactsStore.load();
      if (!mounted) return;
      final match = saved.firstWhere(
        (contact) => contact.number.trim() == number,
        orElse: () => const SavedContact(name: '', number: '', ou: ''),
      );
      if (match.number.isNotEmpty) {
        setState(() => _savedContactName = match.name.trim().isEmpty ? null : match.name.trim());
      }
    } catch (_) {
      // Ignore lookup errors.
    }
  }

  void _listenCallEvents() {
    _eventsSub = VoipEvents.stream.listen((event) {
      if (event is CallEndedEvent && event.callId == widget.callId) {
        AppLogger.instance.log('>>> IncomingCallPage.CallEndedEvent: Stopping ringing and closing page for callId=${event.callId}');
        _stopRinging();
        _closeThisPage();
      } else if (event is CallConnectedEvent &&
          event.callId == widget.callId &&
          !_claimedCallScreen) {
        // Décroché ailleurs (CallActivity, notification Android, CallKit) :
        // l'écran d'appel est ouvert par le Dialpad, cette page n'a plus lieu d'être.
        AppLogger.instance.log('>>> IncomingCallPage: call ${event.callId} answered elsewhere, closing');
        _stopRinging();
        _closeThisPage();
      }
    });
  }

  /// Retire CETTE page de la pile, même si une autre page a été ouverte par-dessus
  /// (Navigator.pop() fermerait la page du dessus, par ex. l'écran d'appel).
  void _closeThisPage() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    try {
      if (route.isCurrent) {
        Navigator.of(context).pop();
      } else {
        Navigator.of(context).removeRoute(route);
      }
    } catch (e) {
      AppLogger.instance.log('>>> IncomingCallPage: Error closing page: $e');
    }
  }

  Future<bool> _ensureMicPermission() async {
    final granted = await MicrophonePermission.requestMicrophonePermission();
    if (!mounted) return false;
    if (!granted) {
      _showMessage('Permission micro refusée. L’appel audio ne pourra pas démarrer.');
      return false;
    }
    try {
      await widget.engine.refreshAudio();
    } catch (_) {
      _showMessage('Audio non initialisé. Redémarrez l’application.');
    }
    return true;
  }

  Future<void> _accept() async {
    setState(() => _isProcessing = true);

    try {
      final ok = await _ensureMicPermission();
      if (!ok) return;
      _stopRinging();
      // Réserve l'écran d'appel AVANT de décrocher : le Dialpad, qui reçoit aussi
      // call_connected, n'ouvrira pas un second écran pour cet appel.
      _claimedCallScreen = CallScreens.claim(widget.callId);
      await widget.engine.acceptCall(widget.callId);
      if (!mounted) return;
      if (!_claimedCallScreen) {
        // Écran déjà ouvert ailleurs : on ferme simplement cette page.
        _closeThisPage();
        return;
      }
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => InCallPage(
            engine: widget.engine,
            callId: widget.callId,
            callerId: widget.callerId,
            callerNumber: widget.callerNumber,
          ),
        ),
      );
    } catch (e) {
      if (_claimedCallScreen) {
        CallScreens.release(widget.callId);
        _claimedCallScreen = false;
      }
      _showMessage('Erreur: $e');
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  Future<void> _decline() async {
    setState(() => _isProcessing = true);
    try {
      _stopRinging();
      await widget.engine.hangupCall(widget.callId);
      _closeThisPage();
    } catch (e) {
      _showMessage('Erreur: $e');
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  @override
  Widget build(BuildContext context) {
    // callerId est déjà mis en forme côté natif ("Jean (101)") : même découpage que l'écran natif.
    final (name, number) = splitCaller(widget.callerId);
    final colors = CelyaColors.of(context);

    return Scaffold(
      body: CallGradientBackground(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
            child: Column(
              children: [
                Text(
                  'Appel entrant · CelyaVox',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.75),
                    fontSize: 15,
                    letterSpacing: 0.6,
                  ),
                ),
                Expanded(
                  child: CallerHeader(
                    name: name,
                    number: number,
                    savedContactName: _savedContactName,
                    pulsing: true,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      RoundCallButton(
                        icon: Icons.call_end,
                        color: colors.decline,
                        label: 'Refuser',
                        onPressed: _isProcessing ? null : _decline,
                      ),
                      RoundCallButton(
                        icon: Icons.call,
                        color: colors.accept,
                        label: 'Répondre',
                        onPressed: _isProcessing ? null : _accept,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

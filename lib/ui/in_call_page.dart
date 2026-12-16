import 'dart:async';

import 'package:flutter/material.dart';

import '../contacts/saved_contacts_store.dart';
import '../log/app_logger.dart';
import '../voip/voip_engine.dart';
import '../voip/voip_events.dart';
import '../platform/microphone_permission.dart';
import '../theme/app_theme.dart';
import 'call_screens.dart';
import 'dialpad_page.dart';
import 'transfer_page.dart';
import 'widgets/celya_widgets.dart';

class InCallPage extends StatefulWidget {
  const InCallPage({
    super.key,
    required this.engine,
    required this.callId,
    this.callerId = '',
    this.callerNumber = '',
    this.isOutgoing = false,
  });

  final VoipEngine engine;

  /// Numéro d'appel PJSIP ("0".."3") : sert à raccrocher, DTMF, et à filtrer les évènements.
  final String callId;

  /// Appelant déjà mis en forme pour l'affichage (ex. "Jean (101)"), ou numéro composé.
  final String callerId;

  /// Numéro seul, pour retrouver le contact enregistré.
  final String callerNumber;

  /// Appel sortant : seul cas où l'on joue la tonalité de retour d'appel.
  final bool isOutgoing;

  @override
  State<InCallPage> createState() => _InCallPageState();
}

class _InCallPageState extends State<InCallPage> {
  bool _isHangingUp = false;
  bool _speakerOn = false;
  bool _bluetoothOn = false;
  bool _muted = false;
  bool _showDtmf = false;
  bool _bluetoothAvailable = false;
  String _bluetoothName = '';
  String _activeCallerId = '';
  String? _savedContactName;
  StreamSubscription<VoipEvent>? _eventsSub;
  /// Début de la communication (pour la durée affichée), null tant que non connecté.
  DateTime? _connectedAt;
  Timer? _durationTimer;

  @override
  void initState() {
    super.initState();
    _activeCallerId = widget.callerId;
    // Page empilée pendant que l'app était en arrière-plan (ex. décroché puis raccroché à
    // l'oreillette, téléphone en veille) : elle n'est construite qu'au retour au premier
    // plan et n'a pas écouté le call_ended. Appel déjà terminé : retour au clavier.
    // (Appel sortant exclu : la page peut s'ouvrir avant le premier évènement de l'appel.)
    if (!widget.isOutgoing && !VoipEvents.isCallActive(widget.callId)) {
      AppLogger.instance.log('>>> InCallPage: call ${widget.callId} already ended; back to dialpad');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => DialpadPage(engine: widget.engine)),
          (_) => false,
        );
      });
      return;
    }
    // Appel entrant : cette page s'ouvre une fois décroché, l'appel est déjà connecté.
    if (!widget.isOutgoing) _startDuration();
    // Si l'écran a été ouvert sans réservation (ex. chemin non prévu), on réserve quand même.
    CallScreens.claim(widget.callId);
    AppLogger.instance.log('>>> InCallPage.initState: callId=${widget.callId}, callerId=${widget.callerId}, outgoing=${widget.isOutgoing}');
    _ensureMicPermission();
    _loadBluetoothAvailability();
    _loadSavedContact();
    _listenCallUpdates();
  }

  void _startDuration() {
    if (_connectedAt != null) return;
    _connectedAt = DateTime.now();
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    _eventsSub?.cancel();
    _stopRinging();
    CallScreens.release(widget.callId);
    super.dispose();
  }

  Future<void> _ensureMicPermission() async {
    final granted = await MicrophonePermission.requestMicrophonePermission();
    if (!mounted) return;
    if (!granted) {
      _showMessage('Permission micro refusée. L’appel audio ne pourra pas démarrer.');
      return;
    }
    try {
      await widget.engine.refreshAudio();
    } catch (_) {
      _showMessage('Audio non initialisé. Redémarrez l’application.');
    }
  }

  Future<void> _loadBluetoothAvailability() async {
    try {
      final available = await widget.engine.isBluetoothAvailable();
      if (mounted) {
        setState(() {
          _bluetoothAvailable = available;
          // Au début de l'appel, le natif route l'audio vers le casque Bluetooth s'il est connecté.
          _bluetoothOn = available && !_speakerOn;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _bluetoothAvailable = false);
    }
  }

  Future<void> _loadSavedContact() async {
    final number = widget.callerNumber.isNotEmpty
        ? widget.callerNumber
        : _displayNumber(_activeCallerId);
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

  String _displayNumber(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    final atIndex = value.indexOf('@');
    return atIndex > 0 ? value.substring(0, atIndex) : value;
  }

  void _listenCallUpdates() {
    _eventsSub = VoipEvents.stream.listen((event) {
      // N'écouter que les évènements de CET appel (un 2e appel peut sonner ou se terminer en parallèle).
      final eventCallId = switch (event) {
        CallRingingEvent e => e.callId,
        CallConnectedEvent e => e.callId,
        CallEndedEvent e => e.callId,
        OutgoingCallEvent e => e.callId,
        _ => null,
      };
      if (eventCallId != null && eventCallId != widget.callId) {
        AppLogger.instance.log('>>> InCallPage(${widget.callId}): ignoring ${event.runtimeType} for callId=$eventCallId');
        return;
      }

      if (event is CallRingingEvent) {
        // L'appelé sonne : tonalité de retour d'appel, uniquement pour un appel sortant.
        if (mounted && widget.isOutgoing) {
          AppLogger.instance.log('>>> InCallPage.CallRingingEvent: starting ringback tone for callId=${event.callId}');
          _startRinging(isOutgoing: true);
        }
      } else if (event is CallConnectedEvent) {
        // Call is connected, stop the ringing/ringback tone
        _stopRinging();
        AppLogger.instance.log('>>> InCallPage.CallConnectedEvent: callId=${event.callId}, callerId=${event.callerId}');
        if (mounted) {
          setState(() {
            _startDuration();
            // Only update callerId if the event has one, preserve the initial value if empty
            if (event.callerId.isNotEmpty) {
              _activeCallerId = event.callerId;
              AppLogger.instance.log('>>> InCallPage.state updated callerId: _activeCallerId=$_activeCallerId');
            } else {
              AppLogger.instance.log('>>> InCallPage.CallConnectedEvent has empty callerId, keeping initial: $_activeCallerId');
            }
          });
        }
      } else if (event is CallEndedEvent) {
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (_) => DialpadPage(engine: widget.engine),
          ),
          (_) => false,
        );
      } else if (event is BluetoothAvailabilityEvent) {
        if (!mounted) return;
        setState(() {
          _bluetoothAvailable = event.available;
          _bluetoothName = event.name;
          if (!event.available) {
            _bluetoothOn = false;
          }
        });
      }
    });
  }

  Future<void> _toggleSpeaker() async {
    final next = !_speakerOn;
    setState(() => _speakerOn = next);
    try {
      if (next && _bluetoothOn) {
        setState(() => _bluetoothOn = false);
        await widget.engine.setBluetooth(false);
      }
      await widget.engine.setSpeakerphone(next);
    } catch (e) {
      _showMessage('Erreur audio: $e');
    }
  }

  Future<void> _toggleBluetooth() async {
    if (!_bluetoothAvailable) return;
    final next = !_bluetoothOn;
    setState(() => _bluetoothOn = next);
    try {
      if (next && _speakerOn) {
        setState(() => _speakerOn = false);
        await widget.engine.setSpeakerphone(false);
      }
      await widget.engine.setBluetooth(next);
    } catch (e) {
      _showMessage('Erreur Bluetooth: $e');
    }
  }

  Future<void> _toggleMute() async {
    final next = !_muted;
    setState(() => _muted = next);
    try {
      await widget.engine.setMuted(next);
    } catch (e) {
      _showMessage('Erreur micro: $e');
    }
  }

  Future<void> _sendDtmf(String digit) async {
    if (widget.callId.isEmpty) {
      _showMessage('CallId indisponible');
      return;
    }
    try {
      await widget.engine.sendDtmf(widget.callId, digit);
    } catch (e) {
      _showMessage('DTMF échoué: $e');
    }
  }

  Future<void> _hangup() async {
    setState(() => _isHangingUp = true);
    try {
      await widget.engine.hangupCall(widget.callId);
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => DialpadPage(engine: widget.engine),
        ),
        (_) => false,
      );
    } catch (e) {
      _showMessage('Erreur: $e');
    } finally {
      if (mounted) {
        setState(() => _isHangingUp = false);
      }
    }
  }

  Future<void> _startRinging({bool isOutgoing = false}) async {
    try {
      await widget.engine.startInAppRinging(isOutgoing: isOutgoing);
    } catch (e) {
      AppLogger.instance.log('Erreur démarrage ringtone: $e');
    }
  }

  Future<void> _stopRinging() async {
    try {
      await widget.engine.stopInAppRinging();
    } catch (e) {
      AppLogger.instance.log('Erreur arrêt ringtone: $e');
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  /// Ligne d'état sous l'appelant : durée une fois connecté, sinon "Appel…".
  String get _statusText {
    final start = _connectedAt;
    if (start == null) return widget.isOutgoing ? 'Appel en cours…' : 'Connexion…';
    final elapsed = DateTime.now().difference(start);
    final h = elapsed.inHours;
    final m = (elapsed.inMinutes % 60).toString().padLeft(2, '0');
    final s = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    // callerId est déjà mis en forme côté natif ("Jean (101)") : même découpage que l'écran natif.
    final (name, number) = splitCaller(_activeCallerId, fallback: 'Appel en cours');
    final colors = CelyaColors.of(context);

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: CallGradientBackground(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
              child: Column(
                children: [
                  Text(
                    'Appel en cours · CelyaVox',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.75),
                      fontSize: 15,
                      letterSpacing: 0.6,
                    ),
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: _showDtmf
                          ? _DtmfPad(key: const ValueKey('dtmf'), onDigit: _sendDtmf)
                          : CallerHeader(
                              key: const ValueKey('caller'),
                              name: name,
                              number: number,
                              savedContactName: _savedContactName,
                              status: _statusText,
                            ),
                    ),
                  ),
                  _buildControls(),
                  const SizedBox(height: 36),
                  RoundCallButton(
                    icon: Icons.call_end,
                    color: colors.decline,
                    label: _isHangingUp ? 'Raccrochage…' : 'Raccrocher',
                    onPressed: _isHangingUp ? null : _hangup,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildControls() {
    final bluetoothLabel = _bluetoothOn && _bluetoothName.isNotEmpty ? _bluetoothName : 'Bluetooth';
    final controls = _controls(bluetoothLabel);
    // 5 commandes : 3 sur la 1re ligne, 2 centrées sur la 2e (même largeur de colonne).
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final control in controls.take(3)) Expanded(flex: 2, child: control),
          ],
        ),
        const SizedBox(height: 20),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Spacer(),
            for (final control in controls.skip(3)) Expanded(flex: 2, child: control),
            const Spacer(),
          ],
        ),
      ],
    );
  }

  Future<void> _openTransfer() async {
    if (widget.callId.isEmpty) {
      _showMessage('CallId indisponible');
      return;
    }
    if (_showDtmf) setState(() => _showDtmf = false);
    final number = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => TransferPage(engine: widget.engine, callId: widget.callId),
      ),
    );
    if (!mounted || number == null) return;
    _showMessage('Transfert vers $number demandé. Raccrochez pour le finaliser.');
  }

  List<Widget> _controls(String bluetoothLabel) {
    return [
        CallControlButton(
          icon: _muted ? Icons.mic_off : Icons.mic_none,
          label: _muted ? 'Muet' : 'Micro',
          active: _muted,
          onPressed: _toggleMute,
        ),
        CallControlButton(
          icon: Icons.dialpad,
          label: _showDtmf ? 'Masquer' : 'Clavier',
          active: _showDtmf,
          onPressed: () => setState(() => _showDtmf = !_showDtmf),
        ),
        CallControlButton(
          icon: Icons.volume_up,
          label: 'Haut-parleur',
          active: _speakerOn,
          onPressed: _toggleSpeaker,
        ),
        CallControlButton(
          icon: Icons.bluetooth_audio,
          label: bluetoothLabel,
          active: _bluetoothOn,
          onPressed: _bluetoothAvailable ? _toggleBluetooth : null,
        ),
        CallControlButton(
          icon: Icons.phone_forwarded,
          label: 'Transfert',
          // Transfert possible une fois la communication établie.
          onPressed: _connectedAt == null ? null : _openTransfer,
        ),
    ];
  }
}

/// Clavier DTMF pendant l'appel, touches translucides sur le dégradé.
class _DtmfPad extends StatelessWidget {
  const _DtmfPad({super.key, required this.onDigit});

  final ValueChanged<String> onDigit;

  @override
  Widget build(BuildContext context) {
    const digits = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'];
    return Center(
      child: SizedBox(
        width: 270,
        child: GridView.count(
          crossAxisCount: 3,
          mainAxisSpacing: 14,
          crossAxisSpacing: 14,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (final digit in digits)
              // DTMF envoyé à l'appui : un onTap se perd en frappe rapide.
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
                        style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

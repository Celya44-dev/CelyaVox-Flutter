import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/services.dart';

const EventChannel _eventChannel = EventChannel('voip_events');

/// Base class for all VoIP platform events.
sealed class VoipEvent {
  const VoipEvent();

  static VoipEvent fromMap(Map<dynamic, dynamic> map) {
    final type = map['type'] as String?;
    switch (type) {
      case 'incoming_call':
        final callId = map['callId'] as String? ?? '';
        final callerId = map['callerId'] as String? ?? '';
        developer.log('INCOMING_CALL: callId=$callId, callerId=$callerId', name: 'VoipEvents');
        return IncomingCallEvent(
          callId: callId,
          callerId: callerId,
          callerName: map['callerName'] as String? ?? '',
          callerNumber: map['callerNumber'] as String? ?? '',
          sipCallId: map['sipCallId'] as String? ?? '',
          pushCallId: map['pushCallId'] as String? ?? '',
        );
      case 'registration':
        return RegistrationEvent(
          statusText: map['message'] as String? ?? '',
        );
      case 'call_connected':
        return CallConnectedEvent(
          callId: map['callId'] as String? ?? '',
          callerId: map['callerId'] as String? ?? '',
          callerName: map['callerName'] as String? ?? '',
          callerNumber: map['callerNumber'] as String? ?? '',
          sipCallId: map['sipCallId'] as String? ?? '',
          pushCallId: map['pushCallId'] as String? ?? '',
        );
      case 'outgoing_call':
        return OutgoingCallEvent(
          callId: map['callId'] as String? ?? '',
        );
      case 'system_outgoing_call':
        return SystemOutgoingCallEvent(
          callId: map['callId'] as String? ?? '',
          callerNumber: map['callerNumber'] as String? ?? '',
        );
      case 'call_ringing':
        return CallRingingEvent(
          callId: map['callId'] as String? ?? '',
        );
      case 'call_ended':
        return CallEndedEvent(
          callId: map['callId'] as String? ?? '',
          reason: map['reason'] as String?,
        );
      case 'bluetooth_available':
        return BluetoothAvailabilityEvent(
          available: map['available'] as bool? ?? false,
          name: map['name'] as String? ?? '',
        );
      case 'fcm_token':
        return FcmTokenEvent(
          token: map['token'] as String? ?? '',
          updatedAt: map['updatedAt'] as int? ?? 0,
        );
      case 'navigate_to_call_history':
        return NavigateToCallHistoryEvent();
      case 'presence_state':
        return PresenceStateEvent(
          number: map['number'] as String? ?? '',
          state: map['state'] as String? ?? 'offline',
        );
      default:
        throw PlatformException(
          code: 'UNKNOWN_EVENT',
          message: 'Unknown VoIP event type: $type',
        );
    }
  }
}

/// Identifiants utilisés dans les évènements d'appel :
/// - [callId] : numéro d'appel PJSIP ("0".."3", réattribué en tourniquet).
///   C'est lui qu'on passe à acceptCall / hangupCall / sendDtmf.
/// - [sipCallId] : en-tête SIP Call-ID de l'INVITE (informatif).
/// - [pushCallId] : en-tête X-Push-Call-Id de l'INVITE, égal au "callId" du push
///   (vide si le serveur ne l'a pas ajouté).
/// - [callerId] : appelant déjà mis en forme pour l'affichage, ex. "Jean (101)".
/// - [callerName] / [callerNumber] : nom et numéro séparés (recherche de contact).
class IncomingCallEvent extends VoipEvent {
  final String callId;
  final String callerId;
  final String callerName;
  final String callerNumber;
  final String sipCallId;
  final String pushCallId;

  const IncomingCallEvent({
    required this.callId,
    required this.callerId,
    this.callerName = '',
    this.callerNumber = '',
    this.sipCallId = '',
    this.pushCallId = '',
  });
}

class CallConnectedEvent extends VoipEvent {
  final String callId;
  final String callerId;
  final String callerName;
  final String callerNumber;
  final String sipCallId;
  final String pushCallId;

  const CallConnectedEvent({
    required this.callId,
    required this.callerId,
    this.callerName = '',
    this.callerNumber = '',
    this.sipCallId = '',
    this.pushCallId = '',
  });
}

class OutgoingCallEvent extends VoipEvent {
  final String callId;

  const OutgoingCallEvent({required this.callId});
}

/// Appel sortant lancé par le système (iOS : rappel depuis le journal des appels ou
/// CarPlay), sans passer par le clavier de l'app.
class SystemOutgoingCallEvent extends VoipEvent {
  final String callId;
  final String callerNumber;

  const SystemOutgoingCallEvent({required this.callId, required this.callerNumber});
}

class CallRingingEvent extends VoipEvent {
  final String callId;

  const CallRingingEvent({required this.callId});
}

class CallEndedEvent extends VoipEvent {
  final String callId;
  final String? reason;

  const CallEndedEvent({required this.callId, this.reason});
}

class RegistrationEvent extends VoipEvent {
  final String statusText;

  const RegistrationEvent({required this.statusText});
}

class BluetoothAvailabilityEvent extends VoipEvent {
  final bool available;
  final String name;

  const BluetoothAvailabilityEvent({required this.available, required this.name});
}

class FcmTokenEvent extends VoipEvent {
  final String token;
  final int updatedAt;

  const FcmTokenEvent({required this.token, required this.updatedAt});
}

class NavigateToCallHistoryEvent extends VoipEvent {
  const NavigateToCallHistoryEvent();
}

class PresenceStateEvent extends VoipEvent {
  final String number;
  final String state; // 'available', 'busy', 'away', 'offline', etc.

  const PresenceStateEvent({required this.number, required this.state});
}

/// Exposes a broadcast stream of platform VoIP events.
class VoipEvents {
  VoipEvents._();

  static Stream<VoipEvent>? _cached;

  /// Appels (callId PJSIP) non terminés, d'après les évènements reçus.
  static final Set<String> _activeCallIds = <String>{};

  /// false si l'appel s'est déjà terminé. Une page empilée pendant que l'app est en
  /// arrière-plan n'est construite qu'au retour au premier plan : le call_ended a pu
  /// passer entre-temps sans qu'elle l'écoute.
  static bool isCallActive(String callId) => _activeCallIds.contains(callId);

  /// Au moins un appel non terminé (le test réseau est refusé pendant un appel).
  static bool get hasActiveCall => _activeCallIds.isNotEmpty;

  /// Derniers call_connected des appels en cours. Au décroché depuis l'écran natif
  /// (app lancée à froid), le natif rejoue call_connected dès le PREMIER abonné au
  /// flux, qui n'est pas forcément l'écran clavier : il le récupère ici à sa création.
  static final Map<String, CallConnectedEvent> _connected = <String, CallConnectedEvent>{};

  /// Un appel connecté, toujours en cours, pour lequel [isClaimed] est faux
  /// (aucun écran d'appel ouvert), ou null.
  static CallConnectedEvent? unclaimedConnectedCall(bool Function(String callId) isClaimed) {
    for (final event in _connected.values) {
      if (_activeCallIds.contains(event.callId) && !isClaimed(event.callId)) {
        return event;
      }
    }
    return null;
  }

  static VoipEvent _track(VoipEvent event) {
    // Opérations idempotentes : map() s'exécute une fois par abonné du flux broadcast.
    switch (event) {
      case IncomingCallEvent(:final callId):
      case OutgoingCallEvent(:final callId):
        if (callId.isNotEmpty) _activeCallIds.add(callId);
      case CallConnectedEvent(:final callId):
        if (callId.isNotEmpty) {
          _activeCallIds.add(callId);
          _connected[callId] = event;
        }
      case CallEndedEvent(:final callId):
        _activeCallIds.remove(callId);
        _connected.remove(callId);
      default:
        break;
    }
    return event;
  }

  static Stream<VoipEvent> get stream => _cached ??= _eventChannel
      .receiveBroadcastStream()
      .map((event) => _track(VoipEvent.fromMap(event as Map<dynamic, dynamic>)))
      .handleError((error) {
    // Propagate as PlatformException for consistency.
    if (error is PlatformException) throw error;
    throw PlatformException(code: 'VOIP_EVENT_ERROR', message: '$error');
  });
}

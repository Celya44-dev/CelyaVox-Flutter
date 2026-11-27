/// Garantit qu'un seul écran d'appel (InCallPage) est ouvert par appel.
///
/// Plusieurs endroits peuvent vouloir ouvrir l'écran d'appel pour le même
/// callId (Dialpad sur `call_connected`, IncomingCallPage après « Accepter »,
/// appel sortant). Le premier qui « réserve » le callId l'ouvre, les autres
/// s'abstiennent. La réservation est libérée à la fermeture de l'écran.
///
/// Les callId sont les numéros d'appel PJSIP ("0".."3"), réattribués en
/// tourniquet : il faut donc toujours libérer une réservation.
class CallScreens {
  CallScreens._();

  static final Set<String> _claimed = <String>{};

  /// Réserve l'écran d'appel pour [callId]. Retourne false s'il est déjà pris.
  static bool claim(String callId) {
    if (callId.isEmpty) return false;
    return _claimed.add(callId);
  }

  static void release(String callId) {
    _claimed.remove(callId);
  }

  static bool isClaimed(String callId) => _claimed.contains(callId);
}

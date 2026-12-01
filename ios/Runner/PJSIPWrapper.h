//
//  PJSIPWrapper.h
//  Runner
//
//  Objective-C header for PJSIP wrapper

#ifndef PJSIPWrapper_h
#define PJSIPWrapper_h

#ifdef __cplusplus
extern "C" {
#endif

// Initialization
int PJSIPInit(void);

// Account Registration
int PJSIPRegisterAccount(const char *username, const char *password, const char *domain, const char *proxy);

// Unregistration
int PJSIPUnregister(void);

// États d'appel remontés par PJSIPCallStateCallback
#define PJSIP_WRAPPER_CALL_RINGING      1   // CALLING / EARLY
#define PJSIP_WRAPPER_CALL_CONNECTED    2   // CONFIRMED
#define PJSIP_WRAPPER_CALL_DISCONNECTED 3

// Callbacks natifs (appelés depuis un thread PJSIP, pas le main thread).
// Les chaînes ne sont valides que pendant l'appel du callback : les copier immédiatement.
// status_code : dernier code SIP du REGISTER ; is_registered : 1 si un enregistrement est actif
typedef void (*PJSIPRegStateCallback)(int status_code, int is_registered);
// call_id : numéro d'appel PJSIP (0..max_calls-1, réattribué en tourniquet)
// remote_info : ex. "\"Jean\" <sip:101@domaine>"
// sip_call_id : en-tête SIP Call-ID de l'INVITE
// push_call_id : en-tête X-Push-Call-Id ajouté par le serveur (= "callId" du push), "" si absent
typedef void (*PJSIPIncomingCallCallback)(int call_id, const char *remote_info,
                                          const char *sip_call_id, const char *push_call_id);
typedef void (*PJSIPCallStateCallback)(int call_id, int state, int last_status, const char *last_status_text);
void PJSIPSetCallbacks(PJSIPRegStateCallback reg_cb,
                       PJSIPIncomingCallCallback incoming_cb,
                       PJSIPCallStateCallback call_state_cb);

// Qualité d'appel : JSON des statistiques RTP/RTCP, émis juste avant la destruction du flux
// audio (thread PJSIP ; la chaîne n'est valide que pendant l'appel du callback).
typedef void (*PJSIPCallQualityCallback)(const char *json);
void PJSIPSetCallQualityCallback(PJSIPCallQualityCallback cb);

// Nombre d'appels en cours (y compris en sonnerie / en établissement)
int PJSIPGetActiveCallCount(void);

// Raccroche / rejette avec un code SIP précis (ex. 486 Busy, 603 Decline)
int PJSIPHangupCallWithCode(int call_id, int code);

// Libère le périphérique audio (CallKit : session audio désactivée)
int PJSIPSetNoSoundDevice(void);

// Coupe (1) ou rétablit (0) le micro
int PJSIPSetMicMuted(int muted);

// Call Management
int PJSIPMakeCall(const char *number);
int PJSIPAcceptCall(int call_id);
int PJSIPHangupCall(int call_id);
int PJSIPSendDTMF(int call_id, const char *digits);

// Audio Management
int PJSIPRefreshAudio(void);
// Ferme puis rouvre le périphérique audio (activation de la session audio par CallKit).
int PJSIPRestartAudio(void);

// Cleanup
void PJSIPDestroy(void);

#ifdef __cplusplus
}
#endif

#endif /* PJSIPWrapper_h */

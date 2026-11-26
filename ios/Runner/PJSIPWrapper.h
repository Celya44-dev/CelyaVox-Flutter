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

// Call Management
int PJSIPMakeCall(const char *number);
int PJSIPAcceptCall(int call_id);
int PJSIPHangupCall(int call_id);
int PJSIPSendDTMF(int call_id, const char *digits);

// Audio Management
int PJSIPRefreshAudio(void);

// Cleanup
void PJSIPDestroy(void);

#ifdef __cplusplus
}
#endif

#endif /* PJSIPWrapper_h */

//
//  PJSIPWrapper.mm
//  Runner
//
//  Objective-C++ wrapper for PJSIP C/C++ API

#import "PJSIPWrapper.h"

// C headers for PJSIP
#include <pjlib.h>
#include <pjlib-util.h>
#include <pjnath.h>
#include <pjmedia.h>
#include <pjsip.h>
#include <pjsip_ua.h>
#include <pjsip_simple.h>
#include <pjsua.h>

// Forward declarations
static pj_caching_pool cp;

// Helper function to create pj_str from const char
static pj_str_t pj_cstr(const char *str) {
    pj_str_t pjstr;
    pjstr.ptr = (char*)str;
    pjstr.slen = (int)strlen(str);
    return pjstr;
}

// MARK: - Initialization

int PJSIPInit() {
    pj_status_t status;
    pjsua_config ua_cfg;
    pjsua_logging_config log_cfg;
    pjsua_media_config media_cfg;
    pjsua_transport_config transport_cfg;
    pjsua_transport_id transport_id;
    
    // Initialize caching pool
    pj_caching_pool_init(&cp, &pj_pool_factory_default_policy, 0);
    
    // Initialize pjsua library
    status = pjsua_create();
    if (status != PJ_SUCCESS) {
        return status;
    }
    
    // Default logging config
    pjsua_logging_config_default(&log_cfg);
    log_cfg.console_level = 4;
    
    // Default media config
    pjsua_media_config_default(&media_cfg);
    
    // Default UA config
    pjsua_config_default(&ua_cfg);
    ua_cfg.max_calls = 4;
    ua_cfg.thread_cnt = 1;
    
    // Initialize pjsua
    status = pjsua_init(&ua_cfg, &log_cfg, &media_cfg);
    if (status != PJ_SUCCESS) {
        return status;
    }
    
    // Start pjsua
    status = pjsua_start();
    if (status != PJ_SUCCESS) {
        return status;
    }
    
    // Create SIP transport (UDP on port 5060)
    pjsua_transport_config_default(&transport_cfg);
    transport_cfg.port = 5060;
    
    status = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &transport_cfg, &transport_id);
    if (status != PJ_SUCCESS) {
        // Log warning but don't fail - may be port already in use, try next
        printf("[PJSIPInit] Warning: Failed to create UDP transport, status=%d\n", status);
        
        // Try TCP instead
        pjsua_transport_config_default(&transport_cfg);
        transport_cfg.port = 5060;
        status = pjsua_transport_create(PJSIP_TRANSPORT_TCP, &transport_cfg, &transport_id);
        if (status != PJ_SUCCESS) {
            printf("[PJSIPInit] Error: Failed to create TCP transport, status=%d\n", status);
            return status;
        }
    }
    
    return PJ_SUCCESS;
}

// MARK: - Account Registration

int PJSIPRegisterAccount(const char *username, const char *password, const char *domain, const char *proxy) {
    pj_status_t status;
    pjsua_acc_config acc_cfg;
    pjsua_acc_id acc_id;
    
    // Initialize account config
    pjsua_acc_config_default(&acc_cfg);
    
    // Create account ID string
    char account_id[256];
    snprintf(account_id, sizeof(account_id), "sip:%s@%s", username, domain);
    acc_cfg.id = pj_cstr(account_id);
    
    // Create registrar URI string
    char reg_uri[256];
    snprintf(reg_uri, sizeof(reg_uri), "sip:%s", domain);
    acc_cfg.reg_uri = pj_cstr(reg_uri);
    
    // Set registration timeout
    acc_cfg.reg_timeout = 300;
    
    // Configure credentials
    acc_cfg.cred_count = 1;
    acc_cfg.cred_info[0].realm = pj_cstr("*");
    acc_cfg.cred_info[0].scheme = pj_cstr("digest");
    acc_cfg.cred_info[0].username = pj_cstr(username);
    acc_cfg.cred_info[0].data_type = PJSIP_CRED_DATA_PLAIN_PASSWD;
    acc_cfg.cred_info[0].data = pj_cstr(password);
    
    // Set proxy if provided
    if (proxy && strlen(proxy) > 0) {
        acc_cfg.proxy_cnt = 1;
        acc_cfg.proxy[0] = pj_cstr(proxy);
    }
    
    // Add the account
    status = pjsua_acc_add(&acc_cfg, PJ_TRUE, &acc_id);
    
    return status;
}

// MARK: - Unregistration

int PJSIPUnregister() {
    pjsua_acc_id acc_id = pjsua_acc_get_default();
    if (acc_id == PJSUA_INVALID_ID) {
        return -1;
    }
    return pjsua_acc_set_registration(acc_id, PJ_FALSE);
}

// MARK: - Call Management

int PJSIPMakeCall(const char *number) {
    pjsua_acc_id acc_id = pjsua_acc_get_default();
    pjsua_call_id call_id;
    
    char sip_uri[256];
    snprintf(sip_uri, sizeof(sip_uri), "sip:%s", number);
    pj_str_t uri = pj_cstr(sip_uri);
    
    pj_status_t status = pjsua_call_make_call(acc_id, &uri, NULL, NULL, NULL, &call_id);
    
    if (status != PJ_SUCCESS) {
        return -1;
    }
    return (int)call_id;
}

int PJSIPAcceptCall(int call_id) {
    return pjsua_call_answer((pjsua_call_id)call_id, 200, NULL, NULL);
}

int PJSIPHangupCall(int call_id) {
    return pjsua_call_hangup((pjsua_call_id)call_id, 0, NULL, NULL);
}

int PJSIPSendDTMF(int call_id, const char *digits) {
    pj_str_t dtmf = pj_cstr(digits);
    return pjsua_call_dial_dtmf((pjsua_call_id)call_id, &dtmf);
}

// MARK: - Audio Management

int PJSIPRefreshAudio() {
    pj_status_t status;
    
    // Set default audio capture and playback devices
    // On iOS, -1 = default capture device, -2 = default playback device
    status = pjsua_set_snd_dev(-1, -2);
    
    if (status != PJ_SUCCESS) {
        char errbuf[128];
        pj_strerror(status, errbuf, sizeof(errbuf));
        printf("[PJSIPRefreshAudio] Warning: pjsua_set_snd_dev failed: %d (%s), trying null device\n", status, errbuf);
        
        // Fallback to null sound device
        pj_status_t null_status = pjsua_set_null_snd_dev();
        if (null_status != PJ_SUCCESS) {
            pj_strerror(null_status, errbuf, sizeof(errbuf));
            printf("[PJSIPRefreshAudio] Error: pjsua_set_null_snd_dev also failed: %d (%s)\n", null_status, errbuf);
            return null_status;
        }
    }
    
    printf("[PJSIPRefreshAudio] Audio devices refreshed successfully\n");
    return PJ_SUCCESS;
}

// MARK: - Cleanup

void PJSIPDestroy() {
    pjsua_destroy();
}

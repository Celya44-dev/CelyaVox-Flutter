//
//  PJSIPWrapper.mm
//  Runner
//
//  Objective-C++ wrapper for PJSIP C/C++ API

#import <Foundation/Foundation.h>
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

// Réglages d'appel : audio seul. PJSIP 2.17 ajoute par défaut un flux texte (m=text, T.140)
// qui gonfle le SDP : l'INVITE authentifié dépassait 1 400 octets, était fragmenté en UDP
// et n'arrivait jamais au serveur (le 401 restait sans suite).
static void audio_only_setting(pjsua_call_setting *opt) {
    pjsua_call_setting_default(opt);
    opt->aud_cnt = 1;
    opt->vid_cnt = 0;
    opt->txt_cnt = 0;
}

// Helper function to create pj_str from const char
static pj_str_t pj_cstr(const char *str) {
    pj_str_t pjstr;
    pjstr.ptr = (char*)str;
    pjstr.slen = (int)strlen(str);
    return pjstr;
}

// MARK: - Callbacks

static PJSIPRegStateCallback g_reg_state_cb = NULL;
static PJSIPIncomingCallCallback g_incoming_call_cb = NULL;
static PJSIPCallStateCallback g_call_state_cb = NULL;

void PJSIPSetCallbacks(PJSIPRegStateCallback reg_cb,
                       PJSIPIncomingCallCallback incoming_cb,
                       PJSIPCallStateCallback call_state_cb) {
    g_reg_state_cb = reg_cb;
    g_incoming_call_cb = incoming_cb;
    g_call_state_cb = call_state_cb;
}

static PJSIPCallQualityCallback g_call_quality_cb = NULL;

void PJSIPSetCallQualityCallback(PJSIPCallQualityCallback cb) {
    g_call_quality_cb = cb;
}

// Qualité d'appel (écran « État de l'application »), même JSON que sur Android.
// Unités : jitter et RTT en microsecondes ; -1 = aucune mesure disponible.
static void wrapper_on_stream_destroyed(pjsua_call_id call_id, pjmedia_stream *strm, unsigned stream_idx) {
    PJ_UNUSED_ARG(stream_idx);
    if (!strm || !g_call_quality_cb) return;
    pjmedia_rtcp_stat stat;
    if (pjmedia_stream_get_stat(strm, &stat) != PJ_SUCCESS) return;

    char codec[32] = "";
    pjmedia_stream_info sinfo;
    if (pjmedia_stream_get_info(strm, &sinfo) == PJ_SUCCESS && sinfo.fmt.encoding_name.slen > 0) {
        snprintf(codec, sizeof(codec), "%.*s",
                 (int)sinfo.fmt.encoding_name.slen, sinfo.fmt.encoding_name.ptr);
    }

    long duration_sec = 0;
    int incoming = 0;
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) == PJ_SUCCESS) {
        duration_sec = (long)ci.connect_duration.sec;
        incoming = ci.role == PJSIP_ROLE_UAS ? 1 : 0;
    }

    long jitter_us = stat.rx.jitter.n > 0 ? (long)stat.rx.jitter.mean : -1;
    long rtt_us = stat.rtt.n > 0 ? (long)stat.rtt.mean : -1;

    char json[384];
    snprintf(json, sizeof(json),
             "{\"durationSec\":%ld,\"incoming\":%s,\"codec\":\"%s\","
             "\"rxPkt\":%u,\"rxLoss\":%u,\"txPkt\":%u,\"txLoss\":%u,"
             "\"jitterUs\":%ld,\"rttUs\":%ld}",
             duration_sec, incoming ? "true" : "false", codec,
             (unsigned)stat.rx.pkt, (unsigned)stat.rx.loss,
             (unsigned)stat.tx.pkt, (unsigned)stat.tx.loss,
             jitter_us, rtt_us);
    printf("[PJSIPWrapper] on_stream_destroyed call=%d quality=%s\n", call_id, json);
    g_call_quality_cb(json);
}

static void wrapper_on_incoming_call(pjsua_acc_id acc_id, pjsua_call_id call_id, pjsip_rx_data *rdata) {
    PJ_UNUSED_ARG(acc_id);

    // Un seul appel géré à la fois : les suivants reçoivent 486 Busy Here.
    if (pjsua_call_get_count() > 1) {
        printf("[PJSIPWrapper] Incoming call %d rejected (busy)\n", call_id);
        pjsua_call_hangup(call_id, 486, NULL, NULL);
        return;
    }

    pjsua_call_info ci;
    char remote_info[256] = "";
    char sip_call_id[256] = "";
    if (pjsua_call_get_info(call_id, &ci) == PJ_SUCCESS) {
        if (ci.remote_info.slen > 0) {
            int len = (int)ci.remote_info.slen < (int)sizeof(remote_info) - 1
                ? (int)ci.remote_info.slen : (int)sizeof(remote_info) - 1;
            memcpy(remote_info, ci.remote_info.ptr, len);
            remote_info[len] = '\0';
        }
        if (ci.call_id.slen > 0) {
            int len = (int)ci.call_id.slen < (int)sizeof(sip_call_id) - 1
                ? (int)ci.call_id.slen : (int)sizeof(sip_call_id) - 1;
            memcpy(sip_call_id, ci.call_id.ptr, len);
            sip_call_id[len] = '\0';
        }
    }

    // En-tête ajouté par le serveur pour relier l'INVITE au push VoIP.
    char push_call_id[256] = "";
    if (rdata && rdata->msg_info.msg) {
        pj_str_t hname = pj_str((char *)"X-Push-Call-Id");
        pjsip_generic_string_hdr *hdr = (pjsip_generic_string_hdr *)pjsip_msg_find_hdr_by_name(
            rdata->msg_info.msg, &hname, NULL);
        if (hdr && hdr->hvalue.slen > 0) {
            int len = (int)hdr->hvalue.slen < (int)sizeof(push_call_id) - 1
                ? (int)hdr->hvalue.slen : (int)sizeof(push_call_id) - 1;
            memcpy(push_call_id, hdr->hvalue.ptr, len);
            push_call_id[len] = '\0';
        }
    }
    printf("[PJSIPWrapper] Incoming call %d from %s (Call-ID %s, X-Push-Call-Id %s)\n",
           call_id, remote_info, sip_call_id, push_call_id[0] ? push_call_id : "(absent)");

    pjsua_call_setting opt;
    audio_only_setting(&opt);
    pj_status_t st = pjsua_call_answer2(call_id, &opt, 180, NULL, NULL);
    printf("[PJSIPWrapper] Sent 180 Ringing, status=%d\n", st);

    if (g_incoming_call_cb) g_incoming_call_cb((int)call_id, remote_info, sip_call_id, push_call_id);
}

// Branche l'audio de l'appel sur le micro / haut-parleur (port 0 du pont de conférence).
// pjsua_conf_connect() ouvre d'abord le périphérique audio s'il ne l'est pas : avec CallKit,
// à la réponse, la session audio n'est pas encore active, l'ouverture échoue et la
// connexion n'est PAS faite. PJSIPRestartAudio() rappelle donc cette fonction.
static void connect_call_audio(pjsua_call_id call_id) {
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;
    for (unsigned i = 0; i < ci.media_cnt; ++i) {
        if (ci.media[i].type == PJMEDIA_TYPE_AUDIO &&
            ci.media[i].status == PJSUA_CALL_MEDIA_ACTIVE) {
            pjsua_conf_port_id slot = ci.media[i].stream.aud.conf_slot;
            pj_status_t st_in = pjsua_conf_connect(slot, 0);
            pj_status_t st_out = pjsua_conf_connect(0, slot);
            printf("[PJSIPWrapper] Audio connect call %d (slot=%d): call->dev=%d dev->call=%d\n",
                   call_id, slot, st_in, st_out);
        }
    }
}

static void wrapper_on_call_media_state(pjsua_call_id call_id) {
    connect_call_audio(call_id);
}

// Vrai si le compte a une session d'enregistrement active.
// Compatible avec les deux PJSIP présents dans le projet :
// - pod 2.9 (en-têtes utilisés à la compilation) : expires est un int, -1 sans session ;
// - 2.17 : expires est unsigned, PJSIP_EXPIRES_NOT_SPECIFIED (0xFFFFFFFF) sans session.
static int acc_has_active_registration(const pjsua_acc_info *info) {
    long long expires = (long long)info->expires;
    return expires > 0 && expires != 0xFFFFFFFFLL;
}

static void wrapper_on_reg_state(pjsua_acc_id acc_id) {
    pjsua_acc_info info;
    if (pjsua_acc_get_info(acc_id, &info) != PJ_SUCCESS) return;
    // Après un unregister réussi, le code est aussi 200 mais la session
    // d'enregistrement est détruite.
    int is_2xx = info.status >= 200 && info.status < 300;
    int registered = is_2xx && acc_has_active_registration(&info);
    printf("[PJSIPWrapper] on_reg_state acc=%d status=%d expires=%lld registered=%d\n",
           acc_id, info.status, (long long)info.expires, registered);
    if (g_reg_state_cb) g_reg_state_cb((int)info.status, registered);
}

static void wrapper_on_call_state(pjsua_call_id call_id, pjsip_event *e) {
    PJ_UNUSED_ARG(e);
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;

    int state = 0;
    if (ci.state == PJSIP_INV_STATE_CALLING || ci.state == PJSIP_INV_STATE_EARLY) {
        state = PJSIP_WRAPPER_CALL_RINGING;
    } else if (ci.state == PJSIP_INV_STATE_CONFIRMED) {
        state = PJSIP_WRAPPER_CALL_CONNECTED;
    } else if (ci.state == PJSIP_INV_STATE_DISCONNECTED) {
        state = PJSIP_WRAPPER_CALL_DISCONNECTED;
    }
    if (state == 0) return;

    char status_text[128] = "";
    if (ci.last_status_text.slen > 0) {
        int len = (int)ci.last_status_text.slen < (int)sizeof(status_text) - 1
            ? (int)ci.last_status_text.slen : (int)sizeof(status_text) - 1;
        memcpy(status_text, ci.last_status_text.ptr, len);
        status_text[len] = '\0';
    }
    printf("[PJSIPWrapper] call %d state=%d last_status=%d %s\n",
           call_id, state, ci.last_status, status_text);
    if (g_call_state_cb) g_call_state_cb((int)call_id, state, (int)ci.last_status, status_text);
}

int PJSIPSetNoSoundDevice(void) {
    if (pjsua_get_state() != PJSUA_STATE_RUNNING) return -1;
    return pjsua_set_no_snd_dev() != NULL ? PJ_SUCCESS : -1;
}

int PJSIPSetMicMuted(int muted) {
    if (pjsua_get_state() != PJSUA_STATE_RUNNING) return -1;
    // Port 0 = périphérique audio ; niveau 0 en réception = micro coupé.
    return pjsua_conf_adjust_rx_level(0, muted ? 0.0f : 1.0f);
}

int PJSIPGetActiveCallCount(void) {
    if (pjsua_get_state() != PJSUA_STATE_RUNNING) return 0;
    return (int)pjsua_call_get_count();
}

// MARK: - Initialization

int PJSIPInit() {
    pj_status_t status;
    pjsua_config ua_cfg;
    pjsua_logging_config log_cfg;
    pjsua_media_config media_cfg;
    pjsua_transport_config transport_cfg;
    pjsua_transport_id transport_id;

    // Initialize pjsua library
    status = pjsua_create();
    if (status != PJ_SUCCESS) {
        return status;
    }

    // Default logging config
    pjsua_logging_config_default(&log_cfg);
    log_cfg.console_level = 4;

    // Copie des logs PJSIP (messages SIP compris) dans Documents/pjsip.log, récupérable
    // sans Xcode : xcrun devicectl device copy from --domain-type appDataContainer ...
    static char log_path[1024] = "";
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (docs) {
        snprintf(log_path, sizeof(log_path), "%s/pjsip.log", docs.fileSystemRepresentation);
        log_cfg.log_filename = pj_cstr(log_path);
        log_cfg.level = 5;
        log_cfg.log_file_flags = PJ_O_APPEND;
        // Fichier remis à zéro au-delà de 5 Mo pour ne pas grossir indéfiniment.
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:@(log_path) error:nil];
        if (attrs && attrs.fileSize > 5 * 1024 * 1024) {
            [[NSFileManager defaultManager] removeItemAtPath:@(log_path) error:nil];
        }
    }

    // Media : serveur en G.711 uniquement -> horloge à 8 kHz (comme Android),
    // ce qui évite tout rééchantillonnage dans le pont de conférence.
    pjsua_media_config_default(&media_cfg);
    media_cfg.clock_rate = 8000;
    media_cfg.enable_ice = PJ_FALSE;

    // Default UA config
    pjsua_config_default(&ua_cfg);
    ua_cfg.max_calls = 4;
    ua_cfg.thread_cnt = 1;
    // Même User-Agent que la version Android (en-tête User-Agent des requêtes SIP).
    ua_cfg.user_agent = pj_str((char *)"CelyaVox Mobile");
    ua_cfg.cb.on_reg_state = &wrapper_on_reg_state;
    ua_cfg.cb.on_call_state = &wrapper_on_call_state;
    ua_cfg.cb.on_incoming_call = &wrapper_on_incoming_call;
    ua_cfg.cb.on_call_media_state = &wrapper_on_call_media_state;
    ua_cfg.cb.on_stream_destroyed = &wrapper_on_stream_destroyed;  // Qualité d'appel (RTCP)

    // Initialize pjsua
    status = pjsua_init(&ua_cfg, &log_cfg, &media_cfg);
    if (status != PJ_SUCCESS) {
        printf("[PJSIPInit] Error: pjsua_init failed, status=%d\n", status);
        pjsua_destroy();   // permet de réessayer plus tard
        return status;
    }

    // Transport SIP UDP (le serveur est en UDP) sur un port local libre :
    // un port fixe 5060 peut être déjà pris, et un repli TCP ne marcherait pas.
    pjsua_transport_config_default(&transport_cfg);
    transport_cfg.port = 0;
    status = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &transport_cfg, &transport_id);
    if (status != PJ_SUCCESS) {
        printf("[PJSIPInit] Error: failed to create UDP transport, status=%d\n", status);
        pjsua_destroy();
        return status;
    }

    // Start pjsua
    status = pjsua_start();
    if (status != PJ_SUCCESS) {
        printf("[PJSIPInit] Error: pjsua_start failed, status=%d\n", status);
        pjsua_destroy();
        return status;
    }

    printf("[PJSIPInit] PJSIP %s started\n", pj_get_version());
    return PJ_SUCCESS;
}

// MARK: - Account Registration

// Compte SIP courant (un seul compte géré par l'app). Permet de réutiliser le compte
// au retour au premier plan au lieu d'en ajouter un nouveau à chaque fois
// (pjsua est limité à PJSUA_MAX_ACC = 8 comptes).
static pjsua_acc_id g_acc_id = PJSUA_INVALID_ID;
static char g_acc_uri[256] = "";
static char g_acc_password[128] = "";
static char g_acc_proxy[256] = "";

int PJSIPRegisterAccount(const char *username, const char *password, const char *domain, const char *proxy) {
    pj_status_t status;
    pjsua_acc_config acc_cfg;
    pjsua_acc_id acc_id;

    // Create account ID string
    char account_id[256];
    snprintf(account_id, sizeof(account_id), "sip:%s@%s", username, domain);
    const char *proxy_str = proxy ? proxy : "";

    if (g_acc_id != PJSUA_INVALID_ID && pjsua_acc_is_valid(g_acc_id)) {
        if (strcmp(g_acc_uri, account_id) == 0 &&
            strcmp(g_acc_password, password) == 0 &&
            strcmp(g_acc_proxy, proxy_str) == 0) {
            // Même compte : on relance simplement le REGISTER.
            printf("[PJSIPRegisterAccount] Reusing account %d, sending REGISTER\n", g_acc_id);
            return pjsua_acc_set_registration(g_acc_id, PJ_TRUE);
        }
        // Compte différent : on supprime l'ancien (envoie aussi un unregister).
        status = pjsua_acc_del(g_acc_id);
        if (status != PJ_SUCCESS) {
            printf("[PJSIPRegisterAccount] Warning: pjsua_acc_del(%d) failed: %d\n", g_acc_id, status);
        }
        g_acc_id = PJSUA_INVALID_ID;
    }

    // Initialize account config
    pjsua_acc_config_default(&acc_cfg);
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
    if (status == PJ_SUCCESS) {
        g_acc_id = acc_id;
        pjsua_acc_set_default(acc_id);
        printf("[PJSIPRegisterAccount] Account %d added (%s), cred_count=%u, default=%d\n",
               acc_id, account_id, acc_cfg.cred_count, pjsua_acc_get_default());
        snprintf(g_acc_uri, sizeof(g_acc_uri), "%s", account_id);
        snprintf(g_acc_password, sizeof(g_acc_password), "%s", password);
        snprintf(g_acc_proxy, sizeof(g_acc_proxy), "%s", proxy_str);
    }

    return status;
}

// MARK: - Unregistration

int PJSIPUnregister() {
    pjsua_acc_id acc_id = (g_acc_id != PJSUA_INVALID_ID) ? g_acc_id : pjsua_acc_get_default();
    if (acc_id == PJSUA_INVALID_ID) {
        return -1;
    }
    return pjsua_acc_set_registration(acc_id, PJ_FALSE);
}

// MARK: - Call Management

int PJSIPMakeCall(const char *number) {
    // Toujours le compte enregistré (celui qui porte les identifiants), comme sur Android :
    // c'est lui qui fournit les credentials pour rejouer l'INVITE après un 401/407.
    pjsua_acc_id acc_id = (g_acc_id != PJSUA_INVALID_ID && pjsua_acc_is_valid(g_acc_id))
        ? g_acc_id : pjsua_acc_get_default();
    pjsua_call_id call_id;

    pjsua_acc_config acc_cfg_check;
    pj_pool_t *pool = pjsua_pool_create("mkcall", 512, 512);
    if (pool && pjsua_acc_get_config(acc_id, pool, &acc_cfg_check) == PJ_SUCCESS) {
        printf("[PJSIPMakeCall] Using account %d (g_acc_id=%d, default=%d), id=%.*s, cred_count=%u\n",
               acc_id, g_acc_id, pjsua_acc_get_default(),
               (int)acc_cfg_check.id.slen, acc_cfg_check.id.ptr, acc_cfg_check.cred_count);
    } else {
        printf("[PJSIPMakeCall] ⚠️ Account %d invalid (g_acc_id=%d)\n", acc_id, g_acc_id);
    }
    if (pool) pj_pool_release(pool);

    char sip_uri[256];
    const char *domain = strchr(g_acc_uri, '@');
    if (strncmp(number, "sip:", 4) == 0) {
        snprintf(sip_uri, sizeof(sip_uri), "%s", number);
    } else if (strchr(number, '@') == NULL && domain != NULL) {
        // Numéro seul : on ajoute le domaine du compte (sip:101@domaine).
        snprintf(sip_uri, sizeof(sip_uri), "sip:%s%s", number, domain);
    } else {
        snprintf(sip_uri, sizeof(sip_uri), "sip:%s", number);
    }
    pj_str_t uri = pj_cstr(sip_uri);
    
    pjsua_call_setting opt;
    audio_only_setting(&opt);
    pj_status_t status = pjsua_call_make_call(acc_id, &uri, &opt, NULL, NULL, &call_id);
    
    if (status != PJ_SUCCESS) {
        return -1;
    }
    return (int)call_id;
}

int PJSIPAcceptCall(int call_id) {
    pjsua_call_setting opt;
    audio_only_setting(&opt);
    return pjsua_call_answer2((pjsua_call_id)call_id, &opt, 200, NULL, NULL);
}

int PJSIPHangupCall(int call_id) {
    return pjsua_call_hangup((pjsua_call_id)call_id, 0, NULL, NULL);
}

int PJSIPHangupCallWithCode(int call_id, int code) {
    return pjsua_call_hangup((pjsua_call_id)call_id, (unsigned)code, NULL, NULL);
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

// Ferme puis rouvre réellement le périphérique audio.
// À appeler quand CallKit vient d'activer la session audio : PJSIP a souvent déjà ouvert
// le périphérique au moment de la réponse (200 OK), AVANT cette activation, et il reste
// alors muet. pjsua_set_snd_dev() seul ne suffit pas : avec les mêmes périphériques déjà
// ouverts, il ne fait rien. pjsua_set_no_snd_dev() le ferme et change les identifiants,
// ce qui force l'ouverture suivante.
int PJSIPRestartAudio() {
    pj_status_t status;
    char errbuf[128];
    pjsua_call_id call_ids[PJSUA_MAX_CALLS];
    unsigned call_count = PJ_ARRAY_SIZE(call_ids);

    if (pjsua_get_state() != PJSUA_STATE_RUNNING) return -1;

    pjsua_set_no_snd_dev();
    status = pjsua_set_snd_dev(-1, -2);
    if (status != PJ_SUCCESS) {
        pj_strerror(status, errbuf, sizeof(errbuf));
        printf("[PJSIPRestartAudio] Error: pjsua_set_snd_dev failed: %d (%s)\n", status, errbuf);
        return status;
    }
    printf("[PJSIPRestartAudio] Audio device reopened\n");

    // Rebranche les appels dont la connexion audio a échoué faute de session active.
    // Sans effet sur une connexion déjà en place.
    if (pjsua_enum_calls(call_ids, &call_count) == PJ_SUCCESS) {
        for (unsigned i = 0; i < call_count; ++i) {
            connect_call_audio(call_ids[i]);
        }
    }
    return PJ_SUCCESS;
}

// MARK: - Cleanup

void PJSIPDestroy() {
    pjsua_destroy();
}

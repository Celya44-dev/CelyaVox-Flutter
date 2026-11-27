#ifndef PJ_CONFIG_SITE_H
#define PJ_CONFIG_SITE_H

/* Réglages recommandés par PJSIP pour iOS (CoreAudio, tailles mémoire, etc.) */
#define PJ_CONFIG_IPHONE                  1
#include <pj/config_site_sample.h>

/* Pas de vidéo */
#define PJMEDIA_HAS_VIDEO                 0

/* Audio : G.711 uniquement (serveur Asterisk en alaw/ulaw) */
#define PJMEDIA_HAS_G711_CODEC            1
#define PJMEDIA_HAS_L16_CODEC             0
#define PJMEDIA_HAS_GSM_CODEC             0
#define PJMEDIA_HAS_SPEEX_CODEC           0
#undef  PJMEDIA_HAS_ILBC_CODEC   /* déjà défini par config_site_sample.h */
#define PJMEDIA_HAS_ILBC_CODEC            0
#define PJMEDIA_HAS_G722_CODEC            0
#define PJMEDIA_HAS_G7221_CODEC           0
#define PJMEDIA_HAS_OPUS_CODEC            0
#define PJMEDIA_HAS_SILK_CODEC            0
#define PJMEDIA_HAS_BCG729                0

/* Pas de SRTP ni de TLS (serveur en UDP sans chiffrement) */
#define PJMEDIA_HAS_SRTP                  0
#define PJ_HAS_SSL_SOCK                   0

/* Pilote audio iOS */
#define PJMEDIA_AUDIO_DEV_HAS_COREAUDIO   1
#define PJMEDIA_AUDIO_DEV_HAS_PORTAUDIO   0

#define PJ_LOG_MAX_LEVEL                  5

#endif /* PJ_CONFIG_SITE_H */

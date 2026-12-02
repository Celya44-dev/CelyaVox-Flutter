<?php
/**
 * Script de réveil de l'application mobile CelyaVox
 * Version HTTP: POST /phone/wake_app.php
 * Body (JSON ou form-url-encoded):
 *   - server   (string)
 *   - token    (string, jeton FCM sur Android, jeton PushKit VoIP sur iOS)
 *   - platform (string, optionnel)  "android" ou "ios". Si absent : "ios" quand le jeton
 *                                   a la forme d'un jeton APNs (64 caractères hexadécimaux),
 *                                   sinon "android".
 *   - callerid (string, optionnel)
 *   - callid   (string ou nombre, optionnel) identifiant d'appel transmis à l'app (sinon
 *              généré). Doit valoir l'en-tête X-Push-Call-Id de l'INVITE (ex. "1796227826.528").
 *              Noms acceptés : callid, callId, call_id, CallId, uniqueid, uuid ; JSON, POST ou GET.
 *   - debug    (bool, optionnel)   active les logs détaillés pour CETTE requête
 *
 * Android : notification silencieuse (data-only) via Firebase (FCM) pour réveiller l'app
 * en arrière-plan et forcer la reconnexion SIP.
 * iOS : push VoIP (PushKit) envoyé directement à Apple (APNs) ; l'app affiche l'appel
 * via CallKit puis s'enregistre en SIP.
 *
 * Configuration requise:
 * 1. Télécharger le fichier Service Account JSON depuis Firebase Console
 * 2. Créer un fichier .env dans le même dossier avec:
 *    FCM_PROJECT_ID=votre-project-id
 *    FCM_SERVICE_ACCOUNT_JSON=/chemin/vers/service-account.json
 *    ALLOWED_SERVERS_FILE=/chemin/vers/allowed_servers.txt (optionnel, sinon défaut: ./allowed_servers.txt)
 *
 * Configuration iOS (APNs), dans .env:
 *    APNS_KEY_FILE=/chemin/vers/AuthKey_XXXXXXXXXX.p8   clé APNs (Apple Developer > Keys)
 *    APNS_KEY_ID=XXXXXXXXXX                              Key ID de cette clé
 *    APNS_TEAM_ID=FCNLM32G9C                             Team ID
 *    APNS_TOPIC=fr.celya.celyavoxFlutter.voip            optionnel (valeur par défaut)
 *    APNS_ENV=production                                 optionnel : production (défaut :
 *        TestFlight / Ad Hoc / App Store) ou sandbox (builds lancés depuis Xcode).
 *        En production, un jeton refusé "BadDeviceToken" est retenté en sandbox.
 *    APNS_JWT_CACHE=/chemin/apns_jwt.json                optionnel : cache du jeton
 *        d'authentification (Apple refuse qu'il soit régénéré à chaque push).
 *        Défaut : <dossier temporaire>/celyavox_apns_jwt.json
 *    Le cURL de PHP doit supporter HTTP/2 (obligatoire pour APNs).
 *
 * Logs / mesures de temps (optionnel, dans .env):
 *    WAKE_DEBUG=1                          → logs détaillés pour toutes les requêtes
 *    WAKE_LOG_FILE=/var/log/celyavox/wake_app.log
 *        Fichier de log (défaut: <dossier temporaire>/celyavox_wake_app.log).
 *        ⚠️ Ne PAS le placer dans un dossier servi par le serveur web.
 *
 * Une ligne de résumé (durée de chaque étape) est TOUJOURS écrite dans le fichier de log.
 * En mode debug : détail de chaque étape (dont DNS / TCP / TLS / attente des appels Google)
 * et ajout d'un champ "timings" dans la réponse JSON.
 *
 * Note: Ce fichier ne doit PAS être versionné dans Git!
 */

// ============================================================================
// Logs et mesures de temps
// ============================================================================

$WAKE = [
    'debug'    => true,
    'log_file' => '/var/log/celyavox/celyavox_wake_app.log',
    'run_id'   => substr(uniqid('', true), -8),    // identifie une requête dans le fichier de log
    't0'       => microtime(true),
    'last'     => microtime(true),
    'steps'    => [],                               // nom de l'étape => durée en ms
    'context'  => [],                               // serveur, callId, résultat... pour le résumé
];

/** Durée lisible en millisecondes. */
function fmtMs($ms) {
    return number_format($ms, 1, '.', '') . 'ms';
}

/** Écrit une ligne de log horodatée à la milliseconde. */
function logLine($level, $message) {
    global $WAKE;
    $now = microtime(true);
    $date = date('Y-m-d H:i:s', (int)$now) . sprintf('.%03d', ($now - floor($now)) * 1000);
    $line = sprintf("%s [%s] [%s] %s\n", $date, $WAKE['run_id'], $level, $message);

    if (!$WAKE['log_file'] || @file_put_contents($WAKE['log_file'], $line, FILE_APPEND | LOCK_EX) === false) {
        // Fichier non accessible : on passe par le log d'erreurs PHP pour ne rien perdre.
        error_log('wake_app: ' . trim($line));
    }
}

function logInfo($message)  { logLine('INFO', $message); }
function logWarn($message)  { logLine('WARN', $message); }
function logError($message) { logLine('ERROR', $message); }

function logDebug($message) {
    global $WAKE;
    if ($WAKE['debug']) {
        logLine('DEBUG', $message);
    }
}

/** Clôt une étape : mémorise sa durée (depuis l'étape précédente) et la logue en debug. */
function stepDone($name, $details = '') {
    global $WAKE;
    $now = microtime(true);
    $duration = ($now - $WAKE['last']) * 1000;
    $WAKE['steps'][$name] = ($WAKE['steps'][$name] ?? 0) + $duration;
    $WAKE['last'] = $now;
    logDebug(sprintf(
        "⏱  %-16s %9s  (T+%s)%s",
        $name,
        fmtMs($duration),
        fmtMs(($now - $WAKE['t0']) * 1000),
        $details !== '' ? "  $details" : ''
    ));
}

/** Détail réseau d'une requête cURL : DNS, TCP, TLS, attente serveur (ttfb), total. */
function curlTimings($ch) {
    $i = curl_getinfo($ch);
    return sprintf(
        'http=%s dns=%s tcp=%s tls=%s ttfb=%s total=%s ip=%s',
        $i['http_code'] ?? '?',
        fmtMs(($i['namelookup_time'] ?? 0) * 1000),
        fmtMs(max(0, ($i['connect_time'] ?? 0) - ($i['namelookup_time'] ?? 0)) * 1000),
        fmtMs(max(0, ($i['appconnect_time'] ?? 0) - ($i['connect_time'] ?? 0)) * 1000),
        fmtMs(max(0, ($i['starttransfer_time'] ?? 0) - ($i['pretransfer_time'] ?? 0)) * 1000),
        fmtMs(($i['total_time'] ?? 0) * 1000),
        $i['primary_ip'] ?? '?'
    );
}

/** Durées arrondies, pour la réponse JSON en mode debug. */
function timingsForResponse() {
    global $WAKE;
    $out = [];
    foreach ($WAKE['steps'] as $name => $ms) {
        $out[$name] = round($ms, 1);
    }
    $out['total'] = round((microtime(true) - $WAKE['t0']) * 1000, 1);
    return $out;
}

/** Envoie la réponse JSON (avec les temps en mode debug). */
function respond($httpCode, array $body) {
    global $WAKE;
    if ($WAKE['debug']) {
        $body['timings_ms'] = timingsForResponse();
        $body['run_id'] = $WAKE['run_id'];
    }
    $WAKE['context']['http'] = $httpCode;
    http_response_code($httpCode);
    echo json_encode($body);
    exit;
}

/** Résumé écrit à la fin de CHAQUE requête (y compris sur exit/die). */
function writeSummary() {
    global $WAKE;
    // Temps PHP avant le début du script (démarrage PHP-FPM / Apache)
    if (!empty($_SERVER['REQUEST_TIME_FLOAT'])) {
        $WAKE['context']['php_startup'] = fmtMs(($WAKE['t0'] - $_SERVER['REQUEST_TIME_FLOAT']) * 1000);
    }
    $parts = [];
    foreach ($WAKE['context'] as $key => $value) {
        $parts[] = "$key=$value";
    }
    foreach ($WAKE['steps'] as $name => $ms) {
        $parts[] = "$name=" . fmtMs($ms);
    }
    $parts[] = 'total=' . fmtMs((microtime(true) - $WAKE['t0']) * 1000);
    logInfo('RÉSUMÉ ' . implode(' ', $parts));
}

register_shutdown_function('writeSummary');

/** Jeton FCM tronqué pour les logs (jamais en entier). */
function maskToken($token) {
    return strlen($token) > 16 ? substr($token, 0, 10) . '…' . substr($token, -6) : '***';
}

// ============================================================================
// Configuration
// ============================================================================

// Charger la configuration depuis .env
function loadEnv($filePath) {
    if (!file_exists($filePath)) {
        die("❌ Erreur: Fichier .env introuvable à $filePath\n");
    }

    $lines = file($filePath, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
    foreach ($lines as $line) {
        if (strpos(trim($line), '#') === 0) continue;
        if (strpos($line, '=') === false) continue;

        list($name, $value) = explode('=', $line, 2);
        $name = trim($name);
        $value = trim($value);

        if (!array_key_exists($name, $_ENV)) {
            putenv("$name=$value");
            $_ENV[$name] = $value;
        }
    }
}

function isTruthy($value) {
    if (is_bool($value)) return $value;
    return in_array(strtolower(trim((string)$value)), ['1', 'true', 'yes', 'on'], true);
}

// ============================================================================
// Firebase
// ============================================================================

// Générer un JWT pour l'authentification OAuth2
function generateJWT($serviceAccount) {
    $now = time();
    $header = [
        'alg' => 'RS256',
        'typ' => 'JWT'
    ];

    $payload = [
        'iss' => $serviceAccount['client_email'],
        'sub' => $serviceAccount['client_email'],
        'aud' => 'https://oauth2.googleapis.com/token',
        'iat' => $now,
        'exp' => $now + 3600,
        'scope' => 'https://www.googleapis.com/auth/firebase.messaging'
    ];

    $base64UrlHeader = str_replace(['+', '/', '='], ['-', '_', ''], base64_encode(json_encode($header)));
    $base64UrlPayload = str_replace(['+', '/', '='], ['-', '_', ''], base64_encode(json_encode($payload)));

    $signature = '';
    $privateKey = openssl_pkey_get_private($serviceAccount['private_key']);
    openssl_sign($base64UrlHeader . '.' . $base64UrlPayload, $signature, $privateKey, OPENSSL_ALGO_SHA256);
    if (PHP_VERSION_ID < 80000) {
        openssl_free_key($privateKey); // déprécié (et inutile) à partir de PHP 8
    }

    $base64UrlSignature = str_replace(['+', '/', '='], ['-', '_', ''], base64_encode($signature));

    return $base64UrlHeader . '.' . $base64UrlPayload . '.' . $base64UrlSignature;
}

// Obtenir un access token OAuth2
/**
 * Jeton OAuth2 Google, valable 1 heure : gardé en cache (fichier) et réutilisé jusqu'à
 * 5 minutes avant son expiration, pour éviter un appel réseau à chaque push.
 * $forceRefresh : ignore le cache (jeton refusé par FCM).
 */
function getAccessToken($serviceAccount, $forceRefresh = false) {
    $cacheFile = getenv('FCM_TOKEN_CACHE') ?: rtrim(sys_get_temp_dir(), '/') . '/celyavox_fcm_token.json';
    $email = $serviceAccount['client_email'] ?? '';
    $now = time();

    if (!$forceRefresh) {
        $cached = @json_decode((string)@file_get_contents($cacheFile), true);
        if (is_array($cached)
            && ($cached['client_email'] ?? null) === $email
            && !empty($cached['access_token'])
            && (int)($cached['expires_at'] ?? 0) - 300 > $now) {
            stepDone('oauth_token', 'cache (expire dans ' . ((int)$cached['expires_at'] - $now) . 's)');
            return $cached['access_token'];
        }
    }

    $token = fetchAccessToken($serviceAccount, $expiresIn);
    if ($token) {
        // Écriture atomique, fichier lisible uniquement par l'utilisateur du serveur web.
        $tmp = $cacheFile . '.' . getmypid() . '.tmp';
        $payload = json_encode([
            'client_email' => $email,
            'access_token' => $token,
            'expires_at' => $now + $expiresIn,
        ]);
        if (@file_put_contents($tmp, $payload) !== false) {
            @chmod($tmp, 0600);
            if (!@rename($tmp, $cacheFile)) {
                @unlink($tmp);
            }
        } else {
            logWarn("Cache du jeton OAuth2 non inscriptible : $cacheFile (un jeton sera demandé à chaque push)");
        }
    }
    return $token;
}

/** Demande un nouveau jeton OAuth2 à Google. $expiresIn reçoit sa durée de validité (s). */
function fetchAccessToken($serviceAccount, &$expiresIn) {
    $expiresIn = 3600;
    $jwt = generateJWT($serviceAccount);
    stepDone('jwt_sign');

    $ch = curl_init('https://oauth2.googleapis.com/token');
    curl_setopt($ch, CURLOPT_POST, true);
    curl_setopt($ch, CURLOPT_POSTFIELDS, http_build_query([
        'grant_type' => 'urn:ietf:params:oauth:grant-type:jwt-bearer',
        'assertion' => $jwt
    ]));
    curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
    curl_setopt($ch, CURLOPT_TIMEOUT, 10);

    $response = curl_exec($ch);
    $httpCode = curl_getinfo($ch, CURLINFO_HTTP_CODE);
    $error = curl_error($ch);
    stepDone('oauth_token', curlTimings($ch));
    curl_close($ch);

    if ($httpCode !== 200) {
        logError("OAuth2 échec http=$httpCode curl_error=" . ($error ?: '-') . ' réponse=' . substr((string)$response, 0, 300));
        return null;
    }

    $data = json_decode($response, true);
    if (!empty($data['expires_in'])) {
        $expiresIn = (int)$data['expires_in'];
    }
    return $data['access_token'] ?? null;
}

// Fonction d'envoi de notification FCM (API v1)
function sendWakeUpNotification($token, $callerid, $callId) {
    $serviceAccountPath = getenv('FCM_SERVICE_ACCOUNT_JSON');
    $projectId = getenv('FCM_PROJECT_ID');

    if (empty($serviceAccountPath) || empty($projectId)) {
        return [
            'success' => false,
            'error' => 'FCM_SERVICE_ACCOUNT_JSON ou FCM_PROJECT_ID non configuré dans .env'
        ];
    }

    if (!file_exists($serviceAccountPath)) {
        return [
            'success' => false,
            'error' => "Fichier service account introuvable: $serviceAccountPath"
        ];
    }

    // Charger le service account
    $serviceAccountJson = file_get_contents($serviceAccountPath);
    $serviceAccount = json_decode($serviceAccountJson, true);
    stepDone('service_account');

    if (!$serviceAccount) {
        return [
            'success' => false,
            'error' => 'Fichier service account JSON invalide'
        ];
    }

    // Obtenir le token OAuth2
    $accessToken = getAccessToken($serviceAccount);

    if (!$accessToken) {
        return [
            'success' => false,
            'error' => 'Impossible d\'obtenir le token OAuth2'
        ];
    }

    // Heure d'envoi en millisecondes : l'app s'en sert pour mesurer le délai serveur → téléphone.
    $sentAtMs = (int)round(microtime(true) * 1000);

    $message = [
        'message' => [
            'token' => $token,

            'data' => [
                'type' => 'incoming_call',
                'uuid' => $callId,          // conservé pour compatibilité
                'callId' => $callId,        // lu par l'app (pushCallId dans ses logs)
                'callerId' => $callerid,
                'timestamp' => (string)$sentAtMs,
            ],

            'android' => [
                'priority' => 'high',
                'ttl' => '30s'
            ],

            'apns' => [
                'headers' => [
                    'apns-priority' => '10',
                    'apns-push-type' => 'voip'
                ],
                'payload' => [
                    'aps' => [
                        'content-available' => 1
                    ]
                ]
            ]
        ]
    ];
    logDebug('Payload data: ' . json_encode($message['message']['data'], JSON_UNESCAPED_UNICODE));

    $url = "https://fcm.googleapis.com/v1/projects/{$projectId}/messages:send";

    // Deux essais au plus : si le jeton en cache est refusé (401), on en redemande un.
    for ($attempt = 1; $attempt <= 2; $attempt++) {
        $ch = curl_init($url);
        curl_setopt($ch, CURLOPT_HTTPHEADER, [
            'Authorization: Bearer ' . $accessToken,
            'Content-Type: application/json'
        ]);
        curl_setopt($ch, CURLOPT_POST, true);
        curl_setopt($ch, CURLOPT_POSTFIELDS, json_encode($message));
        curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
        curl_setopt($ch, CURLOPT_TIMEOUT, 10);

        $response = curl_exec($ch);
        $httpCode = curl_getinfo($ch, CURLINFO_HTTP_CODE);
        $error = curl_error($ch);
        stepDone('fcm_send', curlTimings($ch));
        curl_close($ch);

        if ($httpCode != 401 || $attempt == 2) {
            break;
        }
        logWarn('FCM 401 : jeton OAuth2 refusé, nouvelle demande de jeton');
        $accessToken = getAccessToken($serviceAccount, true);
        if (!$accessToken) {
            return [
                'success' => false,
                'error' => 'Impossible d\'obtenir le token OAuth2'
            ];
        }
    }

    if ($error) {
        return [
            'success' => false,
            'error' => "Erreur cURL: $error"
        ];
    }

    $responseData = json_decode($response, true);

    return [
        'success' => ($httpCode == 200),
        'http_code' => $httpCode,
        'response' => $responseData,
        'raw_response' => $response,
        'sent_at_ms' => $sentAtMs,
    ];
}

// ============================================================================
// Apple (APNs) — push VoIP iOS
// ============================================================================

function base64UrlEncode($data) {
    return rtrim(strtr(base64_encode($data), '+/', '-_'), '=');
}

/** Jeton PushKit : 32 octets, transmis par l'app en 64 caractères hexadécimaux. */
function looksLikeApnsToken($token) {
    return (bool)preg_match('/^[0-9a-fA-F]{64}$/', $token);
}

/**
 * openssl_sign() produit une signature ECDSA au format DER ;
 * un JWT ES256 attend r||s bruts (2 x 32 octets).
 */
function ecdsaDerToRaw($der, $partLength = 32) {
    $pos = 0;
    $len = strlen($der);
    if ($len < 8 || ord($der[$pos++]) !== 0x30) return null;
    $seqLen = ord($der[$pos++]);
    if ($seqLen & 0x80) {
        $pos += $seqLen & 0x7f;
    }
    $raw = '';
    for ($i = 0; $i < 2; $i++) {
        if ($pos + 2 > $len || ord($der[$pos++]) !== 0x02) return null;
        $intLen = ord($der[$pos++]);
        $int = ltrim(substr($der, $pos, $intLen), "\x00");
        $pos += $intLen;
        if (strlen($int) > $partLength) return null;
        $raw .= str_pad($int, $partLength, "\x00", STR_PAD_LEFT);
    }
    return $raw;
}

/**
 * Jeton d'authentification APNs (JWT ES256).
 * Apple impose de le réutiliser : pas plus d'un nouveau jeton toutes les 20 minutes
 * (sinon erreur TooManyProviderTokenUpdates), et pas plus vieux que 60 minutes.
 * On le garde donc en cache 50 minutes.
 */
function getApnsJwt($keyFile, $keyId, $teamId) {
    $cacheFile = getenv('APNS_JWT_CACHE') ?: rtrim(sys_get_temp_dir(), '/') . '/celyavox_apns_jwt.json';
    $now = time();

    $cached = @json_decode((string)@file_get_contents($cacheFile), true);
    if (is_array($cached)
        && ($cached['key_id'] ?? null) === $keyId
        && ($cached['team_id'] ?? null) === $teamId
        && !empty($cached['jwt'])
        && $now - (int)($cached['iat'] ?? 0) < 3000) {
        stepDone('apns_jwt', 'cache (âge ' . ($now - (int)$cached['iat']) . 's)');
        return $cached['jwt'];
    }

    $privateKey = openssl_pkey_get_private((string)@file_get_contents($keyFile));
    if (!$privateKey) {
        logError("Clé APNs illisible ou invalide : $keyFile");
        return null;
    }

    $header = base64UrlEncode(json_encode(['alg' => 'ES256', 'kid' => $keyId]));
    $claims = base64UrlEncode(json_encode(['iss' => $teamId, 'iat' => $now]));
    $der = '';
    if (!openssl_sign("$header.$claims", $der, $privateKey, OPENSSL_ALGO_SHA256)) {
        logError('Signature du JWT APNs impossible : ' . openssl_error_string());
        return null;
    }
    $raw = ecdsaDerToRaw($der);
    if ($raw === null) {
        logError('Signature du JWT APNs : format inattendu (la clé est-elle bien une clé EC P-256 .p8 ?)');
        return null;
    }
    $jwt = "$header.$claims." . base64UrlEncode($raw);

    // Écriture atomique, fichier lisible uniquement par l'utilisateur du serveur web.
    $tmp = $cacheFile . '.' . getmypid() . '.tmp';
    if (@file_put_contents($tmp, json_encode(['key_id' => $keyId, 'team_id' => $teamId, 'iat' => $now, 'jwt' => $jwt])) !== false) {
        @chmod($tmp, 0600);
        if (!@rename($tmp, $cacheFile)) {
            @unlink($tmp);
        }
    } else {
        logWarn("Cache JWT APNs non inscriptible : $cacheFile (un nouveau jeton sera créé à chaque push)");
    }

    stepDone('apns_jwt', 'nouveau');
    return $jwt;
}

/** Un envoi HTTP/2 vers APNs. */
function apnsPost($host, $token, $jwt, $topic, $body) {
    $apnsId = null;
    $ch = curl_init("https://$host/3/device/$token");
    curl_setopt($ch, CURLOPT_HTTP_VERSION, CURL_HTTP_VERSION_2_0);
    curl_setopt($ch, CURLOPT_HTTPHEADER, [
        'authorization: bearer ' . $jwt,
        'apns-topic: ' . $topic,
        'apns-push-type: voip',
        'apns-priority: 10',
        // Comme le ttl Android : un push d'appel n'a plus de sens après 30 s.
        'apns-expiration: ' . (time() + 30),
        'content-type: application/json',
    ]);
    curl_setopt($ch, CURLOPT_POST, true);
    curl_setopt($ch, CURLOPT_POSTFIELDS, $body);
    curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
    curl_setopt($ch, CURLOPT_TIMEOUT, 10);
    curl_setopt($ch, CURLOPT_HEADERFUNCTION, function ($ch, $line) use (&$apnsId) {
        if (stripos($line, 'apns-id:') === 0) {
            $apnsId = trim(substr($line, 8));
        }
        return strlen($line);
    });

    $response = curl_exec($ch);
    $httpCode = curl_getinfo($ch, CURLINFO_HTTP_CODE);
    $error = curl_error($ch);
    stepDone('apns_send', "host=$host " . curlTimings($ch));
    if (PHP_VERSION_ID < 80000) {
        curl_close($ch); // inutile à partir de PHP 8, déprécié à partir de 8.5
    }

    $data = json_decode((string)$response, true);
    return [
        'http_code' => $httpCode,
        'curl_error' => $error,
        'reason' => is_array($data) ? ($data['reason'] ?? null) : null,
        'apns_id' => $apnsId,
        'raw_response' => $response,
    ];
}

// Envoi d'un push VoIP iOS (APNs)
function sendApnsVoipNotification($token, $callerid, $callId) {
    $keyFile = getenv('APNS_KEY_FILE');
    $keyId = getenv('APNS_KEY_ID');
    $teamId = getenv('APNS_TEAM_ID');
    $topic = getenv('APNS_TOPIC') ?: 'fr.celya.celyavoxFlutter.voip';
    $env = strtolower(getenv('APNS_ENV') ?: 'production') === 'sandbox' ? 'sandbox' : 'production';

    if (empty($keyFile) || empty($keyId) || empty($teamId)) {
        return ['success' => false, 'error' => 'APNS_KEY_FILE, APNS_KEY_ID ou APNS_TEAM_ID non configuré dans .env'];
    }
    if (!file_exists($keyFile)) {
        return ['success' => false, 'error' => "Clé APNs introuvable: $keyFile"];
    }
    $curlInfo = curl_version();
    if (!defined('CURL_HTTP_VERSION_2_0') || !defined('CURL_VERSION_HTTP2')
        || !($curlInfo['features'] & CURL_VERSION_HTTP2)) {
        return ['success' => false, 'error' => 'cURL sans HTTP/2 (obligatoire pour APNs), version ' . $curlInfo['version']];
    }

    $jwt = getApnsJwt($keyFile, $keyId, $teamId);
    if (!$jwt) {
        return ['success' => false, 'error' => 'Impossible de créer le jeton d\'authentification APNs'];
    }

    $sentAtMs = (int)round(microtime(true) * 1000);

    // Mêmes champs que le push Android (lus par AppDelegate.swift).
    $payload = [
        'aps' => new stdClass(),
        'type' => 'incoming_call',
        'uuid' => $callId,
        'callId' => $callId,
        'callerId' => $callerid,
        'timestamp' => (string)$sentAtMs,
    ];
    $body = json_encode($payload, JSON_UNESCAPED_UNICODE);
    logDebug("APNs env=$env topic=$topic payload: $body");

    $hosts = [
        'production' => 'api.push.apple.com',
        'sandbox' => 'api.sandbox.push.apple.com',
    ];
    $result = apnsPost($hosts[$env], $token, $jwt, $topic, $body);

    // Jeton d'un build lancé depuis Xcode (environnement sandbox) : on retente en sandbox.
    if ($env === 'production' && $result['http_code'] == 400 && $result['reason'] === 'BadDeviceToken') {
        logWarn('APNs production : BadDeviceToken, nouvel essai en sandbox (build de développement ?)');
        $env = 'sandbox';
        $result = apnsPost($hosts[$env], $token, $jwt, $topic, $body);
    }

    if ($result['curl_error']) {
        return ['success' => false, 'error' => 'Erreur cURL: ' . $result['curl_error']];
    }

    $success = ($result['http_code'] == 200);
    return [
        'success' => $success,
        'error' => $success ? null : ('APNs: ' . ($result['reason'] ?? 'réponse inattendue')),
        'http_code' => $result['http_code'],
        'apns_id' => $result['apns_id'],
        'apns_env' => $env,
        'raw_response' => $result['raw_response'],
        'sent_at_ms' => $sentAtMs,
    ];
}

/**
 * Identifiant d'appel transmis par le PBX (valeur de l'en-tête X-Push-Call-Id de l'INVITE,
 * ex. "1796227826.528"). Plusieurs noms acceptés, en chaîne ou en nombre JSON.
 * Un nombre JSON est relu tel qu'écrit dans le corps brut : json_decode() le convertirait
 * en flottant et pourrait en changer l'écriture.
 * Retourne null si aucun identifiant exploitable n'est présent.
 */
function findCallId(array $fields, $rawBody = null) {
    foreach (['callid', 'callId', 'call_id', 'CallId', 'uniqueid', 'uuid'] as $key) {
        if (!array_key_exists($key, $fields)) continue;
        $value = $fields[$key];
        if (is_int($value) || is_float($value)) {
            if (is_string($rawBody)
                && preg_match('/"' . preg_quote($key, '/') . '"\s*:\s*(-?[0-9][0-9.eE+-]*)/', $rawBody, $m)) {
                return $m[1];
            }
            $value = (string)$value;
        }
        if (is_string($value) && trim($value) !== '') {
            return trim($value);
        }
    }
    return null;
}

// Validation du token
function isValidToken($token) {
    // Les tokens FCM font généralement plus de 100 caractères
    return !empty($token) && strlen($token) > 50;
}

// Charger la liste des serveurs autorisés (un domaine par ligne)
function loadAllowedServers($filePath) {
    if (!file_exists($filePath)) {
        return null;
    }

    $lines = file($filePath, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
    $allowed = [];

    foreach ($lines as $line) {
        $trimmed = trim($line);
        if ($trimmed === '' || strpos($trimmed, '#') === 0) {
            continue;
        }
        $allowed[] = strtolower($trimmed);
    }

    return $allowed;
}

// ============================================================================
// MAIN
// ============================================================================
header('Content-Type: application/json');

// Chargement de la configuration
$envPath = __DIR__ . '/.env';
if (!file_exists($envPath)) {
    $WAKE['context']['result'] = 'NO_ENV';
    logError('Fichier .env manquant');
    respond(500, ['success' => false, 'error' => 'Fichier .env manquant']);
}
loadEnv($envPath);
if (getenv('WAKE_LOG_FILE')) {
    $WAKE['log_file'] = getenv('WAKE_LOG_FILE');
}
$WAKE['debug'] = isTruthy(getenv('WAKE_DEBUG'));
stepDone('load_env');

$WAKE['context']['ip'] = $_SERVER['REMOTE_ADDR'] ?? '-';

// Vérifie la méthode HTTP
if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    $WAKE['context']['result'] = 'BAD_METHOD';
    respond(405, ['success' => false, 'error' => 'Méthode non autorisée']);
}

// Récupération du corps (JSON ou form-data)
$rawBody = file_get_contents('php://input');
$decoded = json_decode($rawBody, true);

$server = null;
$token = null;
$callerid = null;
$callId = null;
$platform = null;
$debugParam = null;

if (is_array($decoded)) {
    $server = $decoded['server'] ?? $decoded['serveur'] ?? null;
    $token = $decoded['token'] ?? null;
    $platform = $decoded['platform'] ?? null;
    $callerid = $decoded['callerid'] ?? null;
    $callId = findCallId($decoded, $rawBody);
    $debugParam = $decoded['debug'] ?? null;
}

$server = $server ?? ($_POST['server'] ?? $_POST['serveur'] ?? null);
$token = $token ?? ($_POST['token'] ?? null);
$platform = $platform ?? ($_POST['platform'] ?? null);
$callerid = $callerid ?? ($_POST['callerid'] ?? null);
$callId = $callId ?? findCallId($_POST) ?? findCallId($_GET);
$debugParam = $debugParam ?? ($_POST['debug'] ?? $_GET['debug'] ?? null);

// Champs reçus (noms seulement, jamais les valeurs) : aide à diagnostiquer un paramètre ignoré.
logDebug('Champs reçus: json=[' . (is_array($decoded) ? implode(',', array_keys($decoded)) : '-')
    . '] post=[' . implode(',', array_keys($_POST)) . '] get=[' . implode(',', array_keys($_GET)) . ']'
    . ' content-type=' . ($_SERVER['CONTENT_TYPE'] ?? '-'));

$server = is_string($server) ? trim($server) : '';
$token = is_string($token) ? trim($token) : '';
$callerid = is_string($callerid) ? trim($callerid) : '';
if ($callId === null) {
    // Sans identifiant fourni, l'app ne pourra relier le push à l'INVITE que par le numéro.
    $callId = uniqid();
    logDebug("Aucun identifiant d'appel reçu (callid) : identifiant généré $callId");
}
$requestDebug = $debugParam !== null && isTruthy($debugParam);

// Plateforme : "ios" ou "android". Absente ou inconnue (anciennes versions de l'app,
// PBX qui ne la transmet pas) : déduite de la forme du jeton.
$platform = is_string($platform) ? strtolower(trim($platform)) : '';
if ($platform !== 'ios' && $platform !== 'android') {
    $platform = looksLikeApnsToken($token) ? 'ios' : 'android';
    $platformSource = 'déduite';
} else {
    $platformSource = 'transmise';
}
stepDone('parse_request');

$WAKE['context']['server'] = $server !== '' ? $server : '-';
$WAKE['context']['platform'] = $platform;
$WAKE['context']['callId'] = $callId;
$WAKE['context']['result'] = 'EN_COURS';

if ($server === '') {
    $WAKE['context']['result'] = 'NO_SERVER';
    logWarn('Requête refusée : paramètre server manquant');
    respond(400, ['success' => false, 'error' => 'Paramètre server/serveur requis']);
}

if (!isValidToken($token)) {
    $WAKE['context']['result'] = 'BAD_TOKEN';
    logWarn("Requête refusée : token invalide (server=$server)");
    respond(400, ['success' => false, 'error' => 'Paramètre token manquant ou invalide']);
}

// Validation du serveur appelant
$allowedFile = getenv('ALLOWED_SERVERS_FILE') ?: __DIR__ . '/allowed_servers.txt';
$allowedServers = loadAllowedServers($allowedFile);
stepDone('allowed_servers');

if ($allowedServers === null) {
    $WAKE['context']['result'] = 'NO_ALLOWED_FILE';
    logError("Fichier de serveurs autorisés manquant : $allowedFile");
    respond(500, ['success' => false, 'error' => 'Fichier de serveurs autorisés manquant']);
}

if (!in_array(strtolower($server), $allowedServers, true)) {
    $WAKE['context']['result'] = 'FORBIDDEN';
    logWarn("Serveur non autorisé : $server");
    respond(403, ['success' => false, 'error' => 'Serveur non autorisé']);
}

// Le debug demandé dans la requête n'est accepté que d'un serveur autorisé.
if ($requestDebug) {
    $WAKE['debug'] = true;
}

logInfo("Réveil demandé server=$server platform=$platform ($platformSource) callerid=\"$callerid\" callId=$callId token=" . maskToken($token)
    . ' debug=' . ($WAKE['debug'] ? 'on' : 'off'));

if ($platform === 'ios') {
    $result = sendApnsVoipNotification($token, $callerid, $callId);

    if ($result['success']) {
        $WAKE['context']['result'] = 'OK';
        $WAKE['context']['apns_id'] = $result['apns_id'] ?? '-';
        $WAKE['context']['apns_env'] = $result['apns_env'];
        logInfo("Push APNs envoyé callId=$callId apns_id=" . ($result['apns_id'] ?? '-')
            . ' env=' . $result['apns_env'] . ' sent_at_ms=' . $result['sent_at_ms']);
        respond(200, [
            'success' => true,
            'platform' => 'ios',
            'apns_id' => $result['apns_id'] ?? null,
            'server' => $server,
            'call_id' => $callId,
        ]);
    }

    $WAKE['context']['result'] = 'APNS_ERROR';
    logError(
        'Échec envoi push APNs: ' . ($result['error'] ?? 'Inconnue') .
        ' http=' . ($result['http_code'] ?? '-') .
        ' réponse=' . substr((string)($result['raw_response'] ?? ''), 0, 500)
    );
    respond(500, [
        'success' => false,
        'platform' => 'ios',
        'error' => $result['error'] ?? 'Inconnue',
        'http_code' => $result['http_code'] ?? null,
        'raw_response' => $result['raw_response'] ?? null
    ]);
}

// Android : envoi FCM (inchangé).
$result = sendWakeUpNotification($token, $callerid, $callId);

if ($result['success']) {
    $messageName = $result['response']['name'] ?? null;
    // "projects/x/messages/0:1795…%cbbd…" : la fin est le messageId logué par l'app.
    $WAKE['context']['result'] = 'OK';
    $WAKE['context']['fcm_message'] = $messageName ? basename($messageName) : '-';
    logInfo("Push envoyé callId=$callId fcm_message=" . ($messageName ?? '-') . ' sent_at_ms=' . $result['sent_at_ms']);
    respond(200, [
        'success' => true,
        'message_name' => $messageName,
        'server' => $server,
        'call_id' => $callId,
    ]);
} else {
    $WAKE['context']['result'] = 'FCM_ERROR';
    logError(
        'Échec envoi push: ' . ($result['error'] ?? 'Inconnue') .
        ' http=' . ($result['http_code'] ?? '-') .
        ' réponse=' . substr((string)($result['raw_response'] ?? ''), 0, 500)
    );
    respond(500, [
        'success' => false,
        'error' => $result['error'] ?? 'Inconnue',
        'http_code' => $result['http_code'] ?? null,
        'raw_response' => $result['raw_response'] ?? null
    ]);
}

<?php
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/smartcars-keys.php';

// The signed text names the site, the purpose of the route, a nonce, an expiry and the body, so a
// request made for another site or another route, or one already used, is refused. It starts with a
// prefix of its own, so a signature smartCARS made for anything else (a flight analysis) never verifies
// as a request. The site's URL in the text never comes from the request: a caller chooses the Host
// header it sends, so a request signed for another site could name that site as this one.
define('SIGNED_REQUEST_PREFIX', 'smartcars-airline-v1');
define('SIGNED_REQUEST_EXPIRY_WINDOW_SEC', 300);
define('SIGNED_REQUEST_MAX_CLOCK_SKEW_SEC', 60);
define('SIGNED_REQUEST_MAX_BODY_BYTES', 4096);
define('SIGNED_REQUEST_JSON_DEPTH', 32);
define('SIGNED_REQUEST_MAX_KEY_ID_LENGTH', 64);
define('SIGNED_REQUEST_SIGNATURE_BYTES', 64);
define('SIGNED_REQUEST_SIGNATURE_HALF_BYTES', 32);
define('SIGNED_REQUEST_REASON_SCRIPT_URL', 'script_url');
define('SIGNED_REQUEST_REASON_HEADERS', 'headers');
define('SIGNED_REQUEST_REASON_KEY', 'key');
define('SIGNED_REQUEST_REASON_EXPIRED', 'expired');
define('SIGNED_REQUEST_REASON_SIGNATURE', 'signature');
define('SIGNED_REQUEST_REASON_NONCE', 'nonce');
define('SIGNED_REQUEST_REASON_LATE', 'late');
define('SIGNED_REQUEST_NONCE_TABLE', 'smartCARS3_SignedNonces');
define('SIGNED_REQUEST_DUPLICATE_SQLSTATE_CLASS', '23');
define('AIRLINE_TEST_KEY_FILE', 'smartcars-airline-test-key.pem');
define('AIRLINE_TEST_KEY_ID', 'airline-dev-test');
define('SCRIPT_URL_HANDLER_PATH', '/api/phpvms5/');
define('SCRIPT_URL_MAX_PORT_DIGITS', 5);
define('SCRIPT_URL_MAX_PORT', 65535);
// The SubjectPublicKeyInfo of every P-256 key starts with these bytes (id-ecPublicKey, the curve's OID
// 1.2.840.10045.3.1.7, an uncompressed point) and is 91 bytes long.
define('P256_PUBLIC_KEY_DER_PREFIX', "\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04");
define('P256_PUBLIC_KEY_DER_BYTES', 91);

// strtolower follows the locale before PHP 8.2.
function lowerAscii($text)
{
    return strtr($text, 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', 'abcdefghijklmnopqrstuvwxyz');
}

/**
 * The form of a script URL both sides sign and verify: host[:port]path/, without the scheme, so a site
 * reached over http behind a proxy, with or without its default port or trailing slashes, has one form.
 * Null for a URL that has none. The text is read as smartCARS reads it, never with parse_url, whose
 * answers changed between PHP versions: a URL two readers could take differently (a host that is not a
 * plain DNS name, a signed port, a path with dot segments or characters one of them rewrites) gets no
 * form rather than a form the other side would never sign. An IP address has none either: smartCARS
 * lists an airline under a name.
 */
function canonicalScriptUrl($url)
{
    if (!is_string($url) || preg_match('/\A[\x21-\x7e]+\z/', $url) !== 1 || strpbrk($url, '?#') !== false) {
        return null;
    }
    if (preg_match('/\A[hH][tT][tT][pP][sS]?:\/\/([^\/]*)/', $url, $prefix) !== 1) {
        return null;
    }
    $authority = $prefix[1];
    if (strpos($authority, '@') !== false) {
        return null;
    }
    if (preg_match('/\A([^:]*)(?::([0-9]*))?\z/', $authority, $hostAndPort) !== 1) {
        return null;
    }
    $host = lowerAscii($hostAndPort[1]);
    if (preg_match('/\A[a-z0-9_-]+(?:\.[a-z0-9_-]+)*\.?\z/', $host) !== 1) {
        return null;
    }
    // A name ending in a number is read as an IPv4 address, in any of its spellings.
    if (preg_match('/(?:\A|\.)(?:[0-9]+|0x[0-9a-f]*)\.?\z/', $host) === 1) {
        return null;
    }
    $port = '';
    $portDigits = isset($hostAndPort[2]) ? $hostAndPort[2] : '';
    if ($portDigits !== '') {
        if (strlen($portDigits) > SCRIPT_URL_MAX_PORT_DIGITS || intval($portDigits) > SCRIPT_URL_MAX_PORT) {
            return null;
        }
        $portNumber = intval($portDigits);
        $port = $portNumber === 80 || $portNumber === 443 ? '' : ':' . $portNumber;
    }
    // substr answers false, not '', at the end of the text before PHP 8.
    $path = (string) substr($url, strlen($prefix[0]));
    if (preg_match('/[\\\\"<>^`{}]|\/(?:\.|%2[eE]){1,2}(?:\/|\z)/', $path) === 1) {
        return null;
    }
    return $host . $port . rtrim($path, '/') . '/';
}

/**
 * The module folder's path under the phpVMS root, as '/smartcars' or '/tools/smartcars', with links
 * resolved on both sides. Null when the folder is not inside the root: its URL cannot be told then.
 */
function moduleFolderUrlPath($moduleFolder, $siteRoot)
{
    $module = is_string($moduleFolder) ? realpath($moduleFolder) : false;
    $root = is_string($siteRoot) ? realpath($siteRoot) : false;
    if ($module === false || $root === false) {
        return null;
    }
    $module = str_replace('\\', '/', $module);
    $root = rtrim(str_replace('\\', '/', $root), '/') . '/';
    if (strncmp($module, $root, strlen($root)) !== 0) {
        return null;
    }
    return '/' . substr($module, strlen($root));
}

// The script URL as written, with its scheme: the scriptUrl setting, else phpVMS's SITE_URL and the module
// folder's path under the phpVMS root. Null when neither tells it.
function moduleScriptUrlAsWritten()
{
    $url = scriptUrlSetting();
    if ($url !== '') {
        return $url;
    }
    if (!defined('SITE_URL') || !is_string(SITE_URL) || !defined('SITE_ROOT')) {
        return null;
    }
    $folderPath = moduleFolderUrlPath(dirname(__DIR__, 4), SITE_ROOT);
    if ($folderPath === null) {
        return null;
    }
    return rtrim(trim(SITE_URL), '/') . $folderPath . SCRIPT_URL_HANDLER_PATH;
}

function moduleScriptUrl()
{
    return canonicalScriptUrl(moduleScriptUrlAsWritten());
}

// The dev site mounts a test key beside smartcars-config.php, trusted there only (isDevSite). The release
// archive never holds one either (dev/build-release.sh refuses an archive with a .pem).
function signingKeys()
{
    static $keys = null;
    if ($keys !== null) {
        return $keys;
    }
    $keys = SMARTCARS_AIRLINE_PUBLIC_KEYS;
    $testKeyPath = dirname(__DIR__, 4) . '/' . AIRLINE_TEST_KEY_FILE;
    if (isDevSite() && is_file($testKeyPath)) {
        $pem = file_get_contents($testKeyPath);
        if (is_string($pem) && $pem !== '') {
            error_log('smartCARS: the airline test key ' . AIRLINE_TEST_KEY_FILE . ' is trusted on this dev site');
            $keys[AIRLINE_TEST_KEY_ID] = $pem;
        }
    }
    return $keys;
}

/**
 * The key OpenSSL reads from the PEM, or null unless it is an EC P-256 key: a key of another kind
 * listed by mistake must not verify anything.
 */
function signedRequestPublicKey($pem)
{
    if (!is_string($pem) || !function_exists('openssl_verify') || !defined('OPENSSL_KEYTYPE_EC')) {
        return null;
    }
    // @: an unparsable key is no key; its warning would otherwise reach the answer on a site that shows errors.
    $key = @openssl_pkey_get_public($pem);
    if ($key === false) {
        return null;
    }
    $details = openssl_pkey_get_details($key);
    if (!is_array($details) || !isset($details['type'], $details['key']) || $details['type'] !== OPENSSL_KEYTYPE_EC || !is_string($details['key'])) {
        return null;
    }
    // PHP 7.0 names no curve, so the key as OpenSSL exports it is compared with the bytes every P-256 key starts with.
    $der = base64_decode(preg_replace('/-----[A-Z ]+-----|\s+/', '', $details['key']), true);
    if (!is_string($der) || strlen($der) !== P256_PUBLIC_KEY_DER_BYTES || strncmp($der, P256_PUBLIC_KEY_DER_PREFIX, strlen(P256_PUBLIC_KEY_DER_PREFIX)) !== 0) {
        return null;
    }
    return $key;
}

// The bundled keys only: the capabilities are read before phpVMS is loaded, when isDevSite cannot tell yet,
// and signingKeys keeps the list it first builds.
function canVerifySignedRequests()
{
    foreach (SMARTCARS_AIRLINE_PUBLIC_KEYS as $pem) {
        if (signedRequestPublicKey($pem) !== null) {
            return true;
        }
    }
    return false;
}

function signedRequestText($canonicalScriptUrl, $purpose, $nonce, $expires, $body)
{
    return implode("\n", array(SIGNED_REQUEST_PREFIX, $canonicalScriptUrl, $purpose, $nonce, $expires, $body));
}

/**
 * smartCARS sends the signature as r || s, 32 bytes each; openssl_verify reads the DER form. Null
 * unless the text is exactly 64 bytes with r and s above zero.
 */
function p1363ToDer($raw)
{
    if (!is_string($raw) || strlen($raw) !== SIGNED_REQUEST_SIGNATURE_BYTES) {
        return null;
    }
    $integers = '';
    foreach (str_split($raw, SIGNED_REQUEST_SIGNATURE_HALF_BYTES) as $half) {
        $bytes = ltrim($half, "\x00");
        if ($bytes === '') {
            return null;
        }
        // A DER integer is signed: a set top bit would read as a negative number.
        if ((ord($bytes[0]) & 0x80) !== 0) {
            $bytes = "\x00" . $bytes;
        }
        $integers .= "\x02" . chr(strlen($bytes)) . $bytes;
    }
    // At most 70 bytes, so every length fits the one-byte form.
    return "\x30" . chr(strlen($integers)) . $integers;
}

function signedRequestSignatureDer($signature)
{
    $raw = base64_decode($signature, true);
    // Even strict, base64_decode skips white space and takes missing padding and loose end bits:
    // only the one spelling base64_encode gives is a signature header.
    if ($raw === false || base64_encode($raw) !== $signature) {
        return null;
    }
    return p1363ToDer($raw);
}

/**
 * Null when the request is accepted, else the first check that failed. $headers holds keyId, signature,
 * nonce and expires as the request sent them (null when absent); $purpose is the route's own and
 * $canonicalScriptUrl the site's own, neither read from the request. $recordNonce (nonce, keepUntil)
 * answers true only when it stored a nonce it had not seen, and 'late' when it stored it too late to
 * trust: it runs last, so only a request that verified uses a nonce up, and any other answer refuses
 * the request.
 */
function signedRequestRefusal(array $headers, $body, $purpose, $canonicalScriptUrl, $now, callable $recordNonce, array $publicKeys)
{
    $keyId = isset($headers['keyId']) ? $headers['keyId'] : null;
    $signature = isset($headers['signature']) ? $headers['signature'] : null;
    $nonce = isset($headers['nonce']) ? $headers['nonce'] : null;
    $expiresText = isset($headers['expires']) ? $headers['expires'] : null;
    if (!is_string($keyId) || !is_string($signature) || !is_string($nonce) || !is_string($expiresText)) {
        return SIGNED_REQUEST_REASON_HEADERS;
    }
    if (
        strlen($keyId) > SIGNED_REQUEST_MAX_KEY_ID_LENGTH
        || preg_match('/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/', $keyId) !== 1
        || preg_match('/\A[0-9a-f]{32}\z/', $nonce) !== 1
        || preg_match('/\A[0-9]{1,12}\z/', $expiresText) !== 1
    ) {
        return SIGNED_REQUEST_REASON_HEADERS;
    }
    $der = signedRequestSignatureDer($signature);
    if ($der === null) {
        return SIGNED_REQUEST_REASON_HEADERS;
    }

    $key = signedRequestPublicKey(isset($publicKeys[$keyId]) ? $publicKeys[$keyId] : null);
    if ($key === null) {
        return SIGNED_REQUEST_REASON_KEY;
    }

    // 12 digits pass an int only on a 64-bit PHP; the float compares the same on both.
    $expires = (float) $expiresText;
    if ($expires < $now - SIGNED_REQUEST_MAX_CLOCK_SKEW_SEC || $expires > $now + SIGNED_REQUEST_EXPIRY_WINDOW_SEC + SIGNED_REQUEST_MAX_CLOCK_SKEW_SEC) {
        return SIGNED_REQUEST_REASON_EXPIRED;
    }

    $text = signedRequestText($canonicalScriptUrl, $purpose, $nonce, $expiresText, $body);
    if (openssl_verify($text, $der, $key, OPENSSL_ALGO_SHA256) !== 1) {
        return SIGNED_REQUEST_REASON_SIGNATURE;
    }

    // Kept until the last second this request could still be accepted.
    $recorded = $recordNonce($nonce, intval($expires) + SIGNED_REQUEST_MAX_CLOCK_SKEW_SEC);
    if ($recorded === SIGNED_REQUEST_REASON_LATE) {
        return SIGNED_REQUEST_REASON_LATE;
    }
    if ($recorded !== true) {
        return SIGNED_REQUEST_REASON_NONCE;
    }

    return null;
}

/**
 * True only when the nonce was stored and had not been seen: the table's primary key decides, never a
 * read before the write, so of two copies of a request sent together one is refused. A nonce that
 * cannot be stored (the database is away) answers false like one seen before: a request is never
 * accepted without its nonce on record. One stored too late answers 'late', so a slow host is not
 * logged as a replay.
 */
function recordSignedNonce(Database $database, $nonce, $keepUntil, $now)
{
    // A nonce whose time passed belongs to a request the expiry check refuses. The margin keeps it for
    // another host on the same database whose clock runs behind and would still accept that request.
    $deleted = $database->execute('DELETE FROM ' . SIGNED_REQUEST_NONCE_TABLE . ' WHERE keepUntil < ?', array($now - SIGNED_REQUEST_MAX_CLOCK_SKEW_SEC));
    if ($deleted !== true) {
        // The class only: a database exception's message can carry the statement and its values.
        error_log('smartCARS: the signed request nonces whose time passed could not be deleted' . (is_object($deleted) ? ': ' . get_class($deleted) : ''));
    }
    $stored = $database->execute('INSERT INTO ' . SIGNED_REQUEST_NONCE_TABLE . ' (nonce, keepUntil) VALUES (?, ?)', array($nonce, $keepUntil));
    if ($stored === true) {
        // A request held up past the time the cleanup deletes its nonce at could have found a copy's nonce
        // already deleted; the row stays, for the cleanup.
        return time() <= $keepUntil + SIGNED_REQUEST_MAX_CLOCK_SKEW_SEC ? true : SIGNED_REQUEST_REASON_LATE;
    }
    $isDuplicate = $stored instanceof PDOException && strpos((string) $stored->getCode(), SIGNED_REQUEST_DUPLICATE_SQLSTATE_CLASS) === 0;
    if (!$isDuplicate) {
        error_log('smartCARS: a signed request nonce could not be stored' . (is_object($stored) ? ': ' . get_class($stored) : ''));
    }
    return false;
}

function signedRequestHeader($serverName)
{
    return isset($_SERVER[$serverName]) && is_string($_SERVER[$serverName]) ? $_SERVER[$serverName] : null;
}

function decodeSignedBody($body)
{
    $decoded = json_decode($body, true, SIGNED_REQUEST_JSON_DEPTH, JSON_BIGINT_AS_STRING);
    // An object without keys decodes to the empty list, so it is refused with the lists.
    if (!is_array($decoded) || $decoded === array() || array_keys($decoded) === range(0, count($decoded) - 1)) {
        return null;
    }
    return $decoded;
}

function refuseSignature()
{
    refuse(401, 'Unauthorized', 'signature_refused');
}

/**
 * The body of a request smartCARS signed for this site and for $purpose, decoded. Any other request
 * ends here: every refusal of the signature answers the same, whatever failed, and nothing the request
 * names is looked up before it verified. The body is the bytes as sent, which the signature covers,
 * never $_POST; $rawBody receives those bytes.
 */
function verifiedSignedBody(Database $database, $purpose, &$rawBody = null)
{
    $scriptUrl = moduleScriptUrl();
    if ($scriptUrl === null) {
        error_log('smartCARS: signed request refused: ' . SIGNED_REQUEST_REASON_SCRIPT_URL);
        refuseSignature();
    }

    $body = file_get_contents('php://input', false, null, 0, SIGNED_REQUEST_MAX_BODY_BYTES + 1);
    if (!is_string($body) || strlen($body) > SIGNED_REQUEST_MAX_BODY_BYTES) {
        refuse(400, 'Invalid request', 'invalid_request');
    }

    $now = time();
    $reason = signedRequestRefusal(
        array(
            'keyId' => signedRequestHeader('HTTP_X_SMARTCARS_KEY_ID'),
            'signature' => signedRequestHeader('HTTP_X_SMARTCARS_SIGNATURE'),
            'nonce' => signedRequestHeader('HTTP_X_SMARTCARS_NONCE'),
            'expires' => signedRequestHeader('HTTP_X_SMARTCARS_EXPIRES'),
        ),
        $body,
        $purpose,
        $scriptUrl,
        $now,
        function ($nonce, $keepUntil) use ($database, $now) {
            return recordSignedNonce($database, $nonce, $keepUntil, $now);
        },
        signingKeys()
    );
    if ($reason !== null) {
        // The site's own URL form, to compare with the one smartCARS lists for the airline; nothing of the request.
        error_log('smartCARS: signed request refused: ' . $reason . ' for ' . $scriptUrl);
        refuseSignature();
    }

    $signedBody = decodeSignedBody($body);
    if ($signedBody === null) {
        refuse(400, 'Invalid request', 'invalid_request');
    }
    $rawBody = $body;
    return $signedBody;
}

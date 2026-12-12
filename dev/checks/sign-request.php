<?php
// Dev site only: signs a request as smartCARS would, with the dev test key (dev/checks/lib.sh sign_request).
// It builds the signed text itself, from the script URL form it is given, so it shares no code with the module.

const PRIVATE_KEY_FILE = '/var/www/dev-keys/airline-test-private.pem';
const TEST_KEY_ID = 'airline-dev-test';
const SIGNING_PREFIX = 'smartcars-airline-v1';
const DEFAULT_TTL_SEC = 300;
const NONCE_BYTES = 16;
const SIGNATURE_HALF_BYTES = 32;

function parameter($name, $default)
{
    return isset($_GET[$name]) && is_string($_GET[$name]) ? $_GET[$name] : $default;
}

function failWith($message)
{
    http_response_code(500);
    echo json_encode(array('error' => $message));
    exit;
}

function derToP1363($der)
{
    $offset = 2;
    $raw = '';
    for ($i = 0; $i < 2; $i++) {
        $length = ord($der[$offset + 1]);
        $integer = ltrim(substr($der, $offset + 2, $length), "\x00");
        $raw .= str_pad($integer, SIGNATURE_HALF_BYTES, "\x00", STR_PAD_LEFT);
        $offset += 2 + $length;
    }
    return $raw;
}

header('Content-Type: application/json');

// key=stranger signs with a key made for this one request, which the module has never seen.
$key = parameter('key', 'test') === 'stranger'
    // PHP 7.0's openssl_pkey_new makes no EC key.
    ? openssl_pkey_get_private((string) shell_exec('openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null'))
    : openssl_pkey_get_private((string) @file_get_contents(PRIVATE_KEY_FILE));
if ($key === false) {
    failWith('the signing key could not be read; run dev/make-airline-test-key.sh and dev/setup.sh');
}

$keyId = parameter('keyId', TEST_KEY_ID);
$nonce = parameter('nonce', bin2hex(random_bytes(NONCE_BYTES)));
$expires = parameter('expires', (string) (time() + DEFAULT_TTL_SEC));
$text = implode("\n", array(SIGNING_PREFIX, parameter('scriptUrl', ''), parameter('purpose', ''), $nonce, $expires, file_get_contents('php://input')));
if (!openssl_sign($text, $der, $key, OPENSSL_ALGO_SHA256)) {
    failWith('openssl_sign failed');
}

echo json_encode(array('keyId' => $keyId, 'signature' => base64_encode(derToP1363($der)), 'nonce' => $nonce, 'expires' => $expires));

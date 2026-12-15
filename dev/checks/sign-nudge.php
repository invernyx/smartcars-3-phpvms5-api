<?php
// Dev site only: signs an update nudge as smartCARS would, with the dev nudge test key (dev/checks/lib.sh sign_nudge).
// It builds the signed text itself, so it shares no code with the module.

const PRIVATE_KEY_FILE = '/var/www/dev-keys/nudge-test-private.pem';

header('Content-Type: application/json');

$key = openssl_pkey_get_private((string) @file_get_contents(PRIVATE_KEY_FILE));
if ($key === false) {
    http_response_code(500);
    echo json_encode(array('error' => 'the signing key could not be read; run dev/make-nudge-test-key.sh and dev/setup.sh'));
    exit;
}

$offset = isset($_GET['offset']) && is_string($_GET['offset']) ? intval($_GET['offset']) : 0;
$timestamp = isset($_GET['timestamp']) && is_string($_GET['timestamp']) ? $_GET['timestamp'] : (string) (time() + $offset);
if (!openssl_sign($timestamp . '.' . file_get_contents('php://input'), $signature, $key, OPENSSL_ALGO_SHA256)) {
    http_response_code(500);
    echo json_encode(array('error' => 'openssl_sign failed'));
    exit;
}

echo json_encode(array('timestamp' => $timestamp, 'signature' => base64_encode($signature)));

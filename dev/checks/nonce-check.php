<?php
// Dev site only: stores a nonce through the module's recordSignedNonce as a request that verified at ?acceptedAt
// would, standing in for one whose insert was held up past that time (dev/checks/signed_requests.sh).

const MODULE_DIR = '/var/www/html/smartcars';

header('Content-Type: application/json');
$version = isset($_GET['v']) && is_string($_GET['v']) && preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $_GET['v']) === 1 ? $_GET['v'] : null;
$nonce = isset($_GET['nonce']) && is_string($_GET['nonce']) && preg_match('/\A[0-9a-f]{32}\z/', $_GET['nonce']) === 1 ? $_GET['nonce'] : null;
$acceptedAt = isset($_GET['acceptedAt']) && is_string($_GET['acceptedAt']) && ctype_digit($_GET['acceptedAt']) ? intval($_GET['acceptedAt']) : null;
if ($version === null || $nonce === null || $acceptedAt === null) {
    http_response_code(500);
    echo json_encode(array('error' => 'v, nonce and acceptedAt are required'));
    exit;
}
require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/database.php';
require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/signed-requests.php';

$database = new Database('phpvms', 'db', 'phpvms', 'phpvms');
$keepUntil = $acceptedAt;
echo json_encode(array('isStored' => recordSignedNonce($database, $nonce, $keepUntil, $acceptedAt)));

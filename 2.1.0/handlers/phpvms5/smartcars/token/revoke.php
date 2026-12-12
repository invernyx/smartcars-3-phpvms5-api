<?php
// Not held back while tokens are off: a device that signs out meanwhile must not find its token working
// again once they are switched back on.
$input = signedTokenInput($signedBody, $signedRawBody, 'parseRevokeInput');
try {
    revokeToken($database, $input[TOKEN_KEY_TOKEN]);
} catch (Throwable $e) {
    refuseTokenFailed($e);
}
http_response_code(204);

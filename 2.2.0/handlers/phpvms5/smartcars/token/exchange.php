<?php
// The link token smartCARS keeps for the pilot, from which it asks for each device's. On phpVMS 5 the
// apiKey field carries a live module session of the pilot; a token is never exchanged for another.
answerTokenIssue(
    $database,
    $signedBody,
    $signedRawBody,
    'parseExchangeInput',
    function (array $input) use ($database) {
        $session = $input[TOKEN_KEY_API_KEY];
        return isTokenShaped($session) ? null : sessionPilot($database, $session, false);
    },
    true
);

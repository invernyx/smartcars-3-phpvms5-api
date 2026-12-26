<?php
answerTokenIssue(
    $database,
    $signedBody,
    $signedRawBody,
    'parseTokenInput',
    function (array $input) use ($database) {
        return tokenPilot($database, $input[TOKEN_KEY_TOKEN]);
    },
    false
);

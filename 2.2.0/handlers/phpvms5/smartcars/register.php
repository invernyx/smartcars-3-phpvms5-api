<?php
require_once __DIR__ . '/../assets/registration.php';

$registrationAnswer = answerRegistration($database, $signedBody, $signedRawBody);
http_response_code($registrationAnswer['status']);
echo json_encode($registrationAnswer['payload']);

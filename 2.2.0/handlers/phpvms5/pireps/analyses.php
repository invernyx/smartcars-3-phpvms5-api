<?php
require_once __DIR__ . '/../assets/analyses.php';

// Decoded again from the raw body as objects: api.php decodes it to arrays, which would turn {} into [].
$body = json_decode(file_get_contents('php://input'));
if (!is_object($body))
    error(422, 'A JSON object body is required');

$pirepID = parseAnalysisPirepId(isset($body->pirepID) ? $body->pirepID : null);
$pireps = null;
if ($pirepID !== null) {
    $pireps = $database->fetch('SELECT p.pirepid, d.trackingID FROM ' . dbPrefix . 'pireps AS p LEFT JOIN smartCARS3_PirepData AS d ON d.pirepID = p.pirepid WHERE p.pirepid = ? AND p.pilotid = ?', array($pirepID, $pilotID));
    if ($pireps === null)
        error(500, 'The PIREP could not be read');
}
if ($pireps === null || count($pireps) === 0)
    error(404, 'PIREP not found');
$trackingID = $pireps[0]['trackingID'];

$formatVersion = isset($body->formatVersion) ? $body->formatVersion : null;
if (!is_int($formatVersion) || $formatVersion < 0)
    error(422, 'formatVersion must be an integer >= 0');
if ($formatVersion > ANALYSIS_FORMAT_VERSION_MAX)
    error(422, 'formatVersion must be at most ' . ANALYSIS_FORMAT_VERSION_MAX);

$landingAnalysis = isset($body->landingAnalysis) ? $body->landingAnalysis : null;
$flightScore = isset($body->flightScore) ? $body->flightScore : null;

$values = array(
    'pirepID' => $pirepID,
    'pilotID' => $pilotID,
    'formatVersion' => $formatVersion,
);
foreach (analysisJsonParts() as $key => $column) {
    $values[$column] = null;
    if (!isset($body->{$key}))
        continue;
    $encoded = json_encode($body->{$key}, ANALYSIS_JSON_FLAGS);
    // A number too large for a float decodes to INF, which JSON cannot hold.
    if ($encoded === false)
        error_log('smartCARS: the ' . $key . ' of PIREP ' . $pirepID . ' cannot be stored as JSON (' . json_last_error_msg() . ')');
    else
        $values[$column] = $encoded;
}

// A signed part never fails the upload: one that does not verify leaves the analysis sent beside it.
$publicKeys = analysisPublicKeys();
foreach (analysisSignedParts() as $key => $part) {
    $result = readSignedAnalysis(isset($body->{$key}) ? $body->{$key} : null, $part['kind'], $trackingID, $pilotID, $publicKeys);
    $reason = $result['reason'] === null || $result['detail'] === null ? $result['reason'] : $result['reason'] . ': ' . $result['detail'];
    $verifiedAnalysis = null;
    if ($result['analysis'] !== null) {
        $verifiedAnalysis = json_encode($result['analysis'], ANALYSIS_JSON_FLAGS);
        if ($verifiedAnalysis === false) {
            // A verified analysis that cannot be stored must not leave the flag saying verified.
            $verifiedAnalysis = null;
            $reason = 'error: JSON';
        }
    }
    $values[$part['signed']] = $result['signed'] === null ? null : json_encode($result['signed'], JSON_UNESCAPED_SLASHES);
    $values[$part['verified']] = $verifiedAnalysis !== null ? 1 : 0;
    if ($verifiedAnalysis !== null) {
        $values[$part['analysis']] = $verifiedAnalysis;
        if ($part['kind'] === ANALYSIS_KIND_LANDING)
            $landingAnalysis = $result['analysis'];
    }
    if ($reason !== null)
        error_log('smartCARS: the signed ' . $part['kind'] . ' analysis of PIREP ' . $pirepID . ' is not verified (' . $reason . ')');
}

$values['touchdownRateFpm'] = analysisSummaryNumber(analysisValueAt($landingAnalysis, array('touchdown', 'rateFpm')), ANALYSIS_TOUCHDOWN_RATE_LIMIT);
$values['landingGrade'] = analysisSummaryText(analysisValueAt($landingAnalysis, array('overall')), ANALYSIS_LANDING_GRADE_MAX_LENGTH);
$values['flightScore'] = analysisSummaryNumber(analysisValueAt($flightScore, array('blended')), ANALYSIS_FLIGHT_SCORE_LIMIT);
$values['updatedAt'] = time();

$columns = array_keys($values);
$stored = $database->execute('REPLACE INTO smartCARS3_FlightAnalyses (' . implode(', ', $columns) . ') VALUES (' . implode(', ', array_fill(0, count($columns), '?')) . ')', array_values($values));
if ($stored !== true) {
    $size = 0;
    foreach ($values as $value) {
        if (is_string($value))
            $size += strlen($value);
    }
    // The error number and size only: a database message can quote the stored text.
    $errorNumber = $stored instanceof PDOException && isset($stored->errorInfo[1]) ? $stored->errorInfo[1] : 'unknown';
    error_log('smartCARS: the analyses of PIREP ' . $pirepID . ' (' . $size . ' bytes) could not be stored (MySQL error ' . $errorNumber . ')');
    error(500, 'The analyses could not be stored');
}

echo json_encode(array('status' => 200));

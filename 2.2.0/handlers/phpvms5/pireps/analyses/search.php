<?php
require_once __DIR__ . '/../../assets/analyses.php';

$requested = isset($_POST['pirepIDs']) ? $_POST['pirepIDs'] : null;
if (!is_array($requested))
    error(422, 'pirepIDs is required');
$pirepIDs = array();
foreach ($requested as $value) {
    $id = parseAnalysisPirepId($value);
    if ($id !== null)
        $pirepIDs[] = $id;
}
if (count($pirepIDs) > ANALYSIS_SEARCH_LIMIT)
    error(422, 'At most ' . ANALYSIS_SEARCH_LIMIT . ' pirepIDs are allowed');
$pirepIDs = array_values(array_unique($pirepIDs));

$answer = array();
if ($pirepIDs !== array()) {
    $columns = array_merge(array_values(analysisJsonParts()), array_keys(analysisSignedParts()));
    $rows = $database->fetch('SELECT pirepID, formatVersion, ' . implode(', ', $columns) . ' FROM smartCARS3_FlightAnalyses WHERE pilotID = ? AND pirepID IN (' . implode(', ', array_fill(0, count($pirepIDs), '?')) . ') ORDER BY pirepID', array_merge(array($pilotID), $pirepIDs));
    if ($rows === null)
        error(500, 'The analyses could not be read');
    foreach ($rows as $row) {
        $result = array(
            'pirepID' => (string) $row['pirepID'],
            'formatVersion' => intval($row['formatVersion']),
        );
        foreach (analysisJsonParts() as $key => $column)
            $result[$key] = $row[$column] === null ? null : json_decode($row[$column]);
        foreach (array_keys(analysisSignedParts()) as $key)
            $result[$key] = $row[$key] === null ? null : json_decode($row[$key]);
        $answer[] = $result;
    }
}

$encoded = json_encode($answer, ANALYSIS_JSON_FLAGS);
if ($encoded === false) {
    error_log('smartCARS: the analyses could not be encoded (' . json_last_error_msg() . ')');
    error(500, 'The analyses could not be encoded');
}
echo $encoded;

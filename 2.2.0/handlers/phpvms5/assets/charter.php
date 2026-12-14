<?php
require_once(__DIR__ . '/bids.php');
require_once(__DIR__ . '/core-input.php');

define('CHARTER_FLIGHT_NOTES', 'smartCARS Charter Flight');

function coordinatesToNM($latitudeFrom, $longitudeFrom, $latitudeTo, $longitudeTo, $earthRadius = 3443.92)
{
    // convert from degrees to radians
    $latFrom = deg2rad($latitudeFrom);
    $lonFrom = deg2rad($longitudeFrom);
    $latTo = deg2rad($latitudeTo);
    $lonTo = deg2rad($longitudeTo);
  
    $latDelta = $latTo - $latFrom;
    $lonDelta = $lonTo - $lonFrom;
  
    $angle = 2 * asin(sqrt(pow(sin($latDelta / 2), 2) + cos($latFrom) * cos($latTo) * pow(sin($lonDelta / 2), 2)));
    return $angle * $earthRadius;
}

// Answers array('code' => ..., 'flightnum' => ...), or null when the VA has no enabled airline.
// A charter drops a 3-letter prefix that is no airline; a free flight keeps its whole number then.
function charterFlightNumber(Database $database, $number, $isWholeNumberKept = false)
{
    $flightNumber = $number;
    $airline = array();
    if(preg_match('/^[A-Za-z]{3}/', $number) && strlen($number) > 3)
    {
        $flightNumber = substr($number, 3);
        $airline = fetchBidRows($database, 'SELECT code FROM ' . dbPrefix . 'airlines WHERE code = ? AND enabled = 1', array(substr($number, 0, 3)));
    }
    if($airline === array())
    {
        if($isWholeNumberKept)
            $flightNumber = $number;
        $airline = fetchBidRows($database, 'SELECT code FROM ' . dbPrefix . 'airlines WHERE enabled = 1 ORDER BY id ASC LIMIT 1', array());
    }
    if($airline === array())
        return null;
    return array('code' => $airline[0]['code'], 'flightnum' => $flightNumber);
}

// Answers the new schedule's id, or false.
function insertCharterSchedule(Database $database, array $schedule)
{
    // Database prepares outside its try, so a statement the server rejects throws instead of answering null.
    try {
        $isInserted = $database->execute('INSERT INTO ' . dbPrefix . 'schedules
(code,
flightnum,
depicao,
arricao,
route,
route_details,
aircraft,
flightlevel,
distance,
deptime,
arrtime,
flighttime,
price,
flighttype,
timesflown,
notes,
enabled) VALUES
(:code, :number, :dep, :arr, :route, "", :aircraft, :level, :distance, :deptime, :arrtime, :flighttime, :price, :type, 0, :notes, 0)',
        $schedule);
    } catch (Exception $e) {
        error_log('smartCARS: writing a charter schedule failed: ' . $e->getMessage());
        return false;
    }
    if($isInserted !== true)
        return false;
    return intval($database->getLastInsertID('id'));
}

function removeCharterSchedule(Database $database, $scheduleId)
{
    return runModuleStatement($database, 'DELETE FROM ' . dbPrefix . 'schedules WHERE id = ?', array(intval($scheduleId)));
}

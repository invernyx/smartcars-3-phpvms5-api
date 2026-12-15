<?php
function fetchBidRows(Database $database, $query, $parameters)
{
    $rows = $database->fetch($query, $parameters);
    if ($rows === null) {
        error(500, 'The bookings could not be read');
    }
    return $rows;
}

function findPilotBid(Database $database, $pilotId, $bidId)
{
    $rows = fetchBidRows($database, 'SELECT bidid, routeid FROM ' . dbPrefix . 'bids WHERE pilotid = ? AND bidid = ?', array($pilotId, $bidId));
    return $rows === array() ? null : $rows[0];
}

function requirePilotBid(Database $database, $pilotId, $bidId)
{
    $bid = findPilotBid($database, $pilotId, $bidId);
    if ($bid === null) {
        refuse(404, 'Booking not found', 'booking_not_found');
    }
    return $bid;
}

function requireEnabledAircraft(Database $database, $aircraftId, $status)
{
    $rows = fetchBidRows($database, 'SELECT id FROM ' . dbPrefix . 'aircraft WHERE id = ? AND enabled = 1', array($aircraftId));
    if ($rows === array()) {
        refuse($status, 'Aircraft ' . $aircraftId . ' not found', 'invalid_request');
    }
}

function addBidLikeWebsite(Database $database, $pilotId, $scheduleId)
{
    CodonEvent::Dispatch('bid_preadd', 'Schedules', $scheduleId);

    if (Config::Get('DISABLE_BIDS_ON_BID') == true) {
        $pilotBids = fetchBidRows($database, 'SELECT bidid FROM ' . dbPrefix . 'bids WHERE pilotid = ? LIMIT 1', array($pilotId));
        if ($pilotBids !== array()) {
            return array(409, 'You already have a booking', 'booking_limit');
        }
    }

    $ownBids = fetchBidRows($database, 'SELECT bidid FROM ' . dbPrefix . 'bids WHERE pilotid = ? AND routeid = ? LIMIT 1', array($pilotId, $scheduleId));
    if ($ownBids !== array()) {
        return array(409, 'You have already booked this flight', 'flight_already_booked');
    }

    if (Config::Get('DISABLE_SCHED_ON_BID') == true) {
        $scheduleBids = fetchBidRows($database, 'SELECT bidid FROM ' . dbPrefix . 'bids WHERE routeid = ? LIMIT 1', array($scheduleId));
        if ($scheduleBids !== array()) {
            return array(409, 'A different pilot has already booked this flight', 'flight_already_booked');
        }
    }

    SchedulesData::addBid(intval($pilotId), intval($scheduleId));
    CodonEvent::Dispatch('bid_added', 'Schedules', $scheduleId);

    $added = fetchBidRows($database, 'SELECT bidid FROM ' . dbPrefix . 'bids WHERE pilotid = ? AND routeid = ? ORDER BY bidid DESC LIMIT 1', array($pilotId, $scheduleId));
    if ($added === array()) {
        return array(500, 'The booking could not be saved', 'booking_failed');
    }
    return intval($added[0]['bidid']);
}

function removeBidLikeWebsite(Database $database, $pilotId, $bidId, $routeId)
{
    // removeBid finds the bid through a join on the schedule's aircraft and raises a notice when that row is gone.
    if (SchedulesData::getBid($bidId))
        SchedulesData::removeBid($bidId);
    else
        runModuleStatement($database, 'DELETE FROM ' . dbPrefix . 'bids WHERE bidid = ? AND pilotid = ?', array($bidId, $pilotId));
    // removeBid reports no failure of its DELETE once its own UPDATE succeeded, so the row is checked instead.
    $remaining = $database->fetch('SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid = ?', array($bidId));
    if (is_array($remaining) && $remaining !== array())
        return false;
    // An unreadable row counts as removed: a bid left behind is removed again by a retry, a charter schedule kept for it never is.
    if ($remaining === null)
        error_log('smartCARS: bid ' . $bidId . ' could not be read back after its removal');
    if (!runModuleStatement($database, 'UPDATE ' . dbPrefix . 'schedules SET bidid = 0 WHERE id = ? AND bidid = ?', array($routeId, $bidId)))
        error_log('smartCARS: schedule ' . $routeId . ' is still marked with the removed bid ' . $bidId);
    return true;
}

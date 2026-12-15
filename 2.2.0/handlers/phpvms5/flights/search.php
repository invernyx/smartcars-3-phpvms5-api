<?php
require_once __DIR__ . '/../assets/search.php';

$limit = searchPageLimit(isset($_GET['limit']) ? $_GET['limit'] : null);
$cursor = decodeSearchCursor(isset($_GET['cursor']) ? $_GET['cursor'] : null);
if ($cursor === false)
    refuseInvalidCursor();

sendFlightPage($database, searchScheduleFilter($database, $_GET), $limit, $cursor);

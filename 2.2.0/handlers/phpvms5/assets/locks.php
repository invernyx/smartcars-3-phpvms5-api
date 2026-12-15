<?php
define('FLIGHT_LOCK_TIMEOUT_SECONDS', 10);

function moduleLockName($name)
{
    // GET_LOCK names are server-wide, so the database name keeps two sites on one MySQL server apart.
    return 'smartcars_' . substr(md5(dbName), 0, 8) . '_' . $name;
}

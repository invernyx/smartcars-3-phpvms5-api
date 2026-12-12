<?php
// smartCARS 2.1.0 API
// phpVMS 5 handler
// Requires PHP 7.0 or later

require_once('../core/codon.config.php'); 
require_once('../core/local.config.php');

define('webRoot', dirname(getcwd()));
define('dbName', DBASE_NAME);
define('dbHost', DBASE_SERVER);
define('dbUsername', DBASE_USER);
define('dbPassword', DBASE_PASS);
define('dbPrefix', TABLE_PREFIX);
define('pilotOffset', PILOTID_OFFSET);
define('pilotIDLength', PILOTID_LENGTH);
?>
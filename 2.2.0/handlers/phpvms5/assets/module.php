<?php
require_once __DIR__ . '/tokens.php';
require_once __DIR__ . '/locks.php';

// ---------------------------------------------------------------------------
// Schema
// ---------------------------------------------------------------------------

define('MODULE_SCHEMA_VERSION', 9);
define('SCHEMA_LOCK_WAIT_SECONDS', 3);

function runModuleStatement(Database $database, $statement, $parameters = array())
{
    $result = $database->execute($statement, $parameters);
    if ($result instanceof Exception)
        error_log('smartCARS: ' . $statement . ' failed: ' . $result->getMessage());
    return $result === true;
}

function moduleColumnExists(Database $database, $table, $column)
{
    $columns = $database->fetch('SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?', array($table, $column));
    return $columns !== null && $columns !== array();
}

function addModuleColumn(Database $database, $table, $column, $definition)
{
    if (moduleColumnExists($database, $table, $column))
        return true;
    if (runModuleStatement($database, 'ALTER TABLE ' . $table . ' ADD COLUMN ' . $column . ' ' . $definition))
        return true;
    // A request migrating at the same time may have added it first.
    return moduleColumnExists($database, $table, $column);
}

function moduleIndexExists(Database $database, $table, $index)
{
    $indexes = $database->fetch('SELECT INDEX_NAME FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND INDEX_NAME = ?', array($table, $index));
    return $indexes !== null && $indexes !== array();
}

function addModuleIndex(Database $database, $table, $index, $columns)
{
    if (moduleIndexExists($database, $table, $index))
        return true;
    if (runModuleStatement($database, 'ALTER TABLE ' . $table . ' ADD INDEX ' . $index . ' (' . $columns . ')'))
        return true;
    return moduleIndexExists($database, $table, $index);
}

function moduleSchemaVersion(Database $database)
{
    $schema = $database->fetch('SELECT MAX(version) AS version FROM smartCARS3_Schema');
    if ($schema === null || $schema === array())
        return 0;
    return intval($schema[0]['version']);
}

function migrateModuleSchema(Database $database)
{
    // A new sessions table gets varchar(191): 256 utf8 characters exceed MySQL 5.6's 767-byte key limit.
    $tables = array(
        'smartCARS3_Schema' => 'version INT NOT NULL',
        'smartCARS3_Sessions' => 'pilotID int(11) NOT NULL, sessionID varchar(191) NOT NULL, expiry int(11) NOT NULL, isHashed TINYINT NOT NULL DEFAULT 0, saltFingerprint CHAR(64) NULL, PRIMARY KEY(pilotID, sessionID)',
        'smartCARS3_OngoingFlights' => 'timestamp TIMESTAMP DEFAULT NOW() NOT NULL, pilotID INT(11) NOT NULL, bidID INT(11) NOT NULL, heading FLOAT NOT NULL, latitude FLOAT NOT NULL, longitude FLOAT NOT NULL, PRIMARY KEY (timestamp, pilotID, bidID)',
        'smartCARS3_FlightData' => 'pilotID int(11) NOT NULL, pirepID int(11) NOT NULL, locations MEDIUMBLOB NOT NULL, log MEDIUMBLOB NOT NULL, PRIMARY KEY (pilotID, pirepID)',
        'smartCARS3_BidAircraft' => 'bidID int(11) NOT NULL, aircraftID int(11) NOT NULL, PRIMARY KEY(bidID)',
        'smartCARS3_LoginAttempts' => 'pilotID INT PRIMARY KEY, windowStart INT NOT NULL, failures INT NOT NULL',
        'smartCARS3_FiledFlights' => 'pilotID INT NOT NULL, bidID INT NOT NULL, pirepID INT NOT NULL, filedAt INT NOT NULL, PRIMARY KEY (pilotID, bidID)',
        'smartCARS3_PirepData' => 'pirepID INT NOT NULL PRIMARY KEY, pilotID INT NOT NULL, score TINYINT UNSIGNED NULL, cruiseLevel INT NULL, blockFuel FLOAT NULL, zfw FLOAT NULL, blockOffTime DATETIME NULL, blockOnTime DATETIME NULL, blockTime INT NULL, passengers INT NULL, cargo FLOAT NULL, network VARCHAR(32) NULL, simVersion VARCHAR(64) NULL, filedAt INT NOT NULL',
        'smartCARS3_Flights' => "uuid VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL PRIMARY KEY, pilotID INT NOT NULL, bidID INT NULL, kind VARCHAR(8) NOT NULL, code VARCHAR(3) NULL, flightnum VARCHAR(10) NULL, depicao VARCHAR(4) NULL, arricao VARCHAR(4) NULL, aircraftID INT NULL, route TEXT NULL, cruise INT NULL, diversion VARCHAR(4) NULL, state VARCHAR(10) NOT NULL DEFAULT 'open', pirepID INT NULL, createdAt INT NOT NULL, updatedAt INT NOT NULL, INDEX flightPilotState (pilotID, state), INDEX flightStateUpdated (state, updatedAt)",
        'smartCARS3_FlightAnalyses' => 'pirepID INT NOT NULL PRIMARY KEY, pilotID INT NOT NULL, formatVersion SMALLINT NOT NULL, touchdownRateFpm DECIMAL(8,2) NULL, landingGrade VARCHAR(32) NULL, flightScore DECIMAL(5,2) NULL, landingAnalysis MEDIUMTEXT NULL, flightScoreData MEDIUMTEXT NULL, approachTrail MEDIUMTEXT NULL, takeoffAnalysis MEDIUMTEXT NULL, takeoffTrail MEDIUMTEXT NULL, debrief MEDIUMTEXT NULL, signedLandingAnalysis MEDIUMTEXT NULL, signedTakeoffAnalysis MEDIUMTEXT NULL, landingVerified TINYINT NOT NULL DEFAULT 0, takeoffVerified TINYINT NOT NULL DEFAULT 0, updatedAt INT NOT NULL',
    );
    foreach ($tables as $table => $definition) {
        if (!runModuleStatement($database, 'CREATE TABLE IF NOT EXISTS ' . $table . ' (' . $definition . ')'))
            return false;
    }
    // Named explicitly: an old site's server may default to MyISAM or latin1.
    $ascii = 'CHARACTER SET ascii COLLATE ascii_bin';
    $innoDbTables = array(
        'smartCARS3_Tokens' => "tokenHash CHAR(64) $ascii NOT NULL PRIMARY KEY, pilotID INT NOT NULL, deviceReference VARCHAR(64) $ascii NOT NULL DEFAULT '', isLink TINYINT NOT NULL DEFAULT 0, saltFingerprint CHAR(64) $ascii NOT NULL, createdAt INT NOT NULL, lastUsedAt INT NULL, INDEX tokensPilotDevice (pilotID, deviceReference), INDEX tokensIdle (isLink, lastUsedAt)",
        'smartCARS3_SignedNonces' => "nonce CHAR(32) $ascii NOT NULL PRIMARY KEY, keepUntil INT NOT NULL, INDEX signedNoncesKeepUntil (keepUntil)",
        'smartCARS3_RegistrationEvents' => "id INT NOT NULL AUTO_INCREMENT PRIMARY KEY, kind VARCHAR(16) $ascii NOT NULL, createdAt INT NOT NULL, INDEX registrationEventsKind (kind, createdAt)",
        'smartCARS3_Housekeeping' => "name VARCHAR(32) $ascii NOT NULL PRIMARY KEY, ranAt INT NOT NULL",
        'smartCARS3_AutoUpdate' => "id TINYINT NOT NULL PRIMARY KEY, lastNudgeAt INT NULL, rolledBackVersion VARCHAR(16) $ascii NULL, rolledBackReason VARCHAR(255) NULL, lastResultAt INT NULL, lastResultVersion VARCHAR(16) $ascii NULL, lastResult VARCHAR(255) NULL",
    );
    foreach ($innoDbTables as $table => $definition) {
        if (!runModuleStatement($database, 'CREATE TABLE IF NOT EXISTS ' . $table . ' (' . $definition . ') ENGINE=InnoDB DEFAULT CHARSET=utf8'))
            return false;
    }

    if (!addModuleColumn($database, 'smartCARS3_Sessions', 'isHashed', 'TINYINT NOT NULL DEFAULT 0'))
        return false;
    if (!addModuleColumn($database, 'smartCARS3_Sessions', 'saltFingerprint', 'CHAR(64) NULL'))
        return false;
    // Binds a 1.0.x row to the pilot's password at the upgrade, so a password change ends it like a hashed one.
    if (!runModuleStatement($database, "UPDATE smartCARS3_Sessions s JOIN " . dbPrefix . "pilots p ON p.pilotid = s.pilotID SET s.saltFingerprint = SHA2(CONCAT('smartcars-session|', p.password, '|', p.salt), 256) WHERE s.isHashed = 0 AND s.saltFingerprint IS NULL"))
        return false;
    // A prefix keeps the key within 767 bytes on a 1.0.2 table, whose sessionID is varchar(256); a stored hash is 64 characters.
    if (!addModuleIndex($database, 'smartCARS3_Sessions', 'sessionLookup', 'sessionID(64)'))
        return false;

    if (!addModuleColumn($database, 'smartCARS3_PirepData', 'trackingID', 'VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL'))
        return false;
    if (!addModuleIndex($database, 'smartCARS3_PirepData', 'pirepDataTrackingId', 'trackingID'))
        return false;
    if (!addModuleColumn($database, 'smartCARS3_PirepData', 'plannedArrival', 'VARCHAR(4) NULL'))
        return false;
    // A booked flight's positions are found by its bid; a free flight's (bid 0) by its uuid.
    if (!addModuleColumn($database, 'smartCARS3_OngoingFlights', 'uuid', 'VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL'))
        return false;
    if (!addModuleIndex($database, 'smartCARS3_OngoingFlights', 'ongoingFlightUuid', 'uuid'))
        return false;

    // BLOB holds 64 KiB, less than a long flight's gzipped flight data.
    $flightDataBlobs = $database->fetch("SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_FlightData' AND DATA_TYPE = 'blob'");
    if ($flightDataBlobs === null) {
        error_log('smartCARS: the column types of smartCARS3_FlightData could not be read');
        return false;
    }
    if ($flightDataBlobs !== array() && !runModuleStatement($database, 'ALTER TABLE smartCARS3_FlightData MODIFY locations MEDIUMBLOB NOT NULL, MODIFY log MEDIUMBLOB NOT NULL'))
        return false;

    if (!runModuleStatement($database, 'DELETE FROM smartCARS3_Schema'))
        return false;
    return runModuleStatement($database, 'INSERT INTO smartCARS3_Schema (version) VALUES (?)', array(MODULE_SCHEMA_VERSION));
}

/**
 * True once the tables are current, false when the step failed, null while another request runs it.
 */
function ensureModuleSchema(Database $database)
{
    if (moduleSchemaVersion($database) >= MODULE_SCHEMA_VERSION)
        return true;
    // Without the lock, every request arriving during a long FlightData rebuild would queue its own ALTER.
    $lockName = moduleLockName('schema');
    $lock = $database->fetch('SELECT GET_LOCK(?, ?) AS isObtained', array($lockName, SCHEMA_LOCK_WAIT_SECONDS));
    if ($lock === null) {
        error_log('smartCARS: the lock on updating the module tables could not be taken');
        return false;
    }
    if (intval($lock[0]['isObtained']) !== 1)
        return null;
    try {
        if (moduleSchemaVersion($database) >= MODULE_SCHEMA_VERSION)
            return true;
        return migrateModuleSchema($database);
    } catch (Exception $e) {
        error_log('smartCARS: updating the module tables failed: ' . $e->getMessage());
        return false;
    } finally {
        $database->fetch('SELECT RELEASE_LOCK(?)', array($lockName));
    }
}

// ---------------------------------------------------------------------------
// Sessions
// ---------------------------------------------------------------------------

define('SESSION_LIFETIME_SECONDS', 604800);
define('REGISTRATION_SESSION_LIFETIME_SECONDS', 2592000);

function base64UrlEncode($bytes)
{
    return str_replace(array('+', '/', '='), array('-', '_', ''), base64_encode($bytes));
}

function saltFingerprint(array $pilot)
{
    return hash('sha256', 'smartcars-session|' . $pilot['password'] . '|' . $pilot['salt']);
}

function issueSession(Database $database, array $pilot, $lifetimeSeconds = SESSION_LIFETIME_SECONDS)
{
    try {
        return storeSession($database, $pilot, $lifetimeSeconds);
    } catch (Throwable $e) {
        error(500, 'The session could not be stored');
    }
}

function storeSession(Database $database, array $pilot, $lifetimeSeconds)
{
    $expiry = time() + $lifetimeSeconds;
    $token = base64UrlEncode(json_encode(array('typ' => 'JWT', 'alg' => 'HS256')))
        . '.' . base64UrlEncode(json_encode(array('sub' => intval($pilot['pilotid']), 'exp' => $expiry)))
        . '.' . base64UrlEncode(random_bytes(32));
    tokenStoreExecute(
        $database,
        'INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry, isHashed, saltFingerprint) VALUES (?, ?, ?, 1, ?)',
        array(intval($pilot['pilotid']), hash('sha256', $token), $expiry, saltFingerprint($pilot))
    );
    return array('session' => $token, 'expiry' => $expiry);
}

function findSessionPilot(Database $database, $token)
{
    $session = findSession($database, $token);
    return $session === null ? null : $session['pilot'];
}

/**
 * The pilot of a session or token, with whether the session row was stored raw by 1.0.x and its expiry
 * (null for a token).
 */
function findSession(Database $database, $token)
{
    if (!is_string($token) || $token === '')
        return null;
    try {
        if (isTokenShaped($token)) {
            $pilot = tokenPilot($database, $token);
            return $pilot === null ? null : array('pilot' => $pilot, 'isRaw' => false, 'expiry' => null);
        }
        return sessionRow($database, $token);
    } catch (Throwable $e) {
        error_log('smartCARS: the session could not be checked: ' . describeTokenFailure($e));
        error(500, 'The session could not be checked');
    }
}

function sessionPilot(Database $database, $token, $isRawAccepted = true)
{
    $session = sessionRow($database, $token, $isRawAccepted);
    return $session === null ? null : $session['pilot'];
}

/**
 * A row stored raw by a 1.0.x module is accepted unless $isRawAccepted is false: it is never renewed
 * or exchanged, so it ends at its own expiry.
 */
function sessionRow(Database $database, $token, $isRawAccepted = true)
{
    $tokenHash = hash('sha256', $token);
    $sessions = $isRawAccepted
        ? $database->fetch(
            'SELECT pilotID, sessionID, expiry, isHashed, saltFingerprint FROM smartCARS3_Sessions WHERE expiry >= ? AND ((isHashed = 1 AND sessionID = ?) OR (isHashed = 0 AND sessionID = ?))',
            array(time(), $tokenHash, $token)
        )
        : $database->fetch(
            'SELECT pilotID, sessionID, expiry, isHashed, saltFingerprint FROM smartCARS3_Sessions WHERE expiry >= ? AND isHashed = 1 AND sessionID = ?',
            array(time(), $tokenHash)
        );
    if ($sessions === null)
        throw new RuntimeException('The sessions could not be read');
    foreach ($sessions as $session) {
        $isHashed = intval($session['isHashed']) === 1;
        // The column's collation ignores case, so the exact match is made here.
        if (!hash_equals($isHashed ? $tokenHash : $token, (string) $session['sessionID']))
            continue;
        $pilots = $database->fetch('SELECT * FROM ' . dbPrefix . 'pilots WHERE pilotid = ?', array($session['pilotID']));
        if ($pilots === null)
            throw new RuntimeException('The pilot could not be read');
        if ($pilots === array())
            continue;
        $pilot = $pilots[0];
        // A 1.0.x row has one once the schema step bound it to the password; one without (a 1.0.x module put
        // back after the upgrade, a pilot missing then) is refused, as nothing would end it.
        if ($session['saltFingerprint'] === null || !hash_equals(saltFingerprint($pilot), (string) $session['saltFingerprint']))
            continue;
        return array('pilot' => $pilot, 'isRaw' => !$isHashed, 'expiry' => intval($session['expiry']));
    }
    return null;
}

// ---------------------------------------------------------------------------
// Pilot state
// ---------------------------------------------------------------------------

function pilotRefusal(array $pilot)
{
    $confirmed = intval($pilot['confirmed']);
    if ($confirmed === 0)
        return array(409, 'This pilot account is waiting for approval', 'pilot_pending');
    if ($confirmed === 2)
        return array(403, 'This pilot account was rejected', 'pilot_rejected');

    $statusTypes = Config::Get('PILOT_STATUS_TYPES');
    $retired = intval($pilot['retired']);
    if (!is_array($statusTypes) || !isset($statusTypes[$retired]) || empty($statusTypes[$retired]['canlogin']))
        return array(403, 'This pilot account is suspended', 'pilot_suspended');
    return null;
}

function pilotForSession(Database $database, $sessionID)
{
    $pilot = findSessionPilot($database, $sessionID);
    if ($pilot === null)
        return array('status' => 401, 'message' => 'The session provided is not valid', 'code' => null);
    $refusal = pilotRefusal($pilot);
    if ($refusal !== null)
        return array('status' => $refusal[0], 'message' => $refusal[1], 'code' => $refusal[2]);
    return array('pilotID' => intval($pilot['pilotid']), 'pilot' => $pilot);
}

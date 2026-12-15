<?php
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/locks.php';
require_once __DIR__ . '/signed-requests.php';
require_once __DIR__ . '/tokens.php';

// The body of a register request is the email and the name of the smartCARS account and nothing else:
// the airline, the hub and the state of the pilot are the site's own, as on its registration page.
define('REGISTRATION_KEY_EMAIL', 'email');
define('REGISTRATION_KEY_NAME', 'name');
define('REGISTRATION_EMAIL_MAX_BYTES', 255);
define('REGISTRATION_NAME_MAX_CHARACTERS', 64);
// Quoted names and address literals pass PHP's filter, and a quoted name may hold anything.
define('REGISTRATION_EMAIL_REFUSED_PATTERN', '/[\p{Cc}"\[]/u');
// Controls, line and paragraph separators, and every format character (the direction overrides, the zero
// width space, the byte order mark) but the two joiners some scripts and emoji need: they would hide or
// reorder a name where the VA shows it.
define('REGISTRATION_NAME_REFUSED_PATTERN', '/[\p{Cc}\x{2028}\x{2029}]|(?![\x{200C}\x{200D}])\p{Cf}/u');
// Marks alone, private use, unassigned and noncharacters show nothing either, and the Hangul fillers and the
// braille blank are letters or symbols that draw as a blank.
define('REGISTRATION_NAME_VISIBLE_PATTERN', '/[^\p{Z}\p{Cf}\p{M}\p{Co}\p{Cn}\x{115F}\x{1160}\x{3164}\x{FFA0}\x{2800}]/u');
define('REGISTRATION_NAME_EDGE_SPACES_PATTERN', '/\A[\s\p{Zs}]+|[\s\p{Zs}]+\z/u');
define('REGISTRATION_NAME_SPLIT_PATTERN', '/\A(.+?)[\s\p{Zs}]+([^\s\p{Zs}]+)\z/su');

define('REGISTRATION_EVENTS_TABLE', 'smartCARS3_RegistrationEvents');
define('REGISTRATION_EVENT_CREATED', 'created');
define('REGISTRATION_EVENT_EMAIL_REGISTERED', 'email_registered');
define('REGISTRATION_MAX_PILOTS_PER_HOUR', 30);
// Answers that tell a signed caller an address has a pilot here, so a signing key that leaked cannot be
// used to go through a list of addresses.
define('REGISTRATION_MAX_REGISTERED_ANSWERS_PER_HOUR', 60);
define('REGISTRATION_WINDOW_SECONDS', 3600);
define('REGISTRATION_LOCK_NAME', 'registration');
define('REGISTRATION_LOCK_WAIT_SECONDS', 10);

define('REGISTRATION_UNAVAILABLE_AIRLINE', 'airline');
define('REGISTRATION_UNAVAILABLE_HOME_AIRPORT', 'home_airport');
define('REGISTRATION_UNAVAILABLE_REQUIRED_FIELDS', 'required_fields');
define('REGISTRATION_UNAVAILABLE_BUSY', 'busy');
define('REGISTRATION_UNAVAILABLE_LOCK', 'lock');
define('REGISTRATION_UNAVAILABLE_ADDON', 'addon');
define('REGISTRATION_UNAVAILABLE_STATE', 'state');
define('REGISTRATION_UNAVAILABLE_EMAIL_LENGTH', 'email_length');
define('REGISTRATION_EMAIL_COLUMN_DEFAULT_BYTES', 100);

define('REGISTRATION_PASSWORD_RANDOM_BYTES', 32);
define('REGISTRATION_SALT_RANDOM_BYTES', 16);
define('REGISTRATION_ORIGIN', 'Registration');
define('REGISTRATION_STATUS_PENDING', 'pending');
define('REGISTRATION_CHARSET_PATTERN', '/\A[A-Za-z0-9_]+\z/');
define('REGISTRATION_MODULE_CHARSET', 'utf8');

/**
 * The email and the name a register body carries, or null for a body outside phpVMS 7's rules. The
 * address is trimmed and lowercased; the name is trimmed of every kind of space.
 */
function registrationInput(array $body)
{
    if (count($body) !== 2) {
        return null;
    }
    foreach (array(REGISTRATION_KEY_EMAIL, REGISTRATION_KEY_NAME) as $key) {
        if (!array_key_exists($key, $body) || !is_string($body[$key])) {
            return null;
        }
    }
    $email = registrationEmail($body[REGISTRATION_KEY_EMAIL]);
    $name = registrationName($body[REGISTRATION_KEY_NAME]);
    if ($email === null || $name === null) {
        return null;
    }
    return array(REGISTRATION_KEY_EMAIL => $email, REGISTRATION_KEY_NAME => $name);
}

function registrationEmail($value)
{
    $email = trim($value);
    // Without FILTER_FLAG_EMAIL_UNICODE only ASCII passes, so lowerAscii here and LOWER() in the database
    // agree on every address that gets through.
    if (strlen($email) > REGISTRATION_EMAIL_MAX_BYTES || filter_var($email, FILTER_VALIDATE_EMAIL) === false) {
        return null;
    }
    if (preg_match(REGISTRATION_EMAIL_REFUSED_PATTERN, $email) !== 0) {
        return null;
    }
    return lowerAscii($email);
}

// Read with PCRE rather than mbstring, which a phpVMS 5 site may not have.
function registrationName($value)
{
    if (preg_match('//u', $value) !== 1) {
        return null;
    }
    $name = preg_replace(REGISTRATION_NAME_EDGE_SPACES_PATTERN, '', $value);
    if (!is_string($name)) {
        return null;
    }
    $length = preg_match_all('/./su', $name);
    if ($length < 1 || $length > REGISTRATION_NAME_MAX_CHARACTERS) {
        return null;
    }
    if (preg_match(REGISTRATION_NAME_REFUSED_PATTERN, $name) !== 0 || preg_match(REGISTRATION_NAME_VISIBLE_PATTERN, $name) !== 1) {
        return null;
    }
    return $name;
}

/**
 * phpVMS 5 keeps a first and a last name: the last word is the last name, the words before it the first
 * name, and a name of one word is a first name with an empty last name.
 */
function splitPilotName($name)
{
    if (preg_match(REGISTRATION_NAME_SPLIT_PATTERN, $name, $parts) === 1) {
        return array($parts[1], $parts[2]);
    }
    return array($name, '');
}

/**
 * The airline and the hub a new pilot gets, as the registration page offers them (an enabled airline, a
 * hub), or why none can be chosen.
 */
function registrationPlacement(Database $database)
{
    $airline = registrationAirlineSetting();
    $airlines = $airline === ''
        ? tokenStoreFetch($database, 'SELECT code FROM ' . dbPrefix . 'airlines WHERE enabled = 1 LIMIT 2', array())
        : tokenStoreFetch($database, 'SELECT code FROM ' . dbPrefix . 'airlines WHERE enabled = 1 AND code = ? LIMIT 2', array($airline));
    if (count($airlines) !== 1) {
        return REGISTRATION_UNAVAILABLE_AIRLINE;
    }
    $hub = registrationHubSetting();
    $hubs = $hub === ''
        ? tokenStoreFetch($database, 'SELECT icao FROM ' . dbPrefix . 'airports WHERE hub = 1 LIMIT 2', array())
        : tokenStoreFetch($database, 'SELECT icao FROM ' . dbPrefix . 'airports WHERE hub = 1 AND icao = ? LIMIT 2', array($hub));
    if (count($hubs) !== 1) {
        return REGISTRATION_UNAVAILABLE_HOME_AIRPORT;
    }
    // The registration page refuses a pilot who leaves such a field empty, and smartCARS has no value for it.
    $fields = tokenStoreFetch($database, 'SELECT COUNT(*) AS requiredFields FROM ' . dbPrefix . 'customfields WHERE showonregister = 1 AND required = 1', array());
    if (intval($fields[0]['requiredFields']) > 0) {
        return REGISTRATION_UNAVAILABLE_REQUIRED_FIELDS;
    }
    return array('code' => $airlines[0]['code'], 'hub' => $hubs[0]['icao']);
}

function pilotEmailWidth(Database $database)
{
    $columns = tokenStoreFetch(
        $database,
        'SELECT CHARACTER_MAXIMUM_LENGTH AS width FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?',
        array(dbPrefix . 'pilots', 'email')
    );
    return $columns !== array() && intval($columns[0]['width']) > 0 ? intval($columns[0]['width']) : REGISTRATION_EMAIL_COLUMN_DEFAULT_BYTES;
}

// ---------------------------------------------------------------------------
// Answers
// ---------------------------------------------------------------------------

function registrationAnswer($status, array $payload)
{
    return array('status' => $status, 'payload' => $payload);
}

function registrationRefusal($status, $message, $code)
{
    return registrationAnswer($status, array('message' => $message, 'code' => $code));
}

function registrationUnavailable($reason, $message = 'This VA cannot take registrations from smartCARS as it is set up')
{
    error_log('smartCARS registration unavailable: ' . $reason);
    return registrationRefusal(403, $message, 'registration_unavailable');
}

// The class and the SQLSTATE only: the message of a database or mail error carries the address and the name.
function registrationFailed($failure)
{
    error_log('smartCARS registration failed: ' . describeTokenFailure($failure));
    return registrationRefusal(500, 'The registration failed', 'registration_failed');
}

function tooManyRegistrations()
{
    return registrationRefusal(429, 'Too many registrations from smartCARS, try again later', 'too_many_registrations');
}

function emailRegistered(Database $database)
{
    if (recordRegistrationEvent($database, REGISTRATION_EVENT_EMAIL_REGISTERED) > REGISTRATION_MAX_REGISTERED_ANSWERS_PER_HOUR) {
        return tooManyRegistrations();
    }
    return registrationRefusal(409, 'This email already has a pilot account at this VA', 'email_registered');
}

// ---------------------------------------------------------------------------
// Limits and lock
// ---------------------------------------------------------------------------

function registrationEventCount(Database $database, $kind)
{
    $rows = tokenStoreFetch(
        $database,
        'SELECT COUNT(*) AS events FROM ' . REGISTRATION_EVENTS_TABLE . ' WHERE kind = ? AND createdAt > ?',
        array($kind, time() - REGISTRATION_WINDOW_SECONDS)
    );
    return intval($rows[0]['events']);
}

/**
 * Records one event and answers the count of the hour it is part of: counted on the count this very call
 * gave, requests arriving together cannot all pass a limit read earlier.
 */
function recordRegistrationEvent(Database $database, $kind)
{
    $now = time();
    tokenStoreExecute($database, 'DELETE FROM ' . REGISTRATION_EVENTS_TABLE . ' WHERE createdAt <= ?', array($now - REGISTRATION_WINDOW_SECONDS));
    tokenStoreExecute($database, 'INSERT INTO ' . REGISTRATION_EVENTS_TABLE . ' (kind, createdAt) VALUES (?, ?)', array($kind, $now));
    return registrationEventCount($database, $kind);
}

function isRegistrationLimitReached(Database $database)
{
    return registrationEventCount($database, REGISTRATION_EVENT_CREATED) >= REGISTRATION_MAX_PILOTS_PER_HOUR
        || registrationEventCount($database, REGISTRATION_EVENT_EMAIL_REGISTERED) >= REGISTRATION_MAX_REGISTERED_ANSWERS_PER_HOUR;
}

/**
 * One registration from smartCARS at a time, so two registrations of one address cannot both find it free.
 */
function withRegistrationLock(Database $database, callable $register)
{
    $lockName = moduleLockName(REGISTRATION_LOCK_NAME);
    try {
        $lock = tokenStoreFetch($database, 'SELECT GET_LOCK(?, ?) AS isObtained', array($lockName, REGISTRATION_LOCK_WAIT_SECONDS));
    } catch (Throwable $e) {
        return registrationUnavailable(REGISTRATION_UNAVAILABLE_LOCK);
    }
    if ($lock === array() || $lock[0]['isObtained'] === null) {
        return registrationUnavailable(REGISTRATION_UNAVAILABLE_LOCK);
    }
    if (intval($lock[0]['isObtained']) !== 1) {
        return registrationUnavailable(REGISTRATION_UNAVAILABLE_BUSY, 'Another registration from smartCARS is in progress, try again in a moment');
    }
    try {
        return $register();
    } finally {
        try {
            $database->fetch('SELECT RELEASE_LOCK(?)', array($lockName));
        } catch (Throwable $e) {
            // MySQL frees the lock with the connection at the end of the request anyway.
            error_log('smartCARS: the registration lock could not be released: ' . describeTokenFailure($e));
        }
    }
}

// ---------------------------------------------------------------------------
// Creating the pilot
// ---------------------------------------------------------------------------

/**
 * Runs a step of phpVMS's own code: what it prints (a database error shown in debug mode, a template) would
 * break the JSON answer.
 */
function withoutCoreOutput(callable $step)
{
    $level = ob_get_level();
    ob_start();
    try {
        return $step();
    } finally {
        while (ob_get_level() > $level) {
            ob_end_clean();
        }
    }
}

function isEmailRegistered(Database $database, $email)
{
    $rows = tokenStoreFetch($database, 'SELECT pilotid FROM ' . dbPrefix . 'pilots WHERE LOWER(email) = ? LIMIT 1', array($email));
    return $rows !== array();
}

/**
 * The character set phpVMS's own connection sends text in (DB_CHARSET_NAME, else the server's default):
 * its tables are latin1, so the bytes a name is stored as depend on it, and the website reads a pilot back
 * as it stored one only when the module writes through the same one.
 */
function coreConnectionCharset()
{
    $charset = withoutCoreOutput(function () {
        return DB::get_var('SELECT @@character_set_client');
    });
    if (!is_string($charset) || preg_match(REGISTRATION_CHARSET_PATTERN, $charset) !== 1) {
        throw new RuntimeException('The character set of the phpVMS connection could not be read');
    }
    return $charset;
}

/**
 * Inserts the row RegistrationData::addUser would, with parameters: addUser pastes the address and the hub
 * into its SQL unescaped. The password is random and known to nobody; the pilot sets one with phpVMS's
 * password reset. The salt is random too, where addUser takes it from the time of day: phpVMS's
 * confirmation link accepts the pilot that holds it. The last IP stays empty: the request comes from the smartCARS
 * servers, whose address every such pilot would share, and phpVMS fills it at the pilot's first website sign-in.
 * A row inserted by a call that then fails is deleted.
 */
function insertRegisteredPilot(Database $database, array $values, $salt)
{
    $password = md5(bin2hex(random_bytes(REGISTRATION_PASSWORD_RANDOM_BYTES)) . $salt);
    $isInserted = false;
    $pilotId = 0;
    try {
        withPhpvmsWriteSession($database, function () use ($database, $values, $password, $salt, &$isInserted, &$pilotId) {
            tokenStoreExecute(
                $database,
                'INSERT INTO ' . dbPrefix . 'pilots (firstname, lastname, email, code, location, hub, password, salt, confirmed, joindate, lastip) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, NOW(), \'\')',
                array(
                    ucwords($values['firstname']),
                    ucwords($values['lastname']),
                    $values['email'],
                    strtoupper($values['code']),
                    strtoupper($values['location']),
                    $values['hub'],
                    $password,
                    $salt,
                )
            );
            $isInserted = true;
            $pilotId = intval($database->getLastInsertID());
        });
        if ($pilotId <= 0) {
            throw new RuntimeException('The new pilot has no id');
        }
    } catch (Throwable $e) {
        if ($isInserted) {
            deleteRegisteredPilot($database, $pilotId, $salt);
        }
        throw $e;
    }
    return $pilotId;
}

/**
 * Runs $write with the module's connection set as phpVMS's registration page writes on a non-strict server:
 * the character set of phpVMS's own connection (coreConnectionCharset), and no SQL mode, so a name part past
 * the column's 25 characters is cut and a character latin1 cannot hold is stored as '?', where a strict
 * server would refuse the pilot on every try. Both are put back afterwards.
 */
function withPhpvmsWriteSession(Database $database, callable $write)
{
    $modes = tokenStoreFetch($database, 'SELECT @@SESSION.sql_mode AS sqlMode', array());
    $sqlMode = (string) $modes[0]['sqlMode'];
    tokenStoreExecute($database, 'SET NAMES ' . coreConnectionCharset(), array());
    try {
        tokenStoreExecute($database, "SET SESSION sql_mode = ''", array());
        try {
            $write();
        } finally {
            tokenStoreExecute($database, 'SET SESSION sql_mode = ?', array($sqlMode));
        }
    } finally {
        tokenStoreExecute($database, 'SET NAMES ' . REGISTRATION_MODULE_CHARSET, array());
    }
}

/**
 * Without the id (the insert answered none), the pilot is found by its salt, which is random and set only on
 * that row.
 */
function deleteRegisteredPilot(Database $database, $pilotId, $salt)
{
    try {
        if ($pilotId <= 0) {
            $rows = tokenStoreFetch($database, 'SELECT pilotid FROM ' . dbPrefix . 'pilots WHERE salt = ?', array($salt));
            if (count($rows) !== 1) {
                throw new RuntimeException('The pilot whose registration failed could not be found');
            }
            $pilotId = intval($rows[0]['pilotid']);
        }
        tokenStoreExecute($database, 'DELETE FROM ' . dbPrefix . 'pilots WHERE pilotid = ?', array($pilotId));
    } catch (Throwable $e) {
        error_log('smartCARS registration: a pilot whose registration failed could not be deleted: ' . describeTokenFailure($e));
        return;
    }
    try {
        tokenStoreExecute($database, 'DELETE FROM smartCARS3_Sessions WHERE pilotID = ?', array($pilotId));
    } catch (Throwable $e) {
        // A session row left behind names a pilot that no longer exists, so it signs nobody in.
        error_log('smartCARS registration: the session of a pilot whose registration failed could not be deleted: ' . describeTokenFailure($e));
    }
}

/**
 * What RegistrationData::addUser runs after its insert, then what the registration page runs after addUser,
 * in their order. $_POST holds $values, as the page's events receive the form.
 */
function runRegistrationCoreSteps($pilotId, array $values, $salt)
{
    RanksData::CalculateUpdatePilotRank($pilotId);
    try {
        PilotData::generateSignature($pilotId);
    } catch (Throwable $e) {
        // Only the signature image is missing (a site without GD): the pilot itself is complete.
        error_log('smartCARS registration: the signature image was not drawn: ' . describeTokenFailure($e));
    }
    PilotGroups::addUsertoGroup($pilotId, SettingsData::getSettingValue('DEFAULT_GROUP'));
    RegistrationData::$pilotid = $pilotId;
    RegistrationData::$salt = $salt;

    $pilot = PilotData::getPilotData($pilotId);
    $message = Lang::get('activity.new.pilot');
    foreach ($pilot as $key => $value) {
        $message = str_replace('$' . $key, $value, $message);
    }
    ActivityData::addActivity(array(
        'pilotid' => $pilotId,
        'type' => ACTIVITY_NEW_PILOT,
        'refid' => $pilotId,
        'message' => htmlentities($message),
    ));

    $isAutoConfirmed = Config::Get('PILOT_AUTO_CONFIRM') == true;
    if ($isAutoConfirmed) {
        PilotData::AcceptPilot($pilotId);
        RanksData::CalculatePilotRanks();
    } else {
        RegistrationData::SendEmailConfirm($values['email'], $values['firstname'], $values['lastname']);
    }

    CodonEvent::Dispatch('registration_complete', REGISTRATION_ORIGIN, $_POST);

    $adminEmail = Config::Get('EMAIL_NEW_REGISTRATION');
    if (empty($adminEmail)) {
        $adminEmail = ADMIN_EMAIL;
    }
    Util::SendEmail($adminEmail, 'A user has registered', "The user {$values['firstname']} {$values['lastname']} ({$values['email']}) has registered, and is awaiting confirmation.");

    // The confirmation email is this same template: a pending pilot gets it once.
    if ($isAutoConfirmed) {
        Template::Set('firstname', $values['firstname']);
        Template::Set('lastname', $values['lastname']);
        Template::Set('userinfo', $values);
        Util::SendEmail($values['email'], 'Registration at ' . SITE_NAME, Template::Get('email_registered.tpl', true));
    }

    $feed = new RSSFeed('Latest Pilot Registrations', SITE_URL, 'The latest pilot registrations');
    foreach (PilotData::GetLatestPilots() as $latestPilot) {
        $feed->AddItem(
            'Pilot ' . PilotData::GetPilotCode($latestPilot->code, $latestPilot->pilotid) . ' (' . $latestPilot->firstname . ' ' . $latestPilot->lastname . ')',
            SITE_URL . '/admin/index.php?admin=pendingpilots',
            '',
            ''
        );
    }
    $feed->BuildFeed(LIB_PATH . '/rss/latestpilots.rss');
}

/**
 * An integrity error with the address taken by now is a registration on the website that won the race (on a
 * site that made the address unique); any other failure is the registration's own.
 */
function afterFailedInsert(Database $database, $email, $failure)
{
    $isIntegrityViolation = $failure instanceof PDOException && strpos((string) $failure->getCode(), SIGNED_REQUEST_DUPLICATE_SQLSTATE_CLASS) === 0;
    try {
        if ($isIntegrityViolation && isEmailRegistered($database, $email)) {
            return emailRegistered($database);
        }
    } catch (Throwable $e) {
        return registrationFailed($e);
    }
    return registrationFailed($failure);
}

/**
 * Creates the pilot under the registration lock. Nothing spans phpVMS's steps and the module's in one
 * transaction: a failure before the first of phpVMS's steps ran deletes the pilot, a failure in them keeps
 * what they did and the pilot with it.
 */
function registerPilot(Database $database, array $input, array $placement)
{
    try {
        // Checked again under the lock: requests that waited for it all passed the check before it.
        if (isRegistrationLimitReached($database)) {
            return tooManyRegistrations();
        }
        if (isEmailRegistered($database, $input[REGISTRATION_KEY_EMAIL])) {
            return emailRegistered($database);
        }
    } catch (Throwable $e) {
        return registrationFailed($e);
    }

    list($firstName, $lastName) = splitPilotName($input[REGISTRATION_KEY_NAME]);
    $values = array(
        'firstname' => $firstName,
        'lastname' => $lastName,
        'email' => $input[REGISTRATION_KEY_EMAIL],
        'code' => $placement['code'],
        'hub' => $placement['hub'],
        'location' => '',
    );
    $_POST = $values;

    $salt = bin2hex(random_bytes(REGISTRATION_SALT_RANDOM_BYTES));
    try {
        $isAllowed = withoutCoreOutput(function () {
            return CodonEvent::Dispatch('registration_precomplete', REGISTRATION_ORIGIN, $_POST);
        });
        if ($isAllowed == false) {
            return registrationUnavailable(REGISTRATION_UNAVAILABLE_ADDON);
        }
        // Counted before the pilot exists: a creation that fails still counts toward the limit.
        if (recordRegistrationEvent($database, REGISTRATION_EVENT_CREATED) > REGISTRATION_MAX_PILOTS_PER_HOUR) {
            return tooManyRegistrations();
        }
        $pilotId = insertRegisteredPilot($database, $values, $salt);
    } catch (Throwable $e) {
        return afterFailedInsert($database, $values['email'], $e);
    }

    try {
        $pilots = tokenStoreFetch($database, 'SELECT * FROM ' . dbPrefix . 'pilots WHERE pilotid = ?', array($pilotId));
        if ($pilots === array()) {
            throw new RuntimeException('The new pilot could not be read');
        }
        $session = storeSession($database, $pilots[0], REGISTRATION_SESSION_LIFETIME_SECONDS);
    } catch (Throwable $e) {
        deleteRegisteredPilot($database, $pilotId, $salt);
        return registrationFailed($e);
    }

    try {
        withoutCoreOutput(function () use ($pilotId, $values, $salt) {
            runRegistrationCoreSteps($pilotId, $values, $salt);
        });
        $states = tokenStoreFetch($database, 'SELECT confirmed FROM ' . dbPrefix . 'pilots WHERE pilotid = ?', array($pilotId));
    } catch (Throwable $e) {
        return registrationFailed($e);
    }

    $confirmed = $states === array() ? null : intval($states[0]['confirmed']);
    if ($confirmed === PILOT_ACCEPTED) {
        return registrationAnswer(201, array('pilotId' => $pilotId, 'token' => $session['session']));
    }
    if ($confirmed === PILOT_PENDING) {
        return registrationAnswer(202, array('pilotId' => $pilotId, 'status' => REGISTRATION_STATUS_PENDING, 'token' => $session['session']));
    }
    return registrationUnavailable(REGISTRATION_UNAVAILABLE_STATE);
}

/**
 * The answer to a register request, in phpVMS 7's order. The settings are checked first: a request signed
 * while registration was open can still arrive after it closed.
 */
function answerRegistration(Database $database, array $signedBody, $signedRawBody)
{
    if (!registrationEnabled() || !tokensEnabled()) {
        return registrationRefusal(403, 'This VA does not take registrations from smartCARS', 'registration_closed');
    }
    $input = isTokenBodyReadAsSent($signedBody, $signedRawBody) ? registrationInput($signedBody) : null;
    if ($input === null) {
        return registrationRefusal(400, 'Invalid request', 'invalid_request');
    }
    try {
        // Both limits answer before any address is looked up: past either, a request learns nothing about
        // who has a pilot here.
        if (isRegistrationLimitReached($database)) {
            return tooManyRegistrations();
        }
        $placement = registrationPlacement($database);
        $emailWidth = pilotEmailWidth($database);
    } catch (Throwable $e) {
        return registrationFailed($e);
    }
    if (!is_array($placement)) {
        return registrationUnavailable($placement);
    }
    // phpVMS 5 keeps a shorter address than smartCARS accepts: one cut to fit would name another mailbox.
    if (strlen($input[REGISTRATION_KEY_EMAIL]) > $emailWidth) {
        return registrationUnavailable(REGISTRATION_UNAVAILABLE_EMAIL_LENGTH);
    }
    return withRegistrationLock($database, function () use ($database, $input, $placement) {
        return registerPilot($database, $input, $placement);
    });
}

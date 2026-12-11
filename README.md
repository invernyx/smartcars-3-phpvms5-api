<h1 align="center">smartCARS 3 phpVMS 5 API</h1>
<div align="center">
    <i>Web Script Files for smartCARS 3 in phpVMS 5</i>
</div>

## Introduction
smartCARS 3 is a web-based flight tracking system for virtual airlines. It is a complete rewrite of the original smartCARS system, and is designed to be more flexible and easier to use. This repository contains the web script files for smartCARS 3 in phpVMS 5.

## Requirements
- phpVMS 5.X
    - If you are looking for phpVMS 7 support, please go to the [phpVMS 7 repository](https://github.com/invernyx/smartcars-3-phpvms7-api) instead.
- PHP 7.0 or later
    - phpVMS 5.5.2 itself does not run on PHP 8.
    - With PHP 7.4, phpVMS prints warnings on every page. If PHP's `display_errors` is on, those warnings end up in front of the module's answers and smartCARS cannot read them: keep `display_errors` off on a live site.
- MySQL 5.6 or later
- PHP Database Objects (PDO) Extension
- A database user that can create and alter tables: the module creates and updates its own `smartCARS3_` tables on the first request after an install or an upgrade.
- A webserver that accepts the Authorization header (Apache, nginx, etc.)
    - If you are using a shared hosting provider, you may need to contact them to enable this feature.

## Installation
The smartCARS 3 phpVMS 5 API uses "handlers", which represent the platforms it is communicating with. We support phpVMS 5 in this repository, but custom handlers can be written for other platforms.

For phpVMS 7 support, please go to the [phpVMS 7 repository](https://github.com/invernyx/smartcars-3-phpvms7-api) instead.

### Step 1
Download the latest release zip (`smartcars-phpvms5-api-<version>.zip`) from the [releases page](https://github.com/invernyx/smartcars-3-phpvms5-api/releases). It holds `api.php`, `.htaccess`, `smartcars-config.sample.php`, `LICENSE`, this README and one version folder (`2.0.0`).

### Step 2
Extract the contents of the release zip file to an empty folder which is in the same directory as your installation (a `core` folder should exist in this directory).

On first use the module copies `smartcars-config.sample.php` to `smartcars-config.php` in the same folder. That file holds the site's settings (the charter flight prices) and is never overwritten by an upgrade. If the folder is not writable by the webserver, the sample's values apply until you copy `smartcars-config.sample.php` to `smartcars-config.php` yourself.

### Step 3 (nginx only)
If you are using nginx as your webserver, you will need to serve the smartCARS API as a seperate location, and deny direct access to the version folders and to `smartcars-config.php` (on Apache, the module's `.htaccess` does this). An example configuration is below:

```nginx
location ~ ^/smartcars/[0-9]+\.[0-9]+\.[0-9]+/ {
    deny all;
}

location = /smartcars/smartcars-config.php {
    deny all;
}

location /smartcars/api {
    try_files $uri $uri/ /smartcars/api.php?$query_string;
}
```

Put the `deny` blocks before your PHP location (`location ~ \.php$`): nginx uses the first regular expression location that matches. You will need to modify this configuration to fit your needs and to point to the correct location.

### Step 4
Verify that the installation was successful by visiting the handler file in your browser. You should see a JSON response with the version number of the API and the name of your handler.

Assuming you have placed phpVMS 5 in your `public_html` folder and your API folder is called `smartcars`:
`http://yourdomain.com/smartcars/api/phpvms5/`

This URL will be the "Script URL" option in smartCARS 3 Central when managing your community.

## Upgrading
1. Copy the new release over the module folder: `api.php`, `.htaccess`, `smartcars-config.sample.php` and the new version folder.
2. Charter prices: they now live in `smartcars-config.php` (see Installation, Step 2), not in `charter.php`. If you changed `$pricePerPassenger` or `$pricePerPound` in the old version folder's `flights/charter.php`, copy those values into `smartcars-config.php` now, before the next step.
3. Delete the old version folder (`1.0.2` when upgrading to 2.0.0). The module answers with version 2.0.0; an old folder left behind is dead code on the server.
4. nginx only: add the `deny` blocks of Installation, Step 3.
5. Open the handler URL (Installation, Step 4) to confirm the version. The module's tables are updated on the first smartCARS request after the upgrade (a sign-in, for example), not by the handler URL. If the database user cannot create or alter tables, that request answers `500` "The smartCARS tables could not be created or updated" and the cause is written to PHP's error log.

## Changelog

### 2.0.0

Version 2.0.0 fixes security issues in the session handling and the bookings, makes bookings follow the website's own rules, and makes filing a flight safe to retry. A smartCARS client needs no change: apart from the refusals listed under "Changed behavior", every request and answer stays as it was. Tested on phpVMS 5.5.2 with PHP 7.0 and PHP 7.4 and MySQL 5.7. phpVMS 5.5.2 itself does not run on PHP 8 (its own pages stop with the fatal error `Undefined constant "OBJECT"`), so the module was not tested there.

The major version marks the PHP 7.0 floor and the stricter refusals; a smartCARS client still needs no change.

**Upgrading**

- PHP 7.0 or later is required (1.0.2 asked for PHP 5.6). MySQL 5.6 or later, as before.
- Delete the old `1.0.2` folder after copying the new files. See "Upgrading".
- The charter prices moved from `flights/charter.php` to `smartcars-config.php`, a copy of `smartcars-config.sample.php` the module makes on first use and that upgrades never overwrite. Copy prices you changed in the old `charter.php` into it. If the module folder is read-only, the sample's prices (10 per passenger, 0.10 per pound) apply until you create `smartcars-config.php` by hand.
- nginx users deny the version folders and `smartcars-config.php` too (Installation, Step 3); on Apache the module's `.htaccess` does it.
- The module updates its tables on the first smartCARS request after the upgrade. Sessions from 1.0.2 keep working until they expire, so pilots stay signed in.

**Security**

- Authenticated routes take the pilot from the session row only, never from the pilot id inside the session token, and check the session's expiry, which 1.0.2 did not do outside `pilot/resume` and `pilot/verify`. A session is refused even on a site where the module's tables do not exist yet: 1.0.2 could accept any session there.
- New sessions are made from 32 random bytes (1.0.2 signed them with a key derived from the time), stored as a SHA-256 hash instead of in clear, and end when the pilot's password changes. Sessions issued by 1.0.2 keep working until they expire.
- Every authenticated route checks the pilot's state, not only sign-in: a pilot who is pending, rejected or whose status may not sign in (`PILOT_STATUS_TYPES` `canlogin`, inactive and banned in the default config) is refused with the answers listed under "Changed behavior". 1.0.2 let suspended and banned pilots sign in and fly. A pilot on leave keeps flying.
- Failed sign-ins are limited to 10 a minute per pilot account. Past that, `pilot/login` answers `429` with the code `too_many_attempts` until the minute is over, even with the right password. A username that does not exist is not counted, and `pilot/resume` is not affected. Passwords are compared in constant time.
- `flights/rebook`, `flights/start` and `flights/unbook` act only on the signed-in pilot's own bookings. 1.0.2's `flights/rebook` changed the aircraft of any booking and `flights/start` started any booking.
- Only the module's routes are served: any other path answers `404` before the database is opened, a handler name that is not plain answers `404`, and a `?v=` that is not a version number is ignored. 1.0.2 loaded whatever PHP file under the version folder the URL named, `..` included.
- The `.htaccess` denies direct access to the version folders and to `smartcars-config.php`.
- `flights/charter` no longer creates an airline for an unknown three-letter prefix.
- The tracking id `flights/start` answers comes from a cryptographic random generator.

**Fixed**

- Bids follow the website. `flights/book` and `flights/charter` add the bid through phpVMS (`SchedulesData::addBid`), so the schedule is marked as booked as it is on the website, and fire the `bid_preadd` and `bid_added` events. phpVMS's `DISABLE_SCHED_ON_BID` (on by default) decides whether a schedule another pilot has booked is refused; 1.0.2 always refused it. `DISABLE_BIDS_ON_BID` limits a pilot to one booking; 1.0.2 ignored it. Booking the same schedule twice is refused. `flights/unbook` removes the bid through phpVMS and clears the schedule's booked mark.
- `flights/book` refuses a disabled schedule and an aircraft that does not exist or is disabled; `flights/rebook` and `flights/charter` refuse such an aircraft too.
- `flights/charter` files a flight number with an unknown airline prefix (or the prefix of a disabled airline) under the site's first enabled airline, refuses an unknown airport with `422`, and removes the schedule it created when the booking is refused. A number without a three-letter prefix keeps all its characters as the flight number (1.0.2 dropped the first three).
- Filing a flight is safe to retry. `flights/complete` locks the booking while it files, so two calls cannot file it twice; a second call waits for the first and answers the same PIREP. A retried `flights/complete` for a flight already filed answers the PIREP already filed instead of `404`. The module keeps a record of each filing for 7 days. The lock is taken per site, so two sites on one MySQL server do not wait for each other.
- `flights/complete` answers the id of the PIREP it filed. 1.0.2 answered the pilot's newest PIREP, which could be another one.
- phpVMS 5's own duplicate rule (`PIREP_CHECK_DUPLICATE`, `PIREP_TIME_CHECK`) still applies: a second leg with the same airline code and flight number filed within `PIREP_TIME_CHECK` minutes (1 by default) is not filed again by phpVMS, and `flights/complete` answers it with the first leg's PIREP.
- When filing, phpVMS removes one of the pilot's bids with the flight's code and flight number, not necessarily the one being filed. The module removes the filed bid itself and puts back the pilot's other bid on the same flight number, unless a PIREP of that flight number was filed for the pilot since that bid was booked.
- If a database error stops a step after the PIREP is filed (recording the filing, putting back another bid, storing the flight data; the cause is written to PHP's error log), the PIREP is still filed and answered. A retry of that `flights/complete` may then answer `404` `no_active_flight`, and the pilot's other bid on the same flight number may not be put back.
- `flights/complete` no longer needs a `flights/update` before it (1.0.2 answered `404`) and no longer fails with `500` when no position was recorded. A `flightLog` or `flightData` that is not valid base64, or a `flightData` that is not a JSON list, is refused; 1.0.2 filed a PIREP from a damaged `flightLog`.
- `pireps/search` no longer stops with a fatal error on PHP 7 (it called `str_contains`, which needs PHP 8).
- A missing `Authorization` header, username, password, session or comment no longer puts a PHP notice in front of the answer.
- The module creates and updates its tables once, on the first request, instead of on every call to some routes. A failure answers `500` and writes the cause to PHP's error log. On a fresh install the sessions table uses a 191-character key, so it can be created on MySQL 5.6. The sessions table gains an index on the session, so checking a session no longer reads the whole table.
- An unknown handler answers `404` instead of an empty `500`. The sign-in routes are open whatever their case (1.0.2 asked `pilot/Resume` for a session).

**Changed behavior**

The refusals below that name a code answer `{ "message": "...", "code": "..." }`; the others keep the `{ "message": "..." }` body of 1.0.2.

- Pilot state, on `pilot/login`, `pilot/resume` and every authenticated route: `409` `pilot_pending` "This pilot account is waiting for approval", `403` `pilot_rejected` "This pilot account was rejected", `403` `pilot_suspended` "This pilot account is suspended". `pilot/login` checks it after the password, so a wrong password answers `401` whatever the state; it replaces 1.0.2's `409` "The pilot has not been confirmed with this airline yet". Inactive pilots (`retired` 1 in the default config) are now refused everywhere.
- `pilot/login`: `429` `too_many_attempts` "Too many sign-in attempts, try again in a minute".
- `pilot/verify`: every session or pilot failure is an empty `401` (a missing, malformed, unknown or expired session, or a pilot refused for their state), where 1.0.2 answered `400` or `401` with a message. A database error while checking the session answers `500` "The session could not be checked" instead.
- Sessions: `401` "The session provided is not valid" on authenticated routes, and "The session given was not valid" on `pilot/resume`, also for an expired session and one ended by a password change.
- `pilot/resume`: a session whose header or payload cannot be decoded (was `400` "The session provided was not in valid JWT format"), one with another `alg` or `typ` or without `sub` or `exp` (was `401` "The session given was not signed by this website") and one whose pilot no longer exists (was `500`) all answer `401` "The session given was not valid". A session that is not three dot-separated parts still answers `400`.
- `flights/book`: `404` `invalid_request` "A flight with this ID could not be found" (also for a disabled schedule); `400` `invalid_request` "Aircraft N not found"; `409` `booking_limit` "You already have a booking" (`DISABLE_BIDS_ON_BID`); `409` `flight_already_booked` "You have already booked this flight", or "A different pilot has already booked this flight" only while `DISABLE_SCHED_ON_BID` is on.
- `flights/rebook`: `404` `booking_not_found` "Booking not found"; `400` `invalid_request` "Aircraft N not found"; `500` `booking_failed` "The booking could not be saved" when the aircraft could not be stored (1.0.2 answered a success).
- `flights/start`: `404` `booking_not_found` "Booking not found".
- `flights/unbook`: `404` `booking_not_found` "Booking not found" (was "No bids with the given ID were found").
- `flights/charter`: `422` `unknown_airport` "Airport X not found" (was `400` "Departure or arrival airport not found."); `422` `invalid_request` "Aircraft N not found"; `422` `invalid_request` "No airline is available for charter flights"; `409` `booking_limit` "You already have a booking".
- `flights/book` and `flights/charter`: `500` `booking_failed` "The booking could not be saved" when phpVMS did not store the bid. `flights/book` also answers it, and removes the bid, when the chosen aircraft could not be stored (a bid that cannot be removed either is written to PHP's error log); an aircraft left from an earlier bid with the same id is replaced.
- `flights/complete`: `200` with the PIREP already filed on a retry; `404` `no_active_flight` "There is no ongoing flight"; `422` `invalid_request` "Invalid flight log" or "Invalid flight data" (was `400`); `409` `flight_busy` "This flight is being filed, try again in a moment" when the booking stays locked for 10 seconds.
- `flights/cancel`: `409` `flight_already_filed` "This flight has already been filed" for a flight already filed (was `404`); `404` `no_active_flight` "There is no ongoing flight"; `409` `flight_busy`.
- `flights/update`: an empty `200` that changes nothing for a flight already filed (was `404`); `404` `no_active_flight` "There is no ongoing flight" (was "There is flight with the specified bid ID").
- A path that is not a module route: `404` "The handler provided could not be found".
- A database error on the session, sign-in, booking and filing routes answers `500` with a message (for example "The session could not be checked", "The bookings could not be read", "The booking could not be removed", "The flight could not be checked", "The sign-in attempts could not be read"), where 1.0.2 carried on as if nothing was found or stopped with a PHP error. A database error while checking a session no longer answers `401`, so it does not sign the pilot out.

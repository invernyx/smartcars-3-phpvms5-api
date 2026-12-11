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

On first use the module copies `smartcars-config.sample.php` to `smartcars-config.php` in the same folder. That file holds the site's settings (see "Settings") and is never overwritten by an upgrade. If the folder is not writable by the webserver, the sample's values apply until you copy `smartcars-config.sample.php` to `smartcars-config.php` yourself.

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

## Settings

The site's settings live in `smartcars-config.php` beside `api.php` (see Installation, Step 2). A setting missing from it takes the value of `smartcars-config.sample.php`.

- **Aircraft name** (`aircraftName`): the aircraft name `data/aircraft` sends. `plain` (default): the aircraft's full name. `detailed`: the full name followed by its registration, `Boeing 737-800 (N738VM)`. Any other value reads as `plain`.
- **Charter prices** (`charter`): `pricePerPassenger` (default 10) and `pricePerPound` (default 0.10), the price set on the schedule `flights/charter` creates, per passenger for a passenger charter and per pound for a cargo charter.

## Capabilities

`GET /` answers `capabilities`, the optional features this module supports: `arrival-search` (`flights/search/arrivals`), `flight-destinations` and `destination-routes` (`flights/destinations`, the arrivals of a departure and the routes of a search), and `flight-phases` (`flights/update` takes smartCARS 4's generic phase names). Each route behind one also names it in the `X-SmartCARS-Capability` response header, for `OPTIONS` and `HEAD` too; `flight-phases` has no route of its own and is named on `GET /`. `OPTIONS` and `HEAD` never open the database, and `GET /` reads none of the module's tables (phpVMS's own configuration loading, which every other request goes through too, still connects to it).

## Units

Every distance the module sends is in nautical miles, rounded to one decimal (the flights of `flights/search`, `flights/search/arrivals` and `flights/bookings`, the routes of `flights/destinations`, `pireps/search` and `pireps/latest`), and every distance it receives is read as nautical miles (the search filters, `distanceFlown` on `flights/complete`, `distanceRemaining` on `flights/update`), converted from and to the airline's `UNITS` (`nm`, `mi` or `km`; any other value reads as `nm`). `flights/update` stores the remaining distance for the ACARS map, and `flights/charter` the distance of the schedule it creates, in the airline's unit. Cargo is in lbs on the wire, converted from and to kg when phpVMS's `CARGO_UNITS` is `kg` or `kgs`.

## Error codes

A refusal answers `{ "message": "...", "code": "..." }`. `message` is the reason, readable by the pilot. `code` is a stable code for the reason, so a client can say what happened and what to do next. A missing or wrong session (`401`), a wrong method (`405`), a PIREP `pireps/details` does not find (`404`) and an unexpected server error (`500`) carry the message only.

| Code                    | Status | When                                                                                                                                                                                                                           | Routes                                                   |
| ----------------------- | ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------- |
| `invalid_request`       | `400`  | the request data is missing or of the wrong type, a search cursor cannot be read, a PIREP status filter is unknown, an update value is negative, the aircraft does not exist or is disabled (`flights/book`, `flights/rebook`) | every route that reads request data                      |
| `invalid_request`       | `404`  | the flight to book does not exist or is disabled                                                                                                                                                                               | `flights/book`                                           |
| `invalid_request`       | `422`  | the aircraft does not exist or is disabled, or the site has no airline for a charter; the flight log or data cannot be read                                                                                                    | `flights/charter`, `flights/complete`                    |
| `unknown_airport`       | `422`  | an airport the request names is not in the site's data                                                                                                                                                                         | `flights/charter`                                        |
| `booking_not_found`     | `404`  | the booking is not one of the pilot's                                                                                                                                                                                          | `flights/rebook`, `flights/start`, `flights/unbook`      |
| `booking_limit`         | `409`  | the pilot already has a booking while `DISABLE_BIDS_ON_BID` is on                                                                                                                                                              | `flights/book`, `flights/charter`                        |
| `flight_already_booked` | `409`  | the pilot already booked the flight, or another pilot did while `DISABLE_SCHED_ON_BID` is on                                                                                                                                   | `flights/book`                                           |
| `booking_failed`        | `500`  | phpVMS did not store the bid, or the chosen aircraft could not be stored (this module only)                                                                                                                                    | `flights/book`, `flights/rebook`, `flights/charter`      |
| `no_active_flight`      | `404`  | the pilot has no such flight                                                                                                                                                                                                   | `flights/update`, `flights/cancel`, `flights/complete`   |
| `flight_already_filed`  | `409`  | the flight was filed already                                                                                                                                                                                                   | `flights/cancel`                                         |
| `flight_busy`           | `409`  | the flight is being filed by another call and stayed locked for 10 seconds (this module only)                                                                                                                                  | `flights/cancel`, `flights/complete`                     |
| `pilot_pending`         | `409`  | the pilot account is waiting for approval                                                                                                                                                                                      | `pilot/login`, `pilot/resume`, every authenticated route |
| `pilot_rejected`        | `403`  | the pilot account was rejected                                                                                                                                                                                                 | `pilot/login`, `pilot/resume`, every authenticated route |
| `pilot_suspended`       | `403`  | the pilot's status may not sign in (`PILOT_STATUS_TYPES` `canlogin`; inactive and banned in the default config)                                                                                                                | `pilot/login`, `pilot/resume`, every authenticated route |
| `too_many_attempts`     | `429`  | 10 failed sign-ins for the pilot account in the last minute                                                                                                                                                                    | `pilot/login`                                            |

The codes are the phpVMS 7 module's wherever the case is the same; `booking_failed` and `flight_busy` are this module's own. A client falls back to the message for a code it does not know.

## Limitations

- Flights and bookings carry no `extensions`: phpVMS 5 has no schedule custom fields. Pilots do (`pilot/login`, `pilot/resume` and `pilot/verify` send them).
- An aircraft's `restriction` is only ever `rank`: phpVMS 5 has no type ratings.
- `iata-flight-types` is not listed, since phpVMS 5's flight types (P, C, H) are not IATA letters, so smartCARS 4 sends whole-hour flight time filters to `flights/search` and to the routes of `flights/destinations`; `flights/search/arrivals` gets decimal hours.
- phpVMS 5's `SCHEDULES_ONLY_LAST_PIREP` (the website shows only the flights from the pilot's last arrival airport) is not applied to the searches, as before.
- `flights/update` values phpVMS 5 has no column for are ignored: `uuid`, `simVersion`, `ias`, `verticalSpeed`, `altitudeAgl`, `mach`, `headingTrue`, `headingMagnetic`, `pitch`, `bank`, `transponder`, `autopilot`, `fuelFlow`, `fuel`, `simTime`, `flightTime` and `distanceFlown`, and any other value the API reference does not describe.
- The richer filed flight (`score`, `cruiseLevel`, `blockFuel`, `zfw`, the block times, `blockTime`, `passengers`, `cargo`, `network`, `simVersion`) is kept in the module's own table, `smartCARS3_PirepData`: phpVMS 5's website and admin pages do not show it. The module never creates or writes phpVMS 5 PIREP custom fields, so the airline's own PIREP form is untouched. smartCARS shows the score on its PIREP lists. A value its column cannot hold is dropped, the rest of the row kept; `network` and `simVersion` are kept only when they are printable ASCII and fit their 32 and 64 characters.
- `passengers` or `cargo` of 0 is filed as a load of 0, which phpVMS treats as not set: it computes a load from its load factor instead. The passengers and cargo sent are not capped at the aircraft's capacity, as in the phpVMS 7 module.

## Changelog

### 2.0.0

Version 2.0.0 hardens the session handling and the bookings, makes bookings follow the website's own rules, and makes filing a flight safe to retry. It also brings what the phpVMS 7 module 2.0 to 2.1 offers that needs no record of a flight in progress: a paged schedule search with arrival search and destinations, lists that are not downloaded again when unchanged, the filing status, a richer filed flight and the score on PIREP lists. A smartCARS client needs no change: smartCARS 4 turns the new features on from the capabilities the module lists, and smartCARS 3 sees only the changes listed under "Changed behavior". Tested on phpVMS 5.5.2 with PHP 7.0 and PHP 7.4 and MySQL 5.7; MySQL 5.6 and a live smartCARS session against the module are still to be checked. phpVMS 5.5.2 itself does not run on PHP 8 (its own pages stop with the fatal error `Undefined constant "OBJECT"`), so the module was not tested there.

The major version marks the PHP 7.0 floor and the stricter refusals.

**Upgrading**

- PHP 7.0 or later is required (1.0.2 asked for PHP 5.6). MySQL 5.6 or later, as before.
- Delete the old `1.0.2` folder after copying the new files. See "Upgrading".
- The charter prices moved from `flights/charter.php` to `smartcars-config.php`, a copy of `smartcars-config.sample.php` the module makes on first use and that upgrades never overwrite. Copy prices you changed in the old `charter.php` into it. If the module folder is read-only, the sample's prices (10 per passenger, 0.10 per pound) apply until you create `smartcars-config.php` by hand.
- nginx users deny the version folders and `smartcars-config.php` too (Installation, Step 3); on Apache the module's `.htaccess` does it.
- The module updates its tables on the first smartCARS request after the upgrade, and creates a new one, `smartCARS3_PirepData`, for the values of the filed flights. Sessions from 1.0.2 keep working until they expire, so pilots stay signed in.
- `smartcars-config.php` holds the new `aircraftName` setting (see "Settings"). It defaults to `plain`, the name 1.0.2 sent.
- On a `mi` or `km` airline, smartCARS now shows distances in nautical miles (see "Units" and "Changed behavior").

**Added**

- Capabilities: `GET /` lists `arrival-search`, `destination-routes`, `flight-destinations` and `flight-phases`, and the routes behind them send the `X-SmartCARS-Capability` header, for `OPTIONS` and `HEAD` too (see "Capabilities").
- `flights/search` is paged: it orders the flights by route (the great-circle distance between the two airports, shortest first, a flight whose airport is unknown or at 0/0 last, then departure, arrival and schedule id), and every answer, an empty one included, carries `X-SmartCARS-Total-Flights` and `X-SmartCARS-Total-Routes`, plus `X-SmartCARS-Next-Cursor` when more flights follow; the cursor is sent back as `cursor` for the next page. `limit` defaults to and is capped at 250 (was 100).
- `POST flights/search/arrivals`: flights from any of several departure airports, to any of several arrival airports, flown by any of several aircraft, in the same order and pages, or at most `perArrivalLimit` flights per arrival airport (that answer is not paged and carries no totals, as in the phpVMS 7 module). Each of the three lists holds at most 1000 entries; a longer one answers `400` `invalid_request`.
- `GET flights/destinations`: the arrival airports served from a departure with their number of flights, or with `routes=1` every route of a search (at most 2000) with its number of flights, shortest distance and shortest and longest flight time.
- `data/airports` and `data/aircraft` send an `ETag` and answer `304` with no body when `If-None-Match` holds it, so smartCARS does not download an unchanged list again. The aircraft list depends on the pilot, so its tag does too. A `-gzip`, `-br` or `-deflate` suffix a compressing web server (Apache's `mod_deflate`) adds inside the quotes is ignored, so the tag still matches behind it.
- `data/aircraft` sends `restriction`: `rank` when `RESTRICT_AIRCRAFT_RANKS` is on and the aircraft's rank level is above the pilot's, else `null`. Its `name` follows the new `aircraftName` setting.
- `flights/complete` answers the PIREP's `status` (`pending`, `accepted` or `rejected`, read after filing, so a phpVMS add-on that accepts PIREPs at filing shows), also on a retry.
- `flights/complete` keeps the richer filed flight smartCARS 4 sends: `score`, `cruiseLevel`, `blockFuel`, `zfw`, `blockOffTime`, `blockOnTime`, `blockTime`, `passengers`, `cargo`, `network` and `simVersion`, in the new `smartCARS3_PirepData` table. A failure to write it is logged and does not fail the filing. When phpVMS takes the filing as a duplicate and the earlier PIREP is answered, nothing of this filing is written onto it.
- `flights/complete` files the `passengers` sent (flight types P and H) or the `cargo` sent (type C, converted to `CARGO_UNITS`) as the PIREP's load, and `distanceFlown` as its distance, converted to the airline's unit; without them phpVMS computes them as before.
- `pireps/search` and `pireps/latest` send the PIREP's `score`, `null` for a PIREP filed without one.
- `flights/update` accepts the generic phase names `PRE_FLIGHT`, `TAXI_OUT`, `TAXI_IN` and `COMPLETE`, shown on the ACARS map as "Boarding", "Taxi", "Taxi to gate" and "Deboarding", and `paused` true shows "Paused".
- `pilot/login`, `pilot/resume` and `pilot/verify` send the pilot's custom field values as `extensions` (`{ "fields": { "<title>": "<value>" } }`, private fields included, absent when none or over 16 KiB).
- Flights and bookings send `alternateAirport: null`.
- The PIREP's `source` and the ACARS `client` name the client and its version: `smartCARS 3`, or `smartCARS <major>` for a `smartCARS/<major>` User-Agent with major 4 or later, followed by the User-Agent's comment in parentheses (1 to 20 letters, digits, spaces, `.`, `-` or `_`, starting with a letter or digit), shortened to fit phpVMS's 25 and 20 characters.

**Security**

- Authenticated routes take the pilot from the session row only, never from the pilot id inside the session token, and check the session's expiry. A session is refused on a site where the module's tables do not exist yet.
- New sessions are made from 32 random bytes, stored as a SHA-256 hash instead of in clear, and end when the pilot's password changes. Sessions issued by 1.0.2 keep working until they expire.
- Every authenticated route checks the pilot's state, not only sign-in: a pilot who is pending, rejected or whose status may not sign in (`PILOT_STATUS_TYPES` `canlogin`, inactive and banned in the default config) is refused with the answers listed under "Changed behavior". A pilot on leave keeps flying.
- Failed sign-ins are limited to 10 a minute per pilot account. Past that, `pilot/login` answers `429` with the code `too_many_attempts` until the minute is over, even with the right password. A username that does not exist is not counted, and `pilot/resume` is not affected. Passwords are compared in constant time.
- `flights/rebook`, `flights/start` and `flights/unbook` act only on the signed-in pilot's own bookings.
- Only the module's routes are served: any other path answers `404` before the database is opened, a handler name that is not plain answers `404`, and a `?v=` that is not a version number is ignored.
- The `.htaccess` denies direct access to the version folders and to `smartcars-config.php`.
- `flights/charter` no longer creates an airline for an unknown three-letter prefix.
- The tracking id `flights/start` answers comes from a cryptographic random generator.

**Fixed**

- Bids follow the website. `flights/book` and `flights/charter` add the bid through phpVMS (`SchedulesData::addBid`), so the schedule is marked as booked as it is on the website, and fire the `bid_preadd` and `bid_added` events. phpVMS's `DISABLE_SCHED_ON_BID` (on by default) decides whether a schedule another pilot has booked is refused; 1.0.2 always refused it. `DISABLE_BIDS_ON_BID` limits a pilot to one booking; 1.0.2 ignored it. Booking the same schedule twice is refused. `flights/unbook` removes the bid through phpVMS and clears the schedule's booked mark.
- `flights/book` refuses a disabled schedule and an aircraft that does not exist or is disabled; `flights/rebook` and `flights/charter` refuse such an aircraft too.
- `flights/charter` files a flight number with an unknown airline prefix (or the prefix of a disabled airline) under the site's first enabled airline, refuses an unknown airport with `422`, and removes the schedule it created when the booking is refused. A number without a three-letter prefix keeps all its characters as the flight number (1.0.2 dropped the first three).
- Filing a flight is safe to retry. `flights/complete` locks the booking while it files, so two calls cannot file it twice; a second call waits for the first and answers the same PIREP. A retried `flights/complete` for a flight already filed answers the PIREP already filed instead of `404`. The module keeps a record of each filing for 7 days. The lock is taken per site, so two sites on one MySQL server do not wait for each other.
- `flights/complete` answers the id of the PIREP it filed. 1.0.2 answered the pilot's newest PIREP, which could be another one.
- phpVMS 5's own duplicate rule (`PIREP_CHECK_DUPLICATE`, `PIREP_TIME_CHECK`) still applies: a second leg with the same airline code and flight number filed within `PIREP_TIME_CHECK` minutes (1 by default) is not filed again by phpVMS, and `flights/complete` answers it with the first leg's PIREP. The second leg's flight data (its log and positions) is not stored on that PIREP either, so `pireps/details` keeps showing the first leg's (1.0.2 stored it there when the first leg was filed on the website).
- When filing, phpVMS removes one of the pilot's bids with the flight's code and flight number, not necessarily the one being filed. The module removes the filed bid itself and puts back the pilot's other bid on the same flight number, unless the pilot has another PIREP of that code and flight number filed on or after the day that bid was booked (phpVMS stores only the booking's date, not its time), even one filed earlier that day or for another bid; that bid then stays removed, as it would be on the phpVMS website.
- If a database error stops a step after the PIREP is filed (recording the filing, putting back another bid, storing the flight data; the cause is written to PHP's error log), the PIREP is still filed and answered. A retry of that `flights/complete` may then answer `404` `no_active_flight`, and the pilot's other bid on the same flight number may not be put back.
- `flights/complete` no longer needs a `flights/update` before it (1.0.2 answered `404`) and no longer fails with `500` when no position was recorded. A `flightLog` or `flightData` that is not valid base64, or a `flightData` that is not a JSON list, is refused; 1.0.2 filed a PIREP from a damaged `flightLog`.
- `pireps/search` no longer stops with a fatal error on PHP 7 (it called `str_contains`, which needs PHP 8).
- A missing `Authorization` header, username, password, session or comment no longer puts a PHP notice in front of the answer.
- The module creates and updates its tables once, on the first request, instead of on every call to some routes. A failure answers `500` and writes the cause to PHP's error log. On a fresh install the sessions table uses a 191-character key, so it can be created on MySQL 5.6. The sessions table gains an index on the session, so checking a session no longer reads the whole table.
- An unknown handler answers `404` instead of an empty `500`. The sign-in routes are open whatever their case (1.0.2 asked `pilot/Resume` for a session).
- The flight time filters of `flights/search` compared phpVMS's hours.minutes values (2.30 for 2 h 30) with decimal hours; they now compare minutes.
- `flights/search` and `flights/bookings` send `route: []` for a schedule without a route (1.0.2 left the key out), and `flights/bookings` rounds `flightTime` to two decimals, like the searches.
- `pireps/search` with a `departureAirport` or `arrivalAirport` holding text other than printable ASCII (an emoji, for example) answered `500`; it now answers `400` `invalid_request`.
- `pireps/search` with `status=rejected` answered `400`; it now lists the rejected PIREPs, and `denied` means the same.
- `flights/update` with an empty phase, which smartCARS 4 sends before the first phase is known, answered `400`; an empty, missing or unknown phase now keeps the phase last shown for the flight.
- On a `mi` or `km` airline, the ACARS map showed the remaining distance in nautical miles under the airline's unit, and a charter's schedule stored its nautical-mile distance as the airline's unit; both are now converted.
- `flights/complete` filed whatever aircraft id was sent. It now files it only when it exists, is enabled and, with `RESTRICT_AIRCRAFT_RANKS`, the pilot's rank allows it; otherwise it files the booking's aircraft and writes the refusal to PHP's error log.
- `pireps/details` builds `flightLog` from the flight data the module stored at filing, when it has it, so a `*` inside a message no longer splits its line and a log longer than phpVMS's 64 KB `log` column is complete.
- `pireps/search` and `pireps/latest` list only filed PIREPs (pending, accepted or rejected).
- A `remainingLoad` phpVMS's load column cannot hold, or a `distanceFlown` its distance column cannot hold, no longer fails or clamps the PIREP: phpVMS computes the value instead.

**Changed behavior**

The refusals below that name a code answer `{ "message": "...", "code": "..." }`; the others keep the `{ "message": "..." }` body of 1.0.2.

- Pilot state, on `pilot/login`, `pilot/resume` and every authenticated route: `409` `pilot_pending` "This pilot account is waiting for approval", `403` `pilot_rejected` "This pilot account was rejected", `403` `pilot_suspended` "This pilot account is suspended". `pilot/login` checks it after the password, so a wrong password answers `401` whatever the state; it replaces 1.0.2's `409` "The pilot has not been confirmed with this airline yet". Inactive pilots (`retired` 1 in the default config) are now refused everywhere.
- `pilot/login`: `429` `too_many_attempts` "Too many sign-in attempts, try again in a minute".
- `pilot/verify`: every session or pilot failure is an empty `401` (a missing, malformed, unknown or expired session, or a pilot refused for their state), where 1.0.2 answered `400` or `401` with a message. A database error while checking the session answers `500` "The session could not be checked" instead.
- Sessions: `401` "The session provided is not valid" on authenticated routes, and "The session given was not valid" on `pilot/resume`, also for an expired session and one ended by a password change.
- `pilot/resume`: a session whose header or payload cannot be decoded (was `400` "The session provided was not in valid JWT format"), one with another `alg` or `typ` or without `sub` or `exp` (was `401` "The session given was not signed by this website") and one whose pilot no longer exists (was `500`) all answer `401` "The session given was not valid". A session that is not three dot-separated parts still answers `400`, now with the code `invalid_request`.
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
- Distances: every distance the module sends is in nautical miles, rounded to one decimal, and every distance it receives is read as nautical miles, whatever the airline's `UNITS` (see "Units"). 1.0.2 sent and read the airline's unit, so on a `mi` or `km` airline smartCARS 3 now shows other figures, the change the phpVMS 7 module made in 2.0.0. `pireps/search` and `pireps/latest` send the distance as a decimal number.
- `flights/search`: flights come in route order (1.0.2: newest schedule first), at most 250 (was 100), and only from schedules whose departure and arrival differ. A `limit` under 1, over 250 or not a number reads as 250, a `departureAirport` or `arrivalAirport` the site does not know drops that filter, and an `aircraft` that is not a number is ignored, where 1.0.2 answered `400` (as the phpVMS 7 module). `aircraft` matches the schedules flown by an aircraft of exactly the same name (1.0.2: `LIKE`). `flightTime` is rounded to two decimals.
- Every `400` for invalid request data carries the code `invalid_request`: the type checks of every route, a missing username, password or session on `pilot/login` and `pilot/resume`, a flight type other than `P` or `C` on `flights/charter`, the two value checks of `flights/update` (a negative `groundSpeed` or `distanceRemaining`) and `pireps/search`'s unknown status.
- `data/aircraft`: `serviceCeiling` is `null` (1.0.2 sent the cruise speed under that name); `maximumCargo` is in lbs, converted from kg when `CARGO_UNITS` is `kg` or `kgs`, and sent as a decimal number.
- `data/news`: an empty author is sent as `postedBy: null`, and with no news the four keys are `null` (1.0.2 answered `{}`).
- `flights/complete`: a smartCARS 4 or later client that sends neither `passengers` nor `cargo` files an empty load, so phpVMS computes it from its load factor (the `remainingLoad` smartCARS 4 sends is a payload weight in lbs, which inflated passenger revenue). Other clients keep filing `remainingLoad`, rounded to a whole number.
- `flights/update`: `phase` is no longer required.

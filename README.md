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
- PHP's OpenSSL extension, for verified analyses. Without it the module works, stores every analysis unverified and does not list `verified-analyses` (see "Flight analyses").
- For flight analyses, MySQL's `max_allowed_packet` of 4 MB or more and PHP's `post_max_size` large enough for the upload (see "Flight analyses").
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
- **Charter prices** (`charter`): `pricePerPassenger` (default 10) and `pricePerPound` (default 0.10), the price set on the schedule `flights/charter` creates, per passenger for a passenger charter and per pound for a cargo charter. A free flight is priced per passenger with `pricePerPassenger` (see "Free flights").
- **Diversions** (`diversions`): `true` (default) lets pilots divert a flight in progress (see "Diversions"). With `false`, `flights/divert` answers `422` `diversion_disabled` and `divert` is not listed; a diversion recorded before the setting was turned off is still filed.
- **Free flights** (`freeFlights`): `false` (default). With `true`, pilots can fly and file flights that are not on the schedule, paid like charters (see "Free flights"); with `false`, `flights/free/start` answers `422` `free_flights_disabled` and `free-flights` is not listed.

## Capabilities

`GET /` answers `capabilities`, the optional features this module supports: `arrival-search` (`flights/search/arrivals`), `flight-destinations` and `destination-routes` (`flights/destinations`, the arrivals of a departure and the routes of a search), `flight-phases` (`flights/update` takes smartCARS 4's generic phase names), `flight-analyses` (`pireps/analyses` and `pireps/analyses/search`), `verified-analyses` (the same routes check signed analyses; listed only when PHP has OpenSSL), `divert` (`flights/divert`; listed only while the `diversions` setting is on) and `free-flights` (`flights/free/start`; listed only while the `freeFlights` setting is on). Each route behind one also names it in the `X-SmartCARS-Capability` response header, for `OPTIONS` and `HEAD` too; `flight-phases` has no route of its own and is named on `GET /`. The module never lists `flight-events`, `iata-flight-types`, `smartcars-register`, `smartcars-tokens` or `auto-update`. `OPTIONS` and `HEAD` never open the database, and `GET /` reads none of the module's tables (phpVMS's own configuration loading, which every other request goes through too, still connects to it).

## Units

Every distance the module sends is in nautical miles, rounded to one decimal (the flights of `flights/search`, `flights/search/arrivals` and `flights/bookings`, the routes of `flights/destinations`, `pireps/search` and `pireps/latest`), and every distance it receives is read as nautical miles (the search filters, `distanceFlown` on `flights/complete`, `distanceRemaining` on `flights/update`), converted from and to the airline's `UNITS` (`nm`, `mi` or `km`; any other value reads as `nm`). `flights/update` stores the remaining distance for the ACARS map, and `flights/charter` the distance of the schedule it creates, in the airline's unit. Cargo is in lbs on the wire, converted from and to kg when phpVMS's `CARGO_UNITS` is `kg` or `kgs`.

## Flights in progress

phpVMS 5 has no PIREP before a flight is filed, so the module keeps its own record of each flight in progress, in `smartCARS3_Flights`. `flights/start` (a booked flight) and `flights/free/start` (a free flight) write one and answer its tracking id (`trackingID`, 12 letters and digits, new on every start). `flights/update`, `flights/complete`, `flights/cancel` and `flights/divert` take it back as `uuid`.

- With a `uuid` that names one of the pilot's flights, `bidID` is optional. A `uuid` sent with the `bidID` of another booking answers `404` `no_active_flight`, and so does a `uuid` sent without a `bidID` that the module does not know for this pilot (another pilot's, or one of more than 64 characters or with characters other than printable ASCII); sent with a `bidID`, such a `uuid` carries on by that booking. Tracking ids are compared exactly, case included.
- Without a `uuid`, as smartCARS 3 calls, the flight is found by `bidID`: the newest open flight of that booking, or the booking alone when it has none (a flight started before the upgrade), exactly as before. With neither, the call answers `400` `invalid_request` "A uuid or a bidID is required".
- Positions are stored with the tracking id, so a free flight's path reaches `pireps/details` like a booked one's.
- A filed or cancelled flight: `flights/update` answers an empty `200` and changes nothing; `flights/complete` answers the PIREP filed, or `409` `flight_not_in_progress` for a cancelled flight; `flights/divert` answers `409` `flight_not_in_progress`.
- `flights/cancel` accepts `{ uuid }` alone. A `uuid` the module does not know for this pilot answers `200` and changes nothing, as in the phpVMS 7 module; an unknown booking still answers `404` `no_active_flight`. A filed flight answers `409` `flight_already_filed`, a flight already cancelled `200`. A `uuid` cancels only the flight it names, even when its booking holds another flight started since (a flight restarted on the same booking), whose positions are kept; a `bidID` alone cancels the booking's open flights and positions. A cancelled booked flight keeps its booking. A call that sends a `bidID` keeps 2.0.0's answers: when the booking was removed meanwhile, `409` `flight_already_filed` if it was filed, else `404` `no_active_flight` (the flight is cancelled all the same).
- `flights/complete`, `flights/cancel` and `flights/divert` of one flight run one after another: a booked flight is locked by its booking, a free flight by its tracking id, and a call that waits 10 seconds answers `409` `flight_busy`.
- Clean-up, at each flight start: an open flight not updated for 48 hours is dropped as abandoned (see "Limitations"), and a filed or cancelled one after 7 days. The PIREP keeps its tracking id in `smartCARS3_PirepData`.

## Diversions

`POST flights/divert` `{ uuid, airport }` records the airport a flight in progress diverts to (capability `divert`, while the `diversions` setting is on). It answers `{ "status": 200 }`, or, checked in this order:

- `404` `no_active_flight` "There is no ongoing flight": the pilot has no flight with that tracking id. A flight started before the upgrade has none the module knows, so it cannot divert; smartCARS shows the diversion as refused.
- `409` `flight_busy` "This flight is being filed, try again in a moment": the flight stayed locked by a filing or a cancel for 10 seconds.
- `409` `flight_not_in_progress` "This flight is not in progress": the flight was filed or cancelled.
- `422` `diversion_disabled` "Diversion handling is disabled for this VA".
- `422` `unknown_airport` "Unknown airport": the airport is not in the site's airports (an ident of more than 4 characters never is). The module never adds an airport.
- `500` "The flight could not be checked" or "The diversion could not be saved": a database error, at any step.

A second call replaces the airport, and the planned arrival removes the diversion, which then leaves no trace. While a flight is diverted, the ACARS map shows the diversion airport as its arrival and "Diverted" as its phase in the air (take off, climb out, climb, cruise, descent, approach, final, go around); Paused and the ground phases keep their own text, as in the phpVMS 7 module.

At filing, the PIREP's arrival is the diversion airport (smartCARS looks for a diverted PIREP there), or the planned arrival, logged, when that airport was deleted from the site since. The module adds a comment from the pilot, "Diverted from KBOS to KPHL", after the pilot's own comment, so the diversion shows on the PIREP's page and in the admin, and keeps the planned arrival in `smartCARS3_PirepData`. The finances stay those of the planned schedule: phpVMS 5 finds it by code and flight number. A free flight diverts the same way, from the arrival it was started with.

## Free flights

With the `freeFlights` setting on (capability `free-flights`), `POST flights/free/start` starts a flight with no schedule and no booking. The body is the phpVMS 7 module's:

- `flightNumber`: 1 to 10 letters, digits or hyphens after trimming (`G-ABCD` included; other text is refused with `422` `invalid_request`).
- `departure`: an ICAO code of the site's airports.
- `arrival`: optional; absent, `null` or empty for the unknown airport `XXXX`. It can also be given at filing.
- `aircraftID`: optional, an integer or a string of digits; absent or `null` for the placeholder aircraft `SC-FREE`.
- `route` (a list of waypoints) and `cruise` (feet, an integer or a string of digits), optional.

It answers `{ "trackingID": "..." }`; a start repeated with the same flight number and airports within 10 minutes answers the flight already started. The refusals: `422` `free_flights_disabled`; `422` `invalid_request` for a malformed body; `422` `unknown_departure_airport` or `unknown_arrival_airport` for an airport not in the site's airports or longer than 4 characters (the module never adds one: phpVMS 5 looks an unknown airport up with an outside service from inside the filing, so smartCARS files `XXXX` instead); `409` `aircraft_not_available` for an aircraft that does not exist or is disabled; `409` `aircraft_not_allowed` when `RESTRICT_AIRCRAFT_RANKS` is on and the pilot's rank does not allow it; `503` `start_in_progress` when another start of the same pilot holds the start for 10 seconds.

The first free flight start creates two placeholders, and puts them back if they were deleted: the airport `XXXX` "Unknown / off-field" at 0, 0, and the aircraft `SC-FREE` ("Unknown aircraft", ICAO `ZZZZ`), disabled so the website hides it. `data/airports` and `data/aircraft` leave both out. With free flights off, neither is created.

`flights/update` of a free flight needs no `aircraft`. `flights/complete` needs none either: an `aircraft` sent replaces the start's when the pilot may fly it (otherwise the start's is kept and the case logged). An `arrival` sent at filing replaces the start's (one not in the site's airports answers `422` `unknown_arrival_airport` and files nothing), and so does a `flightNumber` (one that is not 1 to 10 letters, digits or hyphens is ignored and logged). An airport of the start deleted from the site since is filed as `XXXX`. A retried `flights/complete` answers the PIREP already filed, found by the flight's tracking id even when the flight's record could not be marked filed (logged).

The flight number is split as filed: a three-letter prefix that is the code of an enabled airline becomes the PIREP's airline (`VMA123` is `VMA` `123`); otherwise the whole number is filed under the site's first enabled airline (`DAL1421` is `VMS` `DAL1421`). A site with no enabled airline answers `422` `invalid_request` "No airline is available for free flights". (`flights/charter` keeps its own split, which drops a three-letter prefix that is not an enabled airline's code: `ZZZ123` is `VMS` `123` there.)

A free flight is filed and paid like a charter: for the filing, the module creates a disabled schedule of type `H` priced at the charter `pricePerPassenger`, so phpVMS computes the revenue and the pilot pay as for a charter, and removes it after the filing, or when the filing fails. A free flight whose code and number match one of the site's schedules takes that schedule instead (phpVMS 5 finds the schedule by code and number): its flight type, price and flown count, with the load filed for its type, and phpVMS removes the pilot's booking of that flight number, which the module puts back as after any filing.

## Flight analyses

`POST pireps/analyses` stores the analyses smartCARS sends after a flight (landing, flight score, take-off, trails and debrief) and `POST pireps/analyses/search` reads them back, with the phpVMS 7 module's bodies, refusals and answers (capability `flight-analyses`). `pirepID` is phpVMS 5's PIREP id, sent as an integer or a string of digits and answered as a string. An upload replaces the PIREP's earlier one, and accepts only the pilot's own PIREPs (`404` "PIREP not found"); a body that is not a JSON object or a `formatVersion` that is not an integer of 0 or more answers `422`. Each part is stored in `smartCARS3_FlightAnalyses` exactly as sent (an empty object stays an object), as JSON with non-ASCII text escaped, so it fits a latin1 database, together with the touchdown rate, landing grade and flight score, each `NULL` when out of range. The search takes at most 100 ids (`422` past that) and leaves out PIREPs that are not the pilot's or have no analyses.

Verified analyses (capability `verified-analyses`, listed when PHP has OpenSSL): a signed landing or take-off analysis goes through the phpVMS 7 module's checks, with the same public key, and one that passes is stored in place of the unsigned copy and marked verified. One check differs: the payload's `trackingId` is compared with the tracking id the module stored with the PIREP at filing, where the phpVMS 7 module compares it with the PIREP id. A signed part never fails the upload: one that does not verify leaves the unsigned copy, and the reason is written to PHP's error log with the part's kind and PIREP id, never its content.

Differences from the phpVMS 7 module:

- `formatVersion` is at most 32767 (`422` "formatVersion must be at most 32767").
- The landing grade is kept in its summary column only when it is printable ASCII of at most 32 characters; the analysis itself keeps it whatever it is.
- The analyses of a PIREP without a stored tracking id are stored unverified: PIREPs filed before this version, and a filing phpVMS took as a duplicate of an earlier PIREP.
- An unsigned part JSON cannot hold (a number too large for a float) is stored as `null` and logged. On PHP 7.0, numbers with more than 14 significant digits are stored rounded to 14.

Upload size: the module sets no limit of its own, as in the phpVMS 7 module. A full upload with trails can reach a few MB, so MySQL's `max_allowed_packet` should be 4 MB or more and PHP's `post_max_size` at least as large. A database that refuses the row answers `500` "The analyses could not be stored", which smartCARS retries, and the size and MySQL's error number are written to PHP's error log; PHP discards a body over `post_max_size`, so such an upload is refused.

The module also trusts a test key in a file named `smartcars-analysis-test-key.pem` beside `smartcars-config.php`, for the module's own checks (`dev/`). It must never be on a live site: whoever holds that key's private half could sign analyses the site takes as verified. The release zip never holds one, and while the file exists every upload writes a warning to PHP's error log.

## Error codes

A refusal answers `{ "message": "...", "code": "..." }`. `message` is the reason, readable by the pilot. `code` is a stable code for the reason, so a client can say what happened and what to do next. A missing or wrong session (`401`), a wrong method (`405`), a PIREP `pireps/details` does not find (`404`), the refusals of `pireps/analyses` and `pireps/analyses/search` (as in the phpVMS 7 module) and an unexpected server error (`500`) carry the message only.

| Code                        | Status | When                                                                                                                                                                                                                                                                                 | Routes                                                                   |
| --------------------------- | ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------ |
| `invalid_request`           | `400`  | the request data is missing or of the wrong type, a search cursor cannot be read, a PIREP status filter is unknown, an update value is negative, the aircraft does not exist or is disabled (`flights/book`, `flights/rebook`), neither a `uuid` nor a `bidID` was sent              | every route that reads request data                                      |
| `invalid_request`           | `404`  | the flight to book does not exist or is disabled                                                                                                                                                                                                                                     | `flights/book`                                                           |
| `invalid_request`           | `422`  | the aircraft does not exist or is disabled, or the site has no airline for a charter or a free flight; the flight log or data cannot be read; the free flight start's body is malformed; a charter's or free flight's number holds characters other than letters, digits and hyphens | `flights/charter`, `flights/complete`, `flights/free/start`              |
| `unknown_airport`           | `422`  | an airport the request names is not in the site's data                                                                                                                                                                                                                               | `flights/charter`, `flights/divert`                                      |
| `unknown_departure_airport` | `422`  | the free flight's departure is not in the site's airports                                                                                                                                                                                                                            | `flights/free/start`                                                     |
| `unknown_arrival_airport`   | `422`  | the free flight's arrival is not in the site's airports                                                                                                                                                                                                                              | `flights/free/start`, `flights/complete`                                 |
| `free_flights_disabled`     | `422`  | the `freeFlights` setting is off                                                                                                                                                                                                                                                     | `flights/free/start`                                                     |
| `diversion_disabled`        | `422`  | the `diversions` setting is off                                                                                                                                                                                                                                                      | `flights/divert`                                                         |
| `aircraft_not_available`    | `409`  | the free flight's aircraft does not exist or is disabled                                                                                                                                                                                                                             | `flights/free/start`                                                     |
| `aircraft_not_allowed`      | `409`  | the pilot's rank does not allow the free flight's aircraft (`RESTRICT_AIRCRAFT_RANKS`)                                                                                                                                                                                               | `flights/free/start`                                                     |
| `start_in_progress`         | `503`  | another free flight start of the pilot is still running after 10 seconds                                                                                                                                                                                                             | `flights/free/start`                                                     |
| `booking_not_found`         | `404`  | the booking is not one of the pilot's                                                                                                                                                                                                                                                | `flights/rebook`, `flights/start`, `flights/unbook`                      |
| `booking_limit`             | `409`  | the pilot already has a booking while `DISABLE_BIDS_ON_BID` is on                                                                                                                                                                                                                    | `flights/book`, `flights/charter`                                        |
| `flight_already_booked`     | `409`  | the pilot already booked the flight, or another pilot did while `DISABLE_SCHED_ON_BID` is on                                                                                                                                                                                         | `flights/book`                                                           |
| `booking_failed`            | `500`  | phpVMS did not store the bid, or the chosen aircraft could not be stored (this module only)                                                                                                                                                                                          | `flights/book`, `flights/rebook`, `flights/charter`                      |
| `no_active_flight`          | `404`  | the pilot has no such flight                                                                                                                                                                                                                                                         | `flights/update`, `flights/cancel`, `flights/complete`, `flights/divert` |
| `flight_not_in_progress`    | `409`  | the flight was filed or cancelled                                                                                                                                                                                                                                                    | `flights/complete` (a cancelled flight), `flights/divert`                |
| `flight_already_filed`      | `409`  | the flight was filed already                                                                                                                                                                                                                                                         | `flights/cancel`                                                         |
| `flight_busy`               | `409`  | the flight is being filed by another call and stayed locked for 10 seconds (this module only)                                                                                                                                                                                        | `flights/cancel`, `flights/complete`, `flights/divert`                   |
| `pilot_pending`             | `409`  | the pilot account is waiting for approval                                                                                                                                                                                                                                            | `pilot/login`, `pilot/resume`, every authenticated route                 |
| `pilot_rejected`            | `403`  | the pilot account was rejected                                                                                                                                                                                                                                                       | `pilot/login`, `pilot/resume`, every authenticated route                 |
| `pilot_suspended`           | `403`  | the pilot's status may not sign in (`PILOT_STATUS_TYPES` `canlogin`; inactive and banned in the default config)                                                                                                                                                                      | `pilot/login`, `pilot/resume`, every authenticated route                 |
| `too_many_attempts`         | `429`  | 10 failed sign-ins for the pilot account in the last minute                                                                                                                                                                                                                          | `pilot/login`                                                            |

The codes are the phpVMS 7 module's wherever the case is the same; `booking_failed` and `flight_busy` are this module's own. A client falls back to the message for a code it does not know.

## Limitations

- Flights and bookings carry no `extensions`: phpVMS 5 has no schedule custom fields. Pilots do (`pilot/login`, `pilot/resume` and `pilot/verify` send them).
- An aircraft's `restriction` is only ever `rank`: phpVMS 5 has no type ratings.
- `iata-flight-types` is not listed, since phpVMS 5's flight types (P, C, H) are not IATA letters, so smartCARS 4 sends whole-hour flight time filters to `flights/search` and to the routes of `flights/destinations`; `flights/search/arrivals` gets decimal hours.
- phpVMS 5's `SCHEDULES_ONLY_LAST_PIREP` (the website shows only the flights from the pilot's last arrival airport) is not applied to the searches, as before.
- `flights/update` values phpVMS 5 has no column for are ignored: `simVersion`, `ias`, `verticalSpeed`, `altitudeAgl`, `mach`, `headingTrue`, `headingMagnetic`, `pitch`, `bank`, `transponder`, `autopilot`, `fuelFlow`, `fuel`, `simTime`, `flightTime` and `distanceFlown`, and any other value the API reference does not describe.
- The richer filed flight (`score`, `cruiseLevel`, `blockFuel`, `zfw`, the block times, `blockTime`, `passengers`, `cargo`, `network`, `simVersion`) is kept in the module's own table, `smartCARS3_PirepData`: phpVMS 5's website and admin pages do not show it. The module never creates or writes phpVMS 5 PIREP custom fields, so the airline's own PIREP form is untouched. smartCARS shows the score on its PIREP lists. A value its column cannot hold is dropped, the rest of the row kept; `network` and `simVersion` are kept only when they are printable ASCII and fit their 32 and 64 characters.
- `passengers` or `cargo` of 0 is filed as a load of 0, which phpVMS treats as not set: it computes a load from its load factor instead. The passengers and cargo sent are not capped at the aircraft's capacity, as in the phpVMS 7 module.
- No live flight log: `flights/events` is not offered and `flight-events` is not listed, so smartCARS does not send the log lines during the flight. phpVMS 5 has no place that would show them before filing, and the whole log arrives with `flights/complete`.
- No alternates: phpVMS 5's schedules and PIREPs have none, so flights and bookings send `alternateAirport: null`. The planned arrival of a diverted flight is kept (see "Diversions").
- No aircraft location: phpVMS 5 does not track where an aircraft or a pilot is, so `data/aircraft` sends no `airport` or `state` and nothing is refused for a location, on a free flight either.
- The free flight airport `XXXX` "Unknown / off-field" shows in the site's airport lists once free flights are used: phpVMS 5 airports cannot be hidden. The aircraft `SC-FREE` is disabled, so the website hides it.
- A free flight numbered like one of the site's schedules is filed with that schedule's flight type, price and flown count, and phpVMS removes the pilot's booking of that flight number, which the module puts back (see "Free flights").
- The analyses of PIREPs filed before this version, or answered from phpVMS's duplicate rule, are stored unverified (see "Flight analyses").
- Flights started before the upgrade keep working by booking (update, complete, cancel) but cannot divert: `flights/divert` answers `404` `no_active_flight`.
- An open flight not updated for 48 hours is dropped as abandoned and its tracking id is no longer known: a call that also sends the booking's `bidID` carries on by booking, as for a flight started before the upgrade, otherwise update, complete and divert answer `404` `no_active_flight` and cancel `200` (a free flight can no longer be filed).
- Positions are kept one per second per pilot and booking, and all free flights share one booking slot: two free flights of one pilot within the same second keep one position between them.
- When phpVMS's own PIREP insert fails, phpVMS still writes the PIREP's finances and its comment onto the id it answers, which belongs to another row. The module refuses that filing (`500`, the flight stays open and can be filed again) but cannot undo those writes.
- Flight analyses need MySQL's `max_allowed_packet` and PHP's `post_max_size` large enough for the upload (see "Flight analyses").
- A route waypoint that is not printable ASCII, or that holds a quote, a double quote, a backslash or a backtick, is left out of the route a PIREP or a charter's schedule stores, and the case is logged.

## Changelog

### 2.0.0

Version 2.0.0 hardens the session handling and the bookings, makes bookings follow the website's own rules, and makes filing a flight safe to retry. It also brings what the phpVMS 7 module 2.0 to 2.1 offers: a paged schedule search with arrival search and destinations, lists that are not downloaded again when unchanged, the filing status, a richer filed flight and the score on PIREP lists, and, through a record the module now keeps of each flight in progress, diversions, stored and verified flight analyses and free flights. A smartCARS client needs no change: smartCARS 4 turns the new features on from the capabilities the module lists, and smartCARS 3 sees only the changes listed under "Changed behavior". Tested on phpVMS 5.5.2 with PHP 7.0 and PHP 7.4 and MySQL 5.7; MySQL 5.6 and a live smartCARS session against the module (a diversion, a free flight and a verified analysis from smartCARS 4 among them) are still to be checked. phpVMS 5.5.2 itself does not run on PHP 8 (its own pages stop with the fatal error `Undefined constant "OBJECT"`), so the module was not tested there.

The major version marks the PHP 7.0 floor and the stricter refusals.

**Upgrading**

- PHP 7.0 or later is required (1.0.2 asked for PHP 5.6). MySQL 5.6 or later, as before.
- Delete the old `1.0.2` folder after copying the new files. See "Upgrading".
- The charter prices moved from `flights/charter.php` to `smartcars-config.php`, a copy of `smartcars-config.sample.php` the module makes on first use and that upgrades never overwrite. Copy prices you changed in the old `charter.php` into it. If the module folder is read-only, the sample's prices (10 per passenger, 0.10 per pound) apply until you create `smartcars-config.php` by hand.
- nginx users deny the version folders and `smartcars-config.php` too (Installation, Step 3); on Apache the module's `.htaccess` does it.
- The module updates its tables on the first smartCARS request after the upgrade, and creates a new one, `smartCARS3_PirepData`, for the values of the filed flights. Sessions from 1.0.2 keep working until they expire, so pilots stay signed in.
- `smartcars-config.php` holds the new `aircraftName` setting (see "Settings"). It defaults to `plain`, the name 1.0.2 sent.
- On a `mi` or `km` airline, smartCARS now shows distances in nautical miles (see "Units" and "Changed behavior").
- Two more settings, `diversions` (on) and `freeFlights` (off), take the sample's values until you add them to your `smartcars-config.php` (see "Settings").
- The tables move to schema version 5 on the first smartCARS request after the upgrade: two new tables, `smartCARS3_Flights` (the flights in progress) and `smartCARS3_FlightAnalyses`, and new columns in `smartCARS3_PirepData` (the tracking id and the planned arrival) and `smartCARS3_OngoingFlights` (the tracking id).
- Flights in progress at the upgrade are finished by booking as before, but cannot divert, and the analyses of their PIREPs are stored unverified.
- Flight analyses: check MySQL's `max_allowed_packet` and PHP's `post_max_size` (see "Flight analyses"). Never copy a `smartcars-analysis-test-key.pem` onto the site.

**Added**

- Capabilities: `GET /` lists `arrival-search`, `destination-routes`, `flight-destinations`, `flight-phases`, `flight-analyses`, and, depending on the site, `verified-analyses`, `divert` and `free-flights`, and the routes behind them send the `X-SmartCARS-Capability` header, for `OPTIONS` and `HEAD` too (see "Capabilities").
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
- Flights in progress: `flights/start` and `flights/free/start` keep a record of each flight under its tracking id, which `flights/update`, `flights/complete`, `flights/cancel` and `flights/divert` take as `uuid`; `bidID` is optional when the `uuid` names a flight, and `flights/cancel` accepts `{ uuid }` alone (see "Flights in progress").
- `POST flights/divert` and the `diversions` setting (on by default, capability `divert`): a diverted flight shows the diversion airport and, in the air, "Diverted" on the ACARS map, and is filed at the diversion airport with a comment "Diverted from X to Y" and the planned arrival kept (see "Diversions").
- `POST flights/free/start` and the `freeFlights` setting (off by default, capability `free-flights`): flights with no schedule or booking, filed and paid like charters, with the placeholders `XXXX` and `SC-FREE` (see "Free flights").
- `POST pireps/analyses` and `POST pireps/analyses/search` (capability `flight-analyses`): the analyses smartCARS sends after a flight are stored per PIREP and read back; signed analyses are verified with the phpVMS 7 module's key when PHP has OpenSSL (capability `verified-analyses`) (see "Flight analyses").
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
- Flight numbers are letters, digits and hyphens only: `flights/charter` (after trimming, any length as before) and `flights/free/start` (1 to 10 characters) refuse any other number with `422` `invalid_request`, and `flights/complete` keeps a free flight's number when the one sent has other characters. `flights/complete` and `flights/charter` leave out of the route they store the waypoints that are not printable ASCII or hold a quote, a double quote, a backslash or a backtick.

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
- When phpVMS's own PIREP insert failed, phpVMS answered the connection's previous insert id, which could be another table's row or another pilot's PIREP, and the module took it as the flight's PIREP. `flights/complete` now checks that the PIREP phpVMS answers is a new PIREP of this pilot and filing; otherwise it answers `500` "Failed submitting PIREP", puts the bookings back, writes nothing of its own and leaves the flight open, so a retry files it. What phpVMS itself writes to that id cannot be undone (see "Limitations").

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
- `flights/charter`: `422` `invalid_request` "number must be letters, digits or hyphens"; `422` `unknown_airport` "Airport X not found" (was `400` "Departure or arrival airport not found."); `422` `invalid_request` "Aircraft N not found"; `422` `invalid_request` "No airline is available for charter flights"; `409` `booking_limit` "You already have a booking".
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
- `flights/update`, `flights/complete` and `flights/cancel`: `bidID` is optional when `uuid` names one of the pilot's flights; with neither, `400` `invalid_request` "A uuid or a bidID is required"; a `uuid` sent without a `bidID` that the module does not know, or a `uuid` sent with the `bidID` of another booking, answers `404` `no_active_flight` (`flights/cancel`: an unknown `uuid` alone answers `200`); an unknown `uuid` sent with a `bidID` carries on by that booking. `flights/cancel` with a `uuid` cancels only the flight it names. `flights/update` stores positions with the tracking id. `flights/complete` with the `uuid` of a cancelled flight answers `409` `flight_not_in_progress` "This flight is not in progress".
- `flights/start`: `500` "The flight could not be started" when the flight record cannot be written.
- `data/airports` and `data/aircraft` never list the free flight placeholders `XXXX` and `SC-FREE`.

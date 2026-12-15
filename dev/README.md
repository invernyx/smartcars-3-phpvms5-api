# Dev site and checks

A local phpVMS 5.5.2 site (DavidJClark/phpvms_5.5.x at `91eaf197`) with this module mounted, and HTTP checks that run against it. Needs Docker with Compose v2, `curl` and `zip` on the host.

## Start the site

```sh
dev/setup.sh
```

It downloads phpVMS into `dev/.phpvms/site/` (gitignored) on the first run, writes its `core/local.config.php` and starts the `db` (MySQL 5.7) and `web` (Apache with PHP) containers. PHP errors of every level are shown in the responses, except the notices and warnings raised in phpVMS's own files (it raises notices on every request, and warnings on PHP 7.4). The database is created from phpVMS's `install/sql/install.sql`, its install fixtures and `dev/seed.sql` when the `db` container is first created.

- phpVMS: `http://localhost:8085/` (`WEB_PORT` changes the port)
- the module: `http://localhost:8085/smartcars/api/phpvms5/`

The module's `api.php`, `.htaccess`, `smartcars-config.sample.php`, `LICENSE`, `README.md` and version folders are copied into `dev/.phpvms/site/smartcars/` by `dev/sync-module.sh`, which `dev/setup.sh` and `dev/check.sh` run first: the site runs the working tree on writable files, as a real site does, so the module can update itself there, and each check run starts from the working tree again, any version folder an update left removed. The module's `smartcars-config.php` lives in that folder too, out of the repository and the release archive. The same folder is also mounted read-only at `/smartcars-readonly/`, a module that cannot write its own files. After editing the module, run `dev/check.sh` or `dev/sync-module.sh` before trying a change by hand.

PHP 7.0 is the default, since it is the oldest version the module supports. Another version: `PHP_VERSION=7.4 dev/setup.sh` (the checks are run on 7.0 and 7.4 before a release; run `dev/setup.sh` again afterwards to go back to 7.0).

Stop it with `docker compose -f dev/docker-compose.yml down` (add `-v` to drop the database, which is recreated on the next start).

## Run the checks

```sh
dev/check.sh            # every area
dev/check.sh basics     # one or more areas
```

`check.sh` runs `php -l` on `api.php` and every PHP file of the version folder in the `web` container, then the checks in the `checks` container. It exits non-zero if either fails. Each area is `dev/checks/<area>.sh`; the fixtures are reloaded and the config overrides and the module's `smartcars-config.php` cleared before each one. `seed.sql` empties the module's own tables too, so each area starts with no flight, filing or analysis; the free flight placeholders (`XXXX`, `SC-FREE`) exist only once an area has started a free flight. The flights in progress are checked in `flight_table`, `diversions` and `free_flights`, the batched flight updates in `update_batch`, the analyses in `analyses`, and the flight numbers and route waypoints the module lets through to phpVMS in `core_input`.

## Seed data

`dev/seed.sql` holds the ids the checks use: airline `VMS`; airports `KJFK`, `KBOS`, `KPHL` and `KDCA`, all with coordinates; ranks 1 (`New Hire`) and 2 (`Captain`); aircraft 1 (enabled), 2 (disabled) and 3 (`B77W`, enabled, rank level 2, above pilot 1's); schedules 1 (`VMS100` KJFK-KBOS), 2 (`VMS200` KBOS-KJFK) and 3 (`VMS300` KJFK-KBOS, disabled), all three with an empty route, and 4 to 8, each with a route (`VMS400` KJFK-KBOS, `VMS500` KJFK-KPHL, `VMS600` KBOS-KDCA, `VMS700` KDCA-KJFK on aircraft 3, cargo, flight time 2.30, `VMS800` KPHL-KBOS); pilot custom field 1 (`VATSIM ID`, private) with a value for pilot 1; news 1 with an empty `postedby`; PIREP 1 (pilot 1) and these pilots, all with the password `password`:

| id  | state                    |
| --- | ------------------------ |
| 1   | active                   |
| 2   | pending (`confirmed 0`)  |
| 3   | rejected (`confirmed 2`) |
| 4   | inactive (`retired 1`)   |
| 5   | banned (`retired 2`)     |
| 6   | on leave (`retired 3`)   |
| 7   | active (a second pilot)  |

## Writing checks

An area file is sourced by `dev/checks/run.sh` with `dev/checks/lib.sh` loaded:

```sh
check "GET pireps/search answers the pilot's PIREPs"
session=$(login 1 password)
request GET pireps/search "" "$session"
expect_status 200
expect_json 'length' 1
```

- `check "name"` starts a check; it passes unless an `expect_*` in it fails.
- `request METHOD PATH [JSON_BODY] [SESSION] [HEADER...]` sets `$STATUS` and `$BODY`; `PATH` is relative to the module URL and may carry a `?` query; each `HEADER` is sent as is (`'User-Agent: smartCARS/4.0.0'`).
- `expect_status N`, `expect_json JQ_FILTER EXPECTED` (compares `jq -r` output), `expect_header NAME EXPECTED` (an empty `EXPECTED` for a header that must be absent), `expect_empty_body`, `fail "message"`; `response_header NAME` prints a header of the last answer.
- `login USERNAME PASSWORD` prints the session.
- `sql "QUERY"` prints the rows tab-separated; `reset_fixtures` reloads `seed.sql`.
- `sign_request PURPOSE BODY [NAME=VALUE...]` signs a request as smartCARS does, with the dev test key, and sets `SIGNED_HEADERS` (and `SIGNED_KEY_ID`, `SIGNED_SIGNATURE`, `SIGNED_NONCE`, `SIGNED_EXPIRES`) for the next `request POST PATH "$body" "" "${SIGNED_HEADERS[@]}"`; the overrides are `scriptUrl` (the script URL form to sign for, the dev site's by default), `nonce`, `expires`, `keyId` and `key=stranger` (a key the module has never seen). `signed_headers` builds `SIGNED_HEADERS` again after a check changed one of the four values.
- `expect_log TEXT` and `expect_no_log TEXT` look for `TEXT` in the PHP error log lines written since the last `request` (`mark_log` moves that mark by hand).
- `mail_since_mark` prints the email the site sent since the last `request` (see "Registration" below).
- `as_live_site` makes the next requests run without `SMARTCARS_DEV_SITE`, so the module trusts no test key file; `as_dev_site` (and `clear_config`) turns it back on.
- `set_config NAME PHP_VALUE` sets a phpVMS config value (`set_config DISABLE_BIDS_ON_BID true`), applied after phpVMS's own defaults; `clear_config` removes every override.
- `set_module_config 'PHP_ARRAY_BODY'` writes the module's `smartcars-config.php` (`set_module_config "'freeFlights' => true, 'diversions' => false"`), merged over the sample like a site's own file; `clear_module_config` deletes it, so the sample's values apply again; as on a site, the module copies the sample into that writable folder as `smartcars-config.php` on its next request that reads the settings.

## Release archive

```sh
dev/build-release.sh 2.2.0
```

Writes `dist/smartcars-phpvms5-api-2.2.0.zip` with `api.php`, `.htaccess`, `smartcars-config.sample.php` when present, `LICENSE`, `README.md` and the version folder, taken from the committed `HEAD`. It refuses when another version folder exists, when those paths have uncommitted or untracked changes, or when `php -l` fails on one of the archive's PHP files under PHP 7.0 or 7.4 (run in Docker, in the `php:<version>-apache` images the dev site is built from): the module itself only parses a release before switching to it, and errors found when a file is compiled (a parameter named twice, `break` outside a loop) pass that.

Before each release, check its contract with the release it replaces by hand. The checks build both releases from one tree, so a break between two releases is not caught. While the old version's folder still holds the backup of an update cut off after its `api.php` was in, the new release's `api.php` sends `GET /` and `auto-update` to the old version, and that version runs the health check and the rollback (module README, "Limits"). Each new release must keep that working:

- its `api.php` keeps that routing, answers the `X-SmartCARS-Health-Check` header with its own version, and keeps the dispatch contract the old version's folder relies on: the globals `$database`, `$signedRawBody` and `$isNudgeRoute` and the helpers `error` and `refuse` it defines, the version folder's functions it calls (`routeCapabilities`, `moduleCapabilities`, `ensureModuleSchema`), and the order it loads `capabilities.php`, `environment.php`, `database.php`, `module.php` and the route file in;
- the old version's recovery code must work on the new release's schema (`ensureModuleSchema` accepts a newer schema version as current), and with the nudge key Convex signs with now: a release that changes that key needs the old version's bundled keys to still verify it, or the routed nudge is refused;
- the backup's `complete` file stays the one switch of that routing: an update whose check passed and the old version's recovery both remove it before they delete the old version's folder, so `api.php` stops routing there before any of its files go;
- while the routing is on, the nudge never reaches the new version, so the new version's own recovery (`autoUpdateRecoverInterrupted` in `runAutoUpdate`) is only a fallback for an old folder `api.php` does not route to.

## Signed sample analyses

`dev/checks/analyses.sh` uploads analyses signed like smartCARS's (`dev/checks/analysis-samples/`). They are signed with a test key whose public half, `dev/analysis-test-key.pem`, the `web` container mounts as `smartcars/smartcars-analysis-test-key.pem`, beside `smartcars-config.php`; the module trusts a key there besides the bundled one, only where `SMARTCARS_DEV_SITE` is true (the `local.config.php` that `dev/setup.sh` writes defines it), and logs that it does. `dev/make-analysis-samples.sh` makes a new key and signs the samples again (it needs `openssl` and `jq`); the private half is deleted when it ends, so no private key is kept anywhere. `dev/build-release.sh` refuses an archive that holds a `.pem` file.

## Signed requests

`dev/checks/signed_requests.sh` sends requests signed like smartCARS's. `dev/setup.sh` makes the test key pair on its first run (`dev/make-airline-test-key.sh`, which needs `openssl`; both halves are gitignored): the `web` container mounts the public half, `dev/airline-test-key.pem`, as `smartcars/smartcars-airline-test-key.pem`, which the module trusts under the key id `airline-dev-test` besides the bundled keys, only where `SMARTCARS_DEV_SITE` is true, logging that it does, and the private half outside the web root, where `dev/checks/sign-request.php` (served at `/smartcars-dev/`, dev site only) signs with it for `sign_request`. `dev/build-release.sh` refuses an archive that holds a `.pem` file.

`dev/checks/airline-samples/samples.json` holds the requests and script URLs smartCARS's own signing code wrote, with their keys and the answer each must get; `dev/checks/airline-samples-check.php` runs them through the module's verifier. Write them again from the smartCARS repository with `pnpm -C infra/convex run airline-request:samples <path>` when the signing rules change, then keep the file ASCII with `jq -ac . <path> > dev/checks/airline-samples/samples.json`.

`dev/checks/script-url-check.php` runs the module's derivation of its folder's path under the phpVMS root over nested and linked folders made for the check. `dev/checks/config-place-check.php` (served at `/smartcars-dev/`, dev site only) puts the sample config in place through the module's own functions, in a folder made for the check, over a site config that exists and where there is none. `dev/checks/nonce-check.php` (served at `/smartcars-dev/`, dev site only) stores a nonce through the module's `recordSignedNonce` as a request that verified at a given time would, standing in for a request whose insert was held up past it.

The PHP error log of the site goes to `dev/.phpvms/logs/php-error.log` (set in the `local.config.php` that `dev/setup.sh` writes), which the checks read.

## Update nudges

`dev/checks/auto_update_nudge.sh` sends update nudges signed like smartCARS's. `dev/setup.sh` makes the RSA test key pair on its first run (`dev/make-nudge-test-key.sh`, which needs `openssl`; both halves are gitignored): the `web` container mounts the public half, `dev/nudge-test-key.pem`, as `smartcars/smartcars-nudge-test-key.pem` (and in the read-only copy), which the module trusts besides the bundled keys only where `SMARTCARS_DEV_SITE` is true, logging that it does, and the private half outside the web root, where `dev/checks/sign-nudge.php` (served at `/smartcars-dev/`, dev site only) signs with it for `sign_nudge BODY [offset=SECONDS | timestamp=TEXT]`, which sets `NUDGE_HEADERS` (and `NUDGE_TIMESTAMP`, `NUDGE_SIGNATURE`) for `request POST auto-update "$body" "" "${NUDGE_HEADERS[@]}"`.

`dev/checks/module-verifier-samples/samples.json` holds analyses and a nudge smartCARS's own signing code wrote, with a throwaway key; `dev/checks/module-verifier-samples-check.php` runs them through the module's analysis verifier, which must answer what each expects, and its nudge verifier, which must accept the nudge with that key only and refuse every analysis signature. Write them again from the smartCARS repository with `pnpm -C infra/convex run module-verifier:samples <path>` when the signing rules change, then keep the file ASCII with `jq -ac . <path> > dev/checks/module-verifier-samples/samples.json`.

The `web` image has `ZipArchive`; on PHP 7.0, whose Debian packages no longer verify, it builds zlib from a pinned source for it.

`dev/checks/auto_update.sh` runs the updater itself. The dev site's `local.config.php` defines `SMARTCARS_DEV_RELEASE_SOURCE`, which the module reads its releases from only where `SMARTCARS_DEV_SITE` is true: `dev/checks/fake-github.php` (served at `/smartcars-dev/`, dev site only), a fake GitHub the checks drive with `fake_github JSON` (what `releases/latest` answers, in order, and a delay) and read with `fake_github_hits latest|asset|health`. Everywhere else the source is `api.github.com` and downloads start at the module's own release assets on `github.com` and come from `https` GitHub hosts only, which `dev/checks/auto-update-source-check.php` asks the module as a site that is not the dev site. `dev/check.sh` first runs `dev/build-test-releases.sh` (it needs `git` and `unzip`), which builds the working tree as the next two patch versions through `dev/build-release.sh`, each from a scratch copy, into `dev/.phpvms/releases/`; the fake serves those archives, and makes the hostile ones (an entry with `../`, a link, a second version folder, a `.pem`, a file that does not parse, an `api.php` that answers another version, and the rest) from them on request. The checks wait for an update with `wait_for_auto_update`, since it runs after the nudge's `202`, and put the module folder back as `dev/sync-module.sh` left it between cases. After adding a mount to `dev/docker-compose.yml`, run `dev/setup.sh` again.

The `web` container also holds `/smartcars-locked/`, a module folder on the container's own file system (a `tmpfs`), where a folder's mode binds the web server, which Docker Desktop's bind mounts do not: `dev/checks/locked-module.php` copies the site's module there and makes one of its folders read-only, or writable but not listable, for the checks of a version folder the web server could not delete.

## Registration

The site sends no email: the `web` image points PHP's `sendmail_path` at a script that appends each message to `dev/.phpvms/logs/mail.log`, which `mail_since_mark` reads. The image has no GD either, so phpVMS cannot draw a new pilot's signature image: the module logs that and goes on, as on any site without GD.

`dev/checks/registration.sh` drops a phpVMS module of its own into the site's `core/modules/` (mounted in the `checks` container as `/site-modules`) for its run and deletes it at the end: it records the registration events it receives in `dev/.phpvms/logs/registration-events.log`, and refuses `registration_precomplete`, registers the address itself first (a registration on the website winning the race) or throws from `registration_complete` while a flag file in the overrides folder says so. The strict-mode check sets the server's global `sql_mode` as root and puts it back. `dev/checks/core-register.php` (served at `/smartcars-dev/`, dev site only) registers a pilot through phpVMS's own `RegistrationData::addUser` and reads one back through `PilotData::getPilotData`, so the check compares the bytes of the module's pilots with phpVMS's.

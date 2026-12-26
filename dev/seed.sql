SET FOREIGN_KEY_CHECKS = 0;

DROP TRIGGER IF EXISTS smartcars_check_refuse_bid_delete;
DROP TRIGGER IF EXISTS smartcars_check_refuse_pilot_insert;
DROP TRIGGER IF EXISTS smartcars_check_pirep_insert;
DROP TRIGGER IF EXISTS smartcars_check_refuse_schedule_reset;
DROP TRIGGER IF EXISTS smartcars_check_refuse_token;
DROP TABLE IF EXISTS smartCARS3_Schema, smartCARS3_Sessions, smartCARS3_FlightData, smartCARS3_OngoingFlights, smartCARS3_BidAircraft, smartCARS3_LoginAttempts, smartCARS3_FiledFlights, smartCARS3_PirepData, smartCARS3_Flights, smartCARS3_FlightAnalyses, smartCARS3_Tokens, smartCARS3_SignedNonces, smartCARS3_RegistrationEvents, smartCARS3_Housekeeping, smartCARS3_AutoUpdate;

DELETE FROM phpvms_acarsdata;
DELETE FROM phpvms_bids;
DELETE FROM phpvms_pirepcomments;
DELETE FROM phpvms_pirepvalues;
DELETE FROM phpvms_pireps;
DELETE FROM phpvms_schedules;
DELETE FROM phpvms_aircraft;
DELETE FROM phpvms_fieldvalues;
DELETE FROM phpvms_customfields;
DELETE FROM phpvms_news;
DELETE FROM phpvms_pilots;
DELETE FROM phpvms_groupmembers WHERE pilotid > 7;
DELETE FROM phpvms_activityfeed WHERE pilotid > 7;
DELETE FROM phpvms_ranks;
DELETE FROM phpvms_airports;
DELETE FROM phpvms_airlines;

ALTER TABLE phpvms_acarsdata AUTO_INCREMENT = 1;
ALTER TABLE phpvms_bids AUTO_INCREMENT = 1;
ALTER TABLE phpvms_pireps AUTO_INCREMENT = 1;
ALTER TABLE phpvms_schedules AUTO_INCREMENT = 1;
ALTER TABLE phpvms_aircraft AUTO_INCREMENT = 1;
ALTER TABLE phpvms_pilots AUTO_INCREMENT = 1;
ALTER TABLE phpvms_fieldvalues AUTO_INCREMENT = 1;
ALTER TABLE phpvms_customfields AUTO_INCREMENT = 1;
ALTER TABLE phpvms_news AUTO_INCREMENT = 1;

INSERT INTO phpvms_airlines (id, code, name, enabled) VALUES (1, 'VMS', 'phpVMS Airlines', 1);

INSERT INTO phpvms_airports (id, icao, name, country, lat, lng, hub, fuelprice, chartlink) VALUES
    (1, 'KJFK', 'Kennedy International', 'USA', 40.6398, -73.7787, 1, 0, ''),
    (2, 'KBOS', 'Boston Logan International', 'USA', 42.3643, -71.0052, 0, 0, ''),
    (3, 'KPHL', 'Philadelphia International', 'USA', 39.8719, -75.2411, 0, 0, ''),
    (4, 'KDCA', 'Ronald Reagan Washington National', 'USA', 38.8521, -77.0377, 0, 0, '');

INSERT INTO phpvms_ranks (rankid, `rank`, rankimage, minhours, payrate) VALUES
    (1, 'New Hire', '', 0, 18.0),
    (2, 'Captain', '', 100, 40.0);

INSERT INTO phpvms_aircraft (id, icao, name, fullname, registration, downloadlink, imagelink, `range`, weight, cruise, maxpax, maxcargo, minrank, ranklevel, enabled) VALUES
    (1, 'B738', 'B737-800', 'Boeing 737-800', 'N738VM', '', '', '3000', '174200', '450', 162, 5000, 0, 0, 1),
    (2, 'A320', 'A320', 'Airbus A320', 'N320VM', '', '', '3300', '172000', '450', 150, 4000, 0, 0, 0),
    (3, 'B77W', 'B777-300ER', 'Boeing 777-300ER', 'N777VM', '', '', '7300', '775000', '490', 396, 40000, 2, 2, 1);

INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES
    (1, 'VMS', '100', 'KJFK', 'KBOS', '', '', '1', '24000', 163, '08:00', '09:15', 1.15, '0123456', 150, 'P', '', 1),
    (2, 'VMS', '200', 'KBOS', 'KJFK', '', '', '1', '24000', 163, '11:00', '12:15', 1.15, '0123456', 150, 'P', '', 1),
    (3, 'VMS', '300', 'KJFK', 'KBOS', '', '', '1', '24000', 163, '15:00', '16:15', 1.15, '0123456', 150, 'P', '', 0),
    (4, 'VMS', '400', 'KJFK', 'KBOS', 'MERIT ROBUC', '', '1', '26000', 163, '18:00', '19:20', 1.20, '0123456', 150, 'P', '', 1),
    (5, 'VMS', '500', 'KJFK', 'KPHL', 'DIXIE', '', '1', '12000', 82, '07:00', '07:55', 0.55, '0123456', 120, 'P', '', 1),
    (6, 'VMS', '600', 'KBOS', 'KDCA', 'ORW V16 JFK', '', '1', '30000', 346, '09:00', '10:50', 1.50, '0123456', 180, 'P', '', 1),
    (7, 'VMS', '700', 'KDCA', 'KJFK', 'SWANN', '', '3', '28000', 185, '13:00', '15:30', 2.30, '0123456', 160, 'C', '', 1),
    (8, 'VMS', '800', 'KPHL', 'KBOS', 'PTW', '', '1', '27000', 243, '20:00', '21:25', 1.25, '0123456', 140, 'P', '', 1);

INSERT INTO phpvms_pilots (pilotid, firstname, lastname, email, code, location, hub, password, salt, rankid, `rank`, ranklevel, confirmed, retired, joindate) VALUES
    (1, 'Active', 'Pilot', 'active@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt1')), 'salt1', 1, 'New Hire', 1, 1, 0, NOW()),
    (2, 'Pending', 'Pilot', 'pending@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt2')), 'salt2', 1, 'New Hire', 1, 0, 0, NOW()),
    (3, 'Rejected', 'Pilot', 'rejected@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt3')), 'salt3', 1, 'New Hire', 1, 2, 0, NOW()),
    (4, 'Inactive', 'Pilot', 'inactive@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt4')), 'salt4', 1, 'New Hire', 1, 1, 1, NOW()),
    (5, 'Banned', 'Pilot', 'banned@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt5')), 'salt5', 1, 'New Hire', 1, 1, 2, NOW()),
    (6, 'OnLeave', 'Pilot', 'onleave@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt6')), 'salt6', 1, 'New Hire', 1, 1, 3, NOW()),
    (7, 'Second', 'Pilot', 'second@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt7')), 'salt7', 1, 'New Hire', 1, 1, 0, NOW());

INSERT INTO phpvms_customfields (fieldid, title, fieldname, value, type, public, showonregister, required) VALUES
    (1, 'VATSIM ID', 'VATSIM_ID', '', 'text', 0, 1, 0);

INSERT INTO phpvms_fieldvalues (id, fieldid, pilotid, value) VALUES (1, 1, 1, '1234567');

INSERT INTO phpvms_news (id, subject, body, postdate, postedby) VALUES
    (1, 'Welcome', 'Welcome to phpVMS Airlines.', '2026-01-01 12:00:00', '');

INSERT INTO phpvms_pireps (pirepid, pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, submitdate, modifieddate, accepted, log, `load`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata) VALUES
    (1, 1, 'VMS', '100', 'KJFK', 'KBOS', '', '', '1', '1.15', '01:15:00', 163, -120, NOW(), NOW(), 1, '', 120, 3500, 150, 18, 0, '', 0, 'smartCARS', 0, '');

SET FOREIGN_KEY_CHECKS = 1;

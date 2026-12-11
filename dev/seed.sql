SET FOREIGN_KEY_CHECKS = 0;

DROP TRIGGER IF EXISTS smartcars_check_refuse_bid_delete;
DROP TABLE IF EXISTS smartCARS3_Schema, smartCARS3_Sessions, smartCARS3_FlightData, smartCARS3_OngoingFlights, smartCARS3_BidAircraft, smartCARS3_LoginAttempts, smartCARS3_FiledFlights;

DELETE FROM phpvms_acarsdata;
DELETE FROM phpvms_bids;
DELETE FROM phpvms_pirepcomments;
DELETE FROM phpvms_pirepvalues;
DELETE FROM phpvms_pireps;
DELETE FROM phpvms_schedules;
DELETE FROM phpvms_aircraft;
DELETE FROM phpvms_pilots;
DELETE FROM phpvms_ranks;
DELETE FROM phpvms_airports;
DELETE FROM phpvms_airlines;

ALTER TABLE phpvms_acarsdata AUTO_INCREMENT = 1;
ALTER TABLE phpvms_bids AUTO_INCREMENT = 1;
ALTER TABLE phpvms_pireps AUTO_INCREMENT = 1;
ALTER TABLE phpvms_schedules AUTO_INCREMENT = 1;
ALTER TABLE phpvms_aircraft AUTO_INCREMENT = 1;
ALTER TABLE phpvms_pilots AUTO_INCREMENT = 1;

INSERT INTO phpvms_airlines (id, code, name, enabled) VALUES (1, 'VMS', 'phpVMS Airlines', 1);

INSERT INTO phpvms_airports (id, icao, name, country, lat, lng, hub, fuelprice, chartlink) VALUES
    (1, 'KJFK', 'Kennedy International', 'USA', 40.6398, -73.7787, 1, 0, ''),
    (2, 'KBOS', 'Boston Logan International', 'USA', 42.3643, -71.0052, 0, 0, '');

INSERT INTO phpvms_ranks (rankid, `rank`, rankimage, minhours, payrate) VALUES (1, 'New Hire', '', 0, 18.0);

INSERT INTO phpvms_aircraft (id, icao, name, fullname, registration, downloadlink, imagelink, `range`, weight, cruise, maxpax, maxcargo, minrank, ranklevel, enabled) VALUES
    (1, 'B738', 'B737-800', 'Boeing 737-800', 'N738VM', '', '', '3000', '174200', '450', 162, 5000, 0, 0, 1),
    (2, 'A320', 'A320', 'Airbus A320', 'N320VM', '', '', '3300', '172000', '450', 150, 4000, 0, 0, 0);

INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES
    (1, 'VMS', '100', 'KJFK', 'KBOS', '', '', '1', '24000', 163, '08:00', '09:15', 1.15, '0123456', 150, 'P', '', 1),
    (2, 'VMS', '200', 'KBOS', 'KJFK', '', '', '1', '24000', 163, '11:00', '12:15', 1.15, '0123456', 150, 'P', '', 1),
    (3, 'VMS', '300', 'KJFK', 'KBOS', '', '', '1', '24000', 163, '15:00', '16:15', 1.15, '0123456', 150, 'P', '', 0);

INSERT INTO phpvms_pilots (pilotid, firstname, lastname, email, code, location, hub, password, salt, rankid, `rank`, ranklevel, confirmed, retired, joindate) VALUES
    (1, 'Active', 'Pilot', 'active@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt1')), 'salt1', 1, 'New Hire', 1, 1, 0, NOW()),
    (2, 'Pending', 'Pilot', 'pending@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt2')), 'salt2', 1, 'New Hire', 1, 0, 0, NOW()),
    (3, 'Rejected', 'Pilot', 'rejected@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt3')), 'salt3', 1, 'New Hire', 1, 2, 0, NOW()),
    (4, 'Inactive', 'Pilot', 'inactive@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt4')), 'salt4', 1, 'New Hire', 1, 1, 1, NOW()),
    (5, 'Banned', 'Pilot', 'banned@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt5')), 'salt5', 1, 'New Hire', 1, 1, 2, NOW()),
    (6, 'OnLeave', 'Pilot', 'onleave@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt6')), 'salt6', 1, 'New Hire', 1, 1, 3, NOW()),
    (7, 'Second', 'Pilot', 'second@example.com', 'VMS', 'US', 'KJFK', MD5(CONCAT('password', 'salt7')), 'salt7', 1, 'New Hire', 1, 1, 0, NOW());

INSERT INTO phpvms_pireps (pirepid, pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, submitdate, modifieddate, accepted, log, `load`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata) VALUES
    (1, 1, 'VMS', '100', 'KJFK', 'KBOS', '', '', '1', '1.15', '01:15:00', 163, -120, NOW(), NOW(), 1, '', 120, 3500, 150, 18, 0, '', 0, 'smartCARS', 0, '');

SET FOREIGN_KEY_CHECKS = 1;

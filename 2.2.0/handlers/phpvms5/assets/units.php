<?php
define('MILES_PER_NAUTICAL_MILE', 1.15078);
define('KILOMETERS_PER_NAUTICAL_MILE', 1.852);
define('POUNDS_PER_KILOGRAM', 2.20462);

function vaDistanceUnit()
{
    $unit = strtolower(trim((string) Config::Get('UNITS')));
    return in_array($unit, array('mi', 'km'), true) ? $unit : 'nm';
}

function nauticalMileFactor()
{
    switch (vaDistanceUnit()) {
        case 'mi':
            return MILES_PER_NAUTICAL_MILE;
        case 'km':
            return KILOMETERS_PER_NAUTICAL_MILE;
        default:
            return 1.0;
    }
}

function distanceToNm($vaValue)
{
    return floatval($vaValue) / nauticalMileFactor();
}

function nmToVaDistance($nm)
{
    return floatval($nm) * nauticalMileFactor();
}

function isCargoInKilograms()
{
    return in_array(strtolower(trim((string) Config::Get('CARGO_UNITS'))), array('kg', 'kgs'), true);
}

function cargoToLbs($vaValue)
{
    return isCargoInKilograms() ? floatval($vaValue) * POUNDS_PER_KILOGRAM : floatval($vaValue);
}

function lbsToCargo($lbs)
{
    return isCargoInKilograms() ? floatval($lbs) / POUNDS_PER_KILOGRAM : floatval($lbs);
}

// phpVMS 5 stores flight times as H.MM: 2.30 is 2 h 30 min, not 2.5 h.
function flightTimeMinutesSql($column)
{
    return '(FLOOR(' . $column . ') * 60 + ROUND((' . $column . ' - FLOOR(' . $column . ')) * 100))';
}

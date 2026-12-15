<?php
// The public halves of the keys smartCARS signs its requests to this site with, by key id (the keys
// phpVMS 7 bundles). They can only verify a signature, never make one, so shipping them is safe. A list,
// so a new key can ship before the old one is retired. While it is empty, no signed request is accepted.
const SMARTCARS_AIRLINE_PUBLIC_KEYS = array(
    'airline-convex-prod-2026-12-31c378' => "-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEtPoGchJaQOIRjXzwcKmoLuUTAVs6\nrSYGIBlnH5vGfwBiqeaTIUs2+c76/gdoNbsaNsyLfmblXbW0vwSmkNW9GA==\n-----END PUBLIC KEY-----\n",
);

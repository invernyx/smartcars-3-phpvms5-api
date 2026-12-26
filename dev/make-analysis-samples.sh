#!/usr/bin/env bash
set -euo pipefail

# Signs the sample analyses dev/checks/analyses.sh uploads with a new test key. Only its public half is
# kept (dev/analysis-test-key.pem, mounted into the dev site); the private half is deleted on exit.

DEV_DIR="$(cd "$(dirname "$0")" && pwd)"
SAMPLES_DIR="$DEV_DIR/checks/analysis-samples"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

openssl genrsa -out "$WORK_DIR/private.pem" 3072 2>/dev/null
openssl rsa -in "$WORK_DIR/private.pem" -pubout -out "$DEV_DIR/analysis-test-key.pem" 2>/dev/null
mkdir -p "$SAMPLES_DIR"

sign() {
    local name="$1" payload="$2" signature
    signature=$(printf '%s' "smartcars-analysis-v1.$payload" | openssl dgst -sha256 -sign "$WORK_DIR/private.pem" | base64 | tr -d '\n')
    jq -na --arg payload "$payload" --arg signature "$signature" '{payload: $payload, signature: $signature}' > "$SAMPLES_DIR/$name.json"
}

payload() {
    local kind="$1" pilot_kind="$2" pilot_id="$3" version="$4" analysis="$5"
    jq -nc --arg kind "$kind" --arg pilotKind "$pilot_kind" --argjson pilotId "$pilot_id" --argjson version "$version" --argjson analysis "$analysis" \
        '{version: $version, kind: $kind, pilot: {kind: $pilotKind, id: $pilotId}, communityId: 0, trackingId: "AnTrack00001", level: "full", computedAt: 1765500000000, analysis: $analysis}'
}

LANDING='{"touchdown":{"rateFpm":-142.666},"overall":"Butter","source":"signed","airport":"Cura\u00e7ao","flags":{}}'
TAKEOFF='{"source":"signed-takeoff","rotation":{}}'

sign landing "$(payload landing airline 1 1 "$LANDING")"
sign takeoff "$(payload takeoff airline 1 1 "$TAKEOFF")"
sign landing-other-pilot "$(payload landing airline 7 1 "$LANDING")"
sign landing-tfdi-pilot "$(payload landing tfdi 99 1 "$LANDING")"
sign landing-version-2 "$(payload landing airline 1 2 "$LANDING")"
sign landing-no-analysis "$(payload landing airline 1 1 null)"
echo "Wrote $DEV_DIR/analysis-test-key.pem and the samples in $SAMPLES_DIR"

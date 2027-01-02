#!/usr/bin/env bash
# What the lock screen's fingerprint label says in each hyprlock state.
# Run: bash tests/fprint-prompt.bash
set -u
script="$(cd "$(dirname "$0")/.." && pwd)/symlinked/config/hypr/scripts/fprint-prompt"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/usb/1-10" "$tmp/usb/usb1" "$tmp/none" "$tmp/run"
echo 27c6 > "$tmp/usb/1-10/idVendor"
echo 533c > "$tmp/usb/1-10/idProduct"
failed=0
ready="Scan fingerprint to unlock"
off="Fingerprint disabled — use your password"

# check <name> <expected glob> <usb dir> <uptime> <prompt> <fail>
check() {
  local out
  echo "$4.50 99.0" > "$tmp/uptime"
  out=$(FPRINT_USB="$tmp/$3" FPRINT_UPTIME="$tmp/uptime" XDG_RUNTIME_DIR="$tmp/run" sh "$script" "$5" "$6" 2>&1)
  # shellcheck disable=SC2053  # the expected text is a glob
  if [[ "$out" == $2 ]]; then echo "ok   $1"; else echo "FAIL $1: got '$out'"; failed=1; fi
}

check "ready" "$ready" usb 100 "$ready" ""
check "finger on the sensor" "Reading.*" usb 100 "Reading" ""
check "no match asks again" "Could not match fingerprint. Try again." usb 100 \
  "Could not match fingerprint. Try again." "Fingerprint did not match"
check "3-minute cutoff is a notice" "$off" usb 100 "$ready" "Fingerprint device disconnected"
check "reader really gone" "Fingerprint reader not found*" none 100 "$ready" "Fingerprint device disconnected"
check "too many tries" "Fingerprint disabled after too many tries*" usb 100 "Reading" \
  "Fingerprint auth disabled (too many failed attempts)"
check "too many tries, re-armed by a suspend" "$ready" usb 100 "$ready" \
  "Fingerprint auth disabled (too many failed attempts)"
check "unknown error is a fault" "Fingerprint reader error*" usb 100 "Reading" \
  "Fingerprint auth disabled (unknown error)"
check "failed restart is a fault" "Fingerprint reader error*" usb 100 "Reading" \
  "Fingerprint auth disabled (failed to restart)"
check "no reader: nothing" "" none 100 "" ""
check "starting" "Starting fingerprint reader.*" usb 200 "" ""
for t in 202 204 206 208; do check "still starting at $t" "Starting*" usb $t "" ""; done
check "never started" "$off" usb 210 "" ""
check "starting again after a suspend" "Starting*" usb 900 "" ""

(( failed )) && exit 1
echo "all passed"

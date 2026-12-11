#!/bin/bash
# Sends one sync debug command to the Nituva Sync app on a real iPhone/iPad and prints the result.
# Same command channel as cmd.sh (simulators), but through `xcrun devicectl`.
#
#   scripts/sync-e2e/cmd-device.sh <device id> <command>
#   scripts/sync-e2e/cmd-device.sh 00008140-000A74403610801C enable
#
# Needs: Nituva Sync (scheme "Nituva Sync") installed, OPEN on screen, a `sync-test…` login signed in.
# `dump` and `cloud-dump` also copy their JSON to scripts/sync-e2e/results/<id>/.
set -euo pipefail

DEVICE="${1:?device id}"
COMMAND="${2:?command, or @file to read the command from a file}"
if [ "${COMMAND:0:1}" = "@" ]; then COMMAND="$(cat "${COMMAND:1}")"; fi
BUNDLE="com.arthurrios.FinanceApp.synctest"
TIMEOUT="${TIMEOUT:-180}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

copy_to() {   # local file -> app container path
  xcrun devicectl device copy to --device "$DEVICE" --domain-type appDataContainer \
    --domain-identifier "$BUNDLE" --source "$1" --destination "$2" >/dev/null
}
copy_from() { # app container path -> local file; fails if missing
  xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
    --domain-identifier "$BUNDLE" --source "$1" --destination "$2" >/dev/null 2>&1
}

# Clear the old result first, so a stale answer is never read.
: > "$WORK/empty"
copy_to "$WORK/empty" "Documents/sync-debug/result.json"
printf '%s\n' "$COMMAND" > "$WORK/command.txt"
copy_to "$WORK/command.txt" "Documents/sync-debug/command.txt"

for _ in $(seq 1 $((TIMEOUT / 3))); do
  sleep 3
  if copy_from "Documents/sync-debug/result.json" "$WORK/result.json" && [ -s "$WORK/result.json" ]; then
    cat "$WORK/result.json"
    echo
    case "$COMMAND" in
      dump|cloud-dump)
        OUT="$(dirname "$0")/results/$DEVICE"
        mkdir -p "$OUT"
        copy_from "Documents/sync-debug/$COMMAND.json" "$OUT/$COMMAND.json"
        echo "copied to $OUT/$COMMAND.json"
        ;;
    esac
    exit 0
  fi
done
echo "no answer in ${TIMEOUT}s (is Nituva Sync open on the device?)" >&2
exit 1

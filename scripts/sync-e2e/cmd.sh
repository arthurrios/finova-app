#!/bin/bash
# Sends one sync debug command to the Nituva Debug app on a simulator and prints the result.
# Cloud sync plan step 5; docs/cloud-sync-e2e-test-plan.md section 4.
#
#   scripts/sync-e2e/cmd.sh <simulator id> <command>
#   scripts/sync-e2e/cmd.sh E6706A50-3226-47CB-A725-8A61252473CF sync-now
#   scripts/sync-e2e/cmd.sh <id> "edit?table=transactions&uuid=…&field=amount&value=5000"
#
# Needs: the Debug build installed and running, a `sync-test…` login signed in.
# `dump` and `cloud-dump` also copy dump.json / cloud-dump.json to scripts/sync-e2e/results/<id>/.
set -euo pipefail

DEVICE="${1:?simulator id}"
COMMAND="${2:?command}"
BUNDLE="com.arthurrios.FinanceApp"
TIMEOUT="${TIMEOUT:-180}"

DATA="$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data)"
FOLDER="$DATA/Documents/sync-debug"
mkdir -p "$FOLDER"
rm -f "$FOLDER/result.json"
printf '%s\n' "$COMMAND" > "$FOLDER/command.txt"

for _ in $(seq 1 "$TIMEOUT"); do
  if [ -f "$FOLDER/result.json" ]; then
    cat "$FOLDER/result.json"
    case "$COMMAND" in
      dump|cloud-dump)
        OUT="$(dirname "$0")/results/$DEVICE"
        mkdir -p "$OUT"
        cp "$FOLDER/$COMMAND.json" "$OUT/"
        echo "copied to $OUT/$COMMAND.json"
        ;;
    esac
    exit 0
  fi
  sleep 1
done
echo "no answer in ${TIMEOUT}s (is the Debug app running?)" >&2
exit 1

#!/usr/bin/env bash
# Pick an available iPhone simulator, boot it, and optionally wait until it is ready.
# Usage:
#   scripts/ci-boot-simulator.sh start   # prints the UDID on stdout
#   scripts/ci-boot-simulator.sh wait UDID
set -euo pipefail

pick_udid() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
chosen = None
for runtime, devices in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for device in devices:
        if device.get("isAvailable") and str(device.get("name", "")).startswith("iPhone"):
            chosen = device["udid"]
            print(device["name"], runtime, file=sys.stderr)
            break
    if chosen:
        break
if not chosen:
    raise SystemExit("no iPhone simulator is available")
print(chosen)
'
}

case "${1:-}" in
  start)
    udid="$(pick_udid)"
    xcrun simctl boot "$udid" >/dev/null 2>&1 || true
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
      echo "udid=$udid" >> "$GITHUB_OUTPUT"
    fi
    echo "$udid"
    ;;
  wait)
    udid="${2:-}"
    if [[ -z "$udid" ]]; then
      echo "usage: ci-boot-simulator.sh wait UDID" >&2
      exit 1
    fi
    xcrun simctl bootstatus "$udid" -b
    ;;
  *)
    echo "usage: ci-boot-simulator.sh start|wait" >&2
    exit 1
    ;;
esac

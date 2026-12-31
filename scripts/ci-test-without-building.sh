#!/usr/bin/env bash
# Run already-built simulator tests.
# Usage:
#   scripts/ci-test-without-building.sh logic [UDID]
#   scripts/ci-test-without-building.sh ui [UDID]
#
# UI tests need STASH_UI_URL, STASH_UI_USER, and STASH_UI_PASSWORD for the
# disposable localhost server started by scripts/ci-stash-server.sh.
set -euo pipefail

suite="${1:-}"
udid="${2:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

derived_data="${DERIVED_DATA:-$HOME/dd-stash}"
products="${SIMULATOR_BUILD_PRODUCTS:-$derived_data/Build/Products}"

case "$suite" in
  logic) only="StashLogicTests" ;;
  ui) only="StashUITests" ;;
  *)
    echo "usage: ci-test-without-building.sh logic|ui [UDID]" >&2
    exit 1
    ;;
esac

xctestrun="$(find "$products" -name '*.xctestrun' -print -quit)"
if [[ -z "$xctestrun" ]]; then
  echo "no xctestrun found under $products; run scripts/ci-build-for-testing.sh first" >&2
  exit 1
fi

if [[ -z "$udid" ]]; then
  udid="$(bash scripts/ci-boot-simulator.sh start)"
  bash scripts/ci-boot-simulator.sh wait "$udid"
fi

destination="platform=iOS Simulator,id=${udid}"

if [[ "$suite" == "ui" ]]; then
  if [[ -z "${STASH_UI_URL:-}" || -z "${STASH_UI_USER:-}" || -z "${STASH_UI_PASSWORD:-}" ]]; then
    echo "STASH_UI_URL, STASH_UI_USER, and STASH_UI_PASSWORD are required for UI tests" >&2
    exit 1
  fi
  TEST_RUNNER_STASH_UI_URL="$STASH_UI_URL" \
  TEST_RUNNER_STASH_UI_USER="$STASH_UI_USER" \
  TEST_RUNNER_STASH_UI_PASSWORD="$STASH_UI_PASSWORD" \
  TEST_RUNNER_STASH_UI_ARTIFACTS="${STASH_UI_ARTIFACTS:-}" \
  xcodebuild test-without-building \
    -xctestrun "$xctestrun" \
    -destination "$destination" \
    -only-testing:"$only" \
    -parallel-testing-enabled NO
else
  xcodebuild test-without-building \
    -xctestrun "$xctestrun" \
    -destination "$destination" \
    -only-testing:"$only" \
    -parallel-testing-enabled NO
fi

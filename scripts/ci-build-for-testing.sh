#!/usr/bin/env bash
# Generate the Xcode project if needed and build the simulator tests once.
# Products land in DERIVED_DATA (default: $HOME/dd-stash).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

derived_data="${DERIVED_DATA:-$HOME/dd-stash}"
spm_source="${SPM_SOURCE:-$HOME/spm-source}"

if [[ ! -d StashApp.xcodeproj ]]; then
  bash scripts/ci-ensure-xcodegen.sh >/dev/null
  xcodegen generate
fi

if [[ -f Package.resolved ]]; then
  mkdir -p StashApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
  cp Package.resolved StashApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
fi

rm -rf "$derived_data/Index.noindex" "$derived_data/Logs"

xcodebuild build-for-testing \
  -project StashApp.xcodeproj \
  -scheme StashApp \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$derived_data" \
  -clonedSourcePackagesDirPath "$spm_source" \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGNING_REQUIRED=NO \
  "CODE_SIGN_IDENTITY=-" \
  "DEVELOPMENT_TEAM=" \
  CODE_SIGN_STYLE=Automatic

echo "xctestrun files:"
find "$derived_data/Build/Products" -name '*.xctestrun' -print

#!/usr/bin/env bash
# Install XcodeGen when it is not already on PATH, then print its version.
set -euo pipefail

if ! command -v xcodegen >/dev/null 2>&1; then
  export HOMEBREW_NO_AUTO_UPDATE=1
  export HOMEBREW_NO_INSTALL_CLEANUP=1
  export HOMEBREW_NO_ANALYTICS=1
  brew install xcodegen
fi

xcodegen --version

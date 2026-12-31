#!/usr/bin/env bash
# Make sure ffmpeg and ffprobe can encode the UI-test fixtures.
# A restored Homebrew Cellar is used only after those kegs are linked and both
# tools run with libx264 and libx265. A restore that stays unusable is reinstalled.
set -euo pipefail

export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
export HOMEBREW_NO_ANALYTICS=1

# Formulae poured for ffmpeg 9.1_1 on the macos-26 arm64 runner.
# brew link recreates the opt, bin, and lib symlinks a Cellar restore leaves behind.
FFMPEG_FORMULAE=(
  dav1d
  mpg123
  lame
  libvmaf
  libvpx
  opus
  sdl3
  sdl2-compat
  svt-av1
  x264
  x265
  ffmpeg
)

ffmpeg_ready() {
  command -v ffmpeg >/dev/null 2>&1 || return 1
  command -v ffprobe >/dev/null 2>&1 || return 1
  ffmpeg -hide_banner -encoders 2>/dev/null | grep -q 'libx264' || return 1
  ffmpeg -hide_banner -encoders 2>/dev/null | grep -q 'libx265' || return 1
  ffprobe -version >/dev/null 2>&1 || return 1
  return 0
}

print_versions() {
  ffmpeg -version | head -n 1
  ffprobe -version | head -n 1
}

brew_prefix() {
  brew --prefix 2>/dev/null || true
}

keg_present() {
  local formula="$1"
  local prefix
  prefix="$(brew_prefix)"
  [[ -n "$prefix" && -d "$prefix/Cellar/$formula" ]]
}

use_brew_bin() {
  local prefix
  prefix="$(brew_prefix)"
  if [[ -n "$prefix" ]]; then
    export PATH="$prefix/bin:$PATH"
  fi
  hash -r
}

link_restored_kegs() {
  local formula
  for formula in "${FFMPEG_FORMULAE[@]}"; do
    if keg_present "$formula"; then
      echo "linking restored keg $formula"
      # A keg-only formula can refuse to link. The readiness check decides
      # whether ffmpeg itself is usable after the links that did succeed.
      if ! brew link --overwrite "$formula"; then
        echo "brew link --overwrite $formula did not succeed" >&2
      fi
    fi
  done
  use_brew_bin
}

if ffmpeg_ready; then
  echo "using existing ffmpeg and ffprobe"
  print_versions
  exit 0
fi

if command -v brew >/dev/null 2>&1 && keg_present ffmpeg; then
  echo "ffmpeg is installed but not ready; linking restored Homebrew kegs"
  link_restored_kegs
fi

if ffmpeg_ready; then
  echo "using linked ffmpeg and ffprobe"
  print_versions
  exit 0
fi

if ! command -v brew >/dev/null 2>&1; then
  echo "ffmpeg and ffprobe are not ready, and Homebrew is not available to install them" >&2
  exit 1
fi

if keg_present ffmpeg; then
  echo "ffmpeg is still not ready after linking; reinstalling ffmpeg"
  if ! brew reinstall ffmpeg; then
    echo "brew reinstall ffmpeg failed" >&2
    exit 1
  fi
else
  echo "ffmpeg is not installed; installing ffmpeg"
  if ! brew install ffmpeg; then
    echo "brew install ffmpeg failed" >&2
    exit 1
  fi
fi

use_brew_bin

if ! ffmpeg_ready; then
  echo "ffmpeg or ffprobe is still missing or lacks libx264/libx265 after install" >&2
  exit 1
fi

print_versions

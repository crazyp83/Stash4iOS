#!/usr/bin/env bash
# Make sure ffmpeg and ffprobe can encode the UI-test fixtures.
# A restored Homebrew cache is used only when both tools run and expose
# libx264 and libx265. Otherwise Homebrew installs ffmpeg from scratch.
set -euo pipefail

ffmpeg_ready() {
  command -v ffmpeg >/dev/null 2>&1 || return 1
  command -v ffprobe >/dev/null 2>&1 || return 1
  ffmpeg -hide_banner -encoders 2>/dev/null | grep -q 'libx264' || return 1
  ffmpeg -hide_banner -encoders 2>/dev/null | grep -q 'libx265' || return 1
  ffprobe -version >/dev/null 2>&1 || return 1
  return 0
}

if ffmpeg_ready; then
  echo "using existing ffmpeg and ffprobe"
  ffmpeg -version | head -n 1
  ffprobe -version | head -n 1
  exit 0
fi

export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
export HOMEBREW_NO_ANALYTICS=1
brew install ffmpeg

if ! ffmpeg_ready; then
  echo "ffmpeg or ffprobe is still missing libx264/libx265 after install" >&2
  exit 1
fi

ffmpeg -version | head -n 1
ffprobe -version | head -n 1

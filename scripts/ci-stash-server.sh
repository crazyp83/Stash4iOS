#!/usr/bin/env bash
# Starts a disposable local Stash for the iOS simulator tests.
# On macOS this downloads the official v0.32.0 stash-macos binary.
# Credentials are read from the environment and are never written into the repo.
set -euo pipefail

root="${STASH_UI_ROOT:-}"
if [[ -z "$root" ]]; then
  echo "STASH_UI_ROOT is required" >&2
  exit 1
fi

url="${STASH_UI_URL:-http://127.0.0.1:9999}"
case "$url" in
  http://127.0.0.1:*|http://localhost:*) ;;
  *)
    echo "refusing a non-local Stash URL" >&2
    exit 1
    ;;
esac

port="${url##*:}"
port="${port%%/*}"
pid_file="$root/stash.pid"
log_file="$root/stash.log"

stop_server() {
  if [[ -f "$pid_file" ]]; then
    pid="$(cat "$pid_file")"
    if kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.5
      done
      kill -9 "$pid" 2>/dev/null || true
    fi
    rm -f "$pid_file"
  fi
}

case "${1:-}" in
  stop)
    stop_server
    exit 0
    ;;
  start) ;;
  *)
    echo "usage: ci-stash-server.sh start|stop" >&2
    exit 1
    ;;
esac

if [[ -z "${STASH_UI_USER:-}" || -z "${STASH_UI_PASSWORD:-}" ]]; then
  echo "STASH_UI_USER and STASH_UI_PASSWORD are required" >&2
  exit 1
fi

case "$(uname -s)" in
  Darwin)
    asset="stash-macos"
    checksum="e9cbaf47f4b4139f747cad02f1c9415b9f90fd8ec26e7f46286ce6d55cb6bb6a"
    ;;
  Linux)
    asset="stash-linux"
    checksum="3cdcedb72142eeade868074e21090c02e97565402725f172b616d1894b3df04f"
    ;;
  *)
    echo "unsupported operating system" >&2
    exit 1
    ;;
esac

mkdir -p "$root/library" "$root/generated" "$root/blobs" "$root/cache"
stop_server

ffmpeg -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc=size=320x240:rate=10" \
  -f lavfi -i "sine=frequency=440:sample_rate=44100" \
  -t 60 -shortest \
  -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -b:a 64k -movflags +faststart \
  "$root/library/h264.mp4"
ffmpeg -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc=size=320x240:rate=10" \
  -f lavfi -i "sine=frequency=440:sample_rate=44100" \
  -t 4 -shortest \
  -c:v libx265 -preset ultrafast -pix_fmt yuv420p -tag:v hvc1 -c:a aac -b:a 64k -movflags +faststart \
  "$root/library/hevc.mp4"
ffmpeg -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc=size=320x240:rate=10" \
  -f lavfi -i "sine=frequency=440:sample_rate=44100" \
  -t 4 -shortest \
  -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -b:a 64k \
  "$root/library/h264.mkv"

if [[ -n "${STASH_BIN_CACHE:-}" ]]; then
  mkdir -p "$STASH_BIN_CACHE"
  binary="$STASH_BIN_CACHE/$asset"
else
  binary="$root/$asset"
fi
if [[ ! -x "$binary" ]] || ! python3 - "$binary" "$checksum" <<'PY'
import hashlib, sys
digest = hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()
raise SystemExit(0 if digest == sys.argv[2] else 1)
PY
then
  curl -fsSL -o "$binary" "https://github.com/stashapp/stash/releases/download/v0.32.0/$asset"
  chmod +x "$binary"
  python3 - "$binary" "$checksum" <<'PY'
import hashlib, sys
digest = hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()
if digest != sys.argv[2]:
    raise SystemExit(f"checksum mismatch for {sys.argv[1]}")
PY
fi

ffmpeg_path="$(command -v ffmpeg)"
ffprobe_path="$(command -v ffprobe)"
cat > "$root/config.yml" <<EOF
host: 127.0.0.1
port: $port
database: $root/stash-go.sqlite
generated: $root/generated
blobs_path: $root/blobs
blobs_storage: FILESYSTEM
cache: $root/cache
calculate_md5: false
ffmpeg_path: $ffmpeg_path
ffprobe_path: $ffprobe_path
stash:
  - path: $root/library
    excludevideo: false
    excludeimage: true
EOF

nohup "$binary" --nobrowser -c "$root/config.yml" >"$log_file" 2>&1 &
echo $! > "$pid_file"

ready=0
for _ in $(seq 1 60); do
  if curl -fsS "$url/healthz" >/dev/null 2>&1; then
    ready=1
    break
  fi
  if ! kill -0 "$(cat "$pid_file")" 2>/dev/null; then
    echo "Stash exited during startup" >&2
    tail -n 80 "$log_file" >&2 || true
    exit 1
  fi
  sleep 0.2
done
if [[ "$ready" != 1 ]]; then
  echo "Stash did not answer /healthz" >&2
  tail -n 80 "$log_file" >&2 || true
  exit 1
fi

export STASH_UI_URL="$url"
python3 "$(dirname "$0")/ci-stash-setup.py"
echo "disposable Stash ready at $url"

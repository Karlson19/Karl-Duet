#!/usr/bin/env bash
# Launch EmailBot Ops Flutter app pre-connected using API_AUTH_TOKEN from .env.
# Usage:
#   ./scripts/run_flutter.sh             # launches Linux desktop app
#   ./scripts/run_flutter.sh chrome      # launches in Chrome web
#   ./scripts/run_flutter.sh android     # launches on connected Android device
#   ./scripts/run_flutter.sh apk         # builds release Android APK pre-configured
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$ROOT_DIR/.env"
TARGET="${1:-linux}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "ERROR: $ENV_FILE not found." >&2
  exit 1
fi

TOKEN="$(grep -E '^API_AUTH_TOKEN=' "$ENV_FILE" | head -n1 | cut -d'=' -f2-)"
PORT="$(grep -E '^API_PORT=' "$ENV_FILE" | head -n1 | cut -d'=' -f2- || true)"
PORT="${PORT:-8080}"
URL="${EMAILBOT_URL:-http://127.0.0.1:${PORT}}"

cd "$ROOT_DIR/flutter_app"

# The engine behind Jarvis's natural voice (sherpa-onnx, Apache-2.0). Too big for git, pinned by checksum.
ENGINE="android/app/libs/sherpa-onnx-2.0.4.aar"
ENGINE_SHA="1a0408dd0b315e20c2f7a340476c56e5581e923f44e0dc38e9f7750640905efc"
if [[ "$TARGET" == "apk" || "$TARGET" == "android" ]] && ! echo "$ENGINE_SHA  $ENGINE" | sha256sum -c --status 2>/dev/null; then
  echo "Fetching the voice engine (58 MB)..."
  mkdir -p "$(dirname "$ENGINE")"
  curl -fL --retry 3 -o "$ENGINE" "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-2.0.4.aar"
  echo "$ENGINE_SHA  $ENGINE" | sha256sum -c
fi

if [[ "$TARGET" == "apk" ]]; then
  echo "Building Android APK (override EMAILBOT_URL=http://<YOUR_LAN_IP>:${PORT} for phone LAN access)..."
  flutter build apk --release \
    --dart-define="EMAILBOT_URL=${URL}" \
    --dart-define="EMAILBOT_TOKEN=${TOKEN}"
  echo "APK built at: $ROOT_DIR/flutter_app/build/app/outputs/flutter-apk/app-release.apk"
else
  exec flutter run -d "$TARGET" \
    --dart-define="EMAILBOT_URL=${URL}" \
    --dart-define="EMAILBOT_TOKEN=${TOKEN}"
fi

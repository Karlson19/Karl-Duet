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

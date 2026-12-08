#!/usr/bin/env bash
# Build the tape-transcriber helper into ./dist/TapeTranscriber-<version>.zip.
# Ad-hoc signed unless .env sets a real identity. --install also copies it into
# ~/Library/Application Support/Tape/Transcription for local testing.
set -euo pipefail
cd "$(dirname "$0")"

if [[ -f .env ]]; then
  set -a
  source ./.env
  set +a
fi

SIGN_ID="${CODE_SIGN_IDENTITY:--}"
SIGN_ARGS=( --force --identifier dev.gustaf.tape.transcriber )
[[ "$SIGN_ID" != "-" ]] && SIGN_ARGS+=( --options runtime --timestamp )

MARKETING_VERSION="${MARKETING_VERSION:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)-local}"
PACKAGE=Packages/TapeTranscriber

echo "▸ Building tape-transcriber (Release)…"
swift build --package-path "$PACKAGE" -c release --force-resolved-versions
BIN_DIR="$(swift build --package-path "$PACKAGE" -c release --force-resolved-versions --show-bin-path)"

BUNDLES=( "$BIN_DIR"/*.bundle )
if [[ -e "${BUNDLES[0]}" ]]; then
  echo "⚠️  Resource bundles beside the binary, the helper is not a single file: ${BUNDLES[*]}"
else
  BUNDLES=()
fi

echo "▸ Signing…  identity: ${SIGN_ID}"
STAGE="dist/TapeTranscriber"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$BIN_DIR/tape-transcriber" "$STAGE/"
[[ ${#BUNDLES[@]} -gt 0 ]] && cp -R "${BUNDLES[@]}" "$STAGE/"
codesign "${SIGN_ARGS[@]}" --sign "$SIGN_ID" "$STAGE/tape-transcriber"

ZIP="dist/TapeTranscriber-${MARKETING_VERSION}.zip"
rm -f "$ZIP"
ditto -c -k --norsrc "$STAGE" "$ZIP"

if [[ "${1:-}" == "--install" ]]; then
  INSTALL_DIR="$HOME/Library/Application Support/Tape/Transcription"
  mkdir -p "$INSTALL_DIR"
  cp -R "$STAGE"/. "$INSTALL_DIR/"
  echo "✅ Installed $INSTALL_DIR/tape-transcriber"
fi

echo "✅ Built $ZIP"

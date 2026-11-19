#!/bin/bash
# Submit the current Blue app to internal TestFlight and reuse successful uploads.
source "$(dirname "$0")/env.sh"

case "${1:-}" in
    ""|--status) ;;
    *) printf 'Uso: scripts/install-blue.sh [--status]\n' >&2; exit 2 ;;
esac

blue_source_hash() {
    python3 - <<'PY'
import hashlib
import subprocess
from pathlib import Path

paths = subprocess.check_output([
    "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--",
    "Blue", "Blue.xcodeproj/project.pbxproj", "Blue.xcodeproj/xcshareddata/xcschemes/Blue.xcscheme",
    "scripts/testflight-export-options.plist",
])
fingerprint = hashlib.sha256()
for name in sorted(set(paths.split(b"\0")) - {b""}):
    path = Path(name.decode("utf-8"))
    if path.is_file():
        fingerprint.update(name + b"\0" + hashlib.sha256(path.read_bytes()).digest())
print(fingerprint.hexdigest())
PY
}

BLUE_SOURCE_HASH="$(blue_source_hash)"
BLUE_DELIVERY_DIR=artifacts/testflight-delivery
BLUE_RECEIPT="$BLUE_DELIVERY_DIR/latest-upload"
BLUE_ARCHIVE_REF="$BLUE_DELIVERY_DIR/$BLUE_SOURCE_HASH.archive"
BLUE_TESTFLIGHT_URL=https://appstoreconnect.apple.com/teams/ef001b4d-317d-4412-962f-fac183bc9de4/apps/6835902525/testflight/ios
blue_already_uploaded() {
    [[ -f "$BLUE_RECEIPT" && "$(sed -n '1p' "$BLUE_RECEIPT")" == "$BLUE_SOURCE_HASH" ]] \
        && [[ -n "$(find "$BLUE_RECEIPT" -mtime -89 -print)" ]]
}
blue_print_uploaded() {
    printf 'Apple ya recibió esta versión: %s\nComprueba disponibilidad: %s\n' \
        "$(sed -n '2p' "$BLUE_RECEIPT")" "$BLUE_TESTFLIGHT_URL"
}
if blue_already_uploaded; then
    blue_print_uploaded
    exit 0
fi
if [[ "${1:-}" == --status ]]; then
    printf 'No hay una subida reciente registrada para este código.\n'
    exit 0
fi

mkdir -p "$BLUE_DELIVERY_DIR"
BLUE_DELIVERY_LOCK="$BLUE_DELIVERY_DIR/lock"
if ! mkdir "$BLUE_DELIVERY_LOCK" 2>/dev/null; then
    printf 'Ya hay una entrega abierta. Si terminó, comprueba su registro antes de borrar %s.\n' \
        "$BLUE_DELIVERY_LOCK" >&2
    exit 1
fi
trap 'rmdir "$BLUE_DELIVERY_LOCK"' EXIT
if blue_already_uploaded; then
    blue_print_uploaded
    exit 0
fi

BLUE_UPLOAD_ARCHIVE=""
if [[ -f "$BLUE_ARCHIVE_REF" ]]; then
    BLUE_UPLOAD_ARCHIVE="$(cat "$BLUE_ARCHIVE_REF")"
fi
if [[ ! -d "$BLUE_UPLOAD_ARCHIVE" ]]; then
    BLUE_MAX_BUILD="$(sed -nE "s/^ +CURRENT_PROJECT_VERSION: '([0-9]+)'$/\\1/p" project.yml)"
    [[ "$BLUE_MAX_BUILD" =~ ^[1-9][0-9]*$ ]] || { printf 'Número de build inválido en project.yml.\n' >&2; exit 1; }
    for BLUE_EXISTING_ARCHIVE in artifacts/Blue-*.xcarchive; do
        BLUE_EXISTING_BUILD="$(plutil -extract CFBundleVersion raw \
            "$BLUE_EXISTING_ARCHIVE/Products/Applications/Blue.app/Info.plist" 2>/dev/null || true)"
        if [[ "$BLUE_EXISTING_BUILD" =~ ^[1-9][0-9]*$ ]] && (( BLUE_EXISTING_BUILD > BLUE_MAX_BUILD )); then
            BLUE_MAX_BUILD="$BLUE_EXISTING_BUILD"
        fi
    done
    BLUE_BUILD_NUMBER="$((BLUE_MAX_BUILD + 1))"
    BLUE_UPLOAD_ARCHIVE="artifacts/Blue-$(date +%Y%m%d-%H%M%S)-$BLUE_BUILD_NUMBER.xcarchive"
    printf 'Compilando Blue, build %s…\n' "$BLUE_BUILD_NUMBER"
    BLUE_ARCHIVE_PATH="$BLUE_UPLOAD_ARCHIVE" BLUE_BUILD_NUMBER="$BLUE_BUILD_NUMBER" scripts/archive.sh
fi

if [[ "$(blue_source_hash)" != "$BLUE_SOURCE_HASH" ]]; then
    printf 'El código cambió durante la preparación. Ejecuta de nuevo para subir los cambios actuales.\n' >&2
    exit 1
fi
BLUE_ARCHIVED_APP="$BLUE_UPLOAD_ARCHIVE/Products/Applications/Blue.app"
codesign --verify --strict --deep "$BLUE_ARCHIVED_APP"
BLUE_VERSION="$(plutil -extract CFBundleShortVersionString raw "$BLUE_ARCHIVED_APP/Info.plist")"
BLUE_BUILD_NUMBER="$(plutil -extract CFBundleVersion raw "$BLUE_ARCHIVED_APP/Info.plist")"
printf '%s\n' "$BLUE_UPLOAD_ARCHIVE" > "$BLUE_ARCHIVE_REF"
printf 'Subiendo Blue %s (%s) a TestFlight…\n' "$BLUE_VERSION" "$BLUE_BUILD_NUMBER"
scripts/upload-testflight.sh "$BLUE_UPLOAD_ARCHIVE"
printf '%s\n%s (%s)\n' "$BLUE_SOURCE_HASH" "$BLUE_VERSION" "$BLUE_BUILD_NUMBER" > "$BLUE_RECEIPT.tmp"
mv "$BLUE_RECEIPT.tmp" "$BLUE_RECEIPT"
rm -f "$BLUE_ARCHIVE_REF"
printf 'Comprueba disponibilidad: %s\n' "$BLUE_TESTFLIGHT_URL"

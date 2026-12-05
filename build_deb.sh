#!/bin/bash
# Build a TOS 7 ordinary (developer) single-package deb.
#
# Usage:
#   ./build_deb.sh x86_64
#   ./build_deb.sh aarch64
#   APP_DIR=/path/to/app ./build_deb.sh x86_64
#
# The payload source defaults to ./app. Version comes from app/config.ini.
set -euo pipefail
cd "$(dirname "$0")"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

PLATFORM_ARG="${1:-x86_64}"
case "${PLATFORM_ARG}" in
    x86_64|amd64)
        PLATFORM="x86_64"
        DEB_ARCH="amd64"
        ;;
    aarch64|arm64)
        PLATFORM="aarch64"
        DEB_ARCH="arm64"
        ;;
    *)
        die "unsupported architecture: ${PLATFORM_ARG} (use x86_64 or aarch64)"
        ;;
esac

APP_DIR="${APP_DIR:-$PWD/app}"
DEBIAN_DIR="${DEBIAN_DIR:-$PWD/DEBIAN}"
DIST_DIR="${DIST_DIR:-$PWD/dist}"
BUILD_DIR="$PWD/build/$PLATFORM"
STAGING="$BUILD_DIR/staging"
BINARY_NAME="${BINARY_NAME:-}"

[ -d "$APP_DIR" ] || die "APP_DIR not found: $APP_DIR"
[ -f "$APP_DIR/config.ini" ] || die "missing $APP_DIR/config.ini"
[ -d "$DEBIAN_DIR" ] || die "DEBIAN_DIR not found: $DEBIAN_DIR"

command -v python3 >/dev/null 2>&1 || die "python3 is required"
command -v dpkg-deb >/dev/null 2>&1 || die "dpkg-deb is required"

mapfile -t CFG < <(python3 - "$APP_DIR/config.ini" <<'PY'
import json, sys
c = json.load(open(sys.argv[1], encoding='utf-8'))
keys = ['id', 'version', 'system_id', 'package', 'user', 'group', 'type', 'open_path', 'icon']
for k in keys:
    print(str(c.get(k, '')))
PY
)
APPID="${CFG[0]:-}"
VERSION="${CFG[1]:-}"
SYSTEM_ID="${CFG[2]:-}"
PACKAGE="${CFG[3]:-}"
APP_USER="${CFG[4]:-}"
APP_GROUP="${CFG[5]:-}"
APP_TYPE="${CFG[6]:-}"
OPEN_PATH="${CFG[7]:-}"
ICON="${CFG[8]:-}"

[ -n "${APPID}" ] || die "config.ini: id is empty"
[ -n "${VERSION}" ] || die "config.ini: version is empty"
[ -n "${SYSTEM_ID}" ] || die "config.ini: system_id is empty"
[ -n "${PACKAGE}" ] || die "config.ini: package is empty"
[ -n "${APP_USER}" ] || die "config.ini: user is empty"
[ -n "${ICON}" ] || die "config.ini: icon is empty"

[[ "${APPID}" =~ ^[a-z][a-z0-9-]{0,49}$ ]] || die "config.ini: invalid id '${APPID}'"
case "${APPID}" in
    tos*) die "config.ini: id must not start with the reserved 'tos' prefix" ;;
esac

BINARY_NAME="${BINARY_NAME:-$APPID}"
ARCH_BINARY="$APP_DIR/bin/$PLATFORM/$BINARY_NAME"
GENERIC_BINARY="$APP_DIR/bin/$BINARY_NAME"
if [ -f "$ARCH_BINARY" ]; then
    SELECTED_BINARY="$ARCH_BINARY"
elif [ -f "$GENERIC_BINARY" ]; then
    SELECTED_BINARY="$GENERIC_BINARY"
else
    die "binary not found: $ARCH_BINARY or $GENERIC_BINARY"
fi

IS_WEBUI=0
if [ "${APP_TYPE}" = "iframe" ] || [ "$(echo "${OPEN_PATH}" | tr '[:upper:]' '[:lower:]')" = "true" ]; then
    IS_WEBUI=1
    if [ ! -d "$APP_DIR/webui" ] && [ ! -f "$APP_DIR/webui.bz2" ]; then
        die "WebUI app requires APP_DIR/webui/ or APP_DIR/webui.bz2"
    fi
fi

rm -rf "$BUILD_DIR"
mkdir -p "$STAGING/DEBIAN" "$STAGING/usr/local/$APPID" "$DIST_DIR"

# Copy the payload, excluding frontend/language sources and arch-specific
# binary directories (the selected binary is copied explicitly below).
(
    cd "$APP_DIR"
    tar -cf - \
        --exclude='./webui' --exclude='./lang' \
        --exclude='./bin/x86_64' --exclude='./bin/aarch64' \
        --exclude='./bin/amd64' --exclude='./bin/arm64' \
        --exclude='__pycache__' --exclude='*.pyc' --exclude='*.pyo' .
) | tar -xf - -C "$STAGING/usr/local/$APPID"

DEST="$STAGING/usr/local/$APPID"
# Belt-and-suspenders: never ship Python bytecode caches.
find "$DEST" -type d -name '__pycache__' -prune -exec rm -rf {} + 2>/dev/null || true
find "$DEST" -type f \( -name '*.pyc' -o -name '*.pyo' \) -delete 2>/dev/null || true
mkdir -p "$DEST/bin"
cp -f "$SELECTED_BINARY" "$DEST/bin/$BINARY_NAME"
chmod 755 "$DEST/bin/$BINARY_NAME"

# Build webui.bz2 from the source directory when present; otherwise reuse the
# pre-built archive.
if [ -d "$APP_DIR/webui" ]; then
    rm -f "$DEST/webui.bz2"
    tar -cJf "$DEST/webui.bz2" -C "$APP_DIR/webui" .
elif [ -f "$APP_DIR/webui.bz2" ]; then
    cp -f "$APP_DIR/webui.bz2" "$DEST/webui.bz2"
fi

# Optional: lang.bz2 for /usr/www/lang.
if [ -d "$APP_DIR/lang" ]; then
    rm -f "$DEST/lang.bz2"
    tar -cJf "$DEST/lang.bz2" -C "$APP_DIR/lang" .
fi

# Force the config platform to the architecture being built.
python3 - "$DEST/config.ini" "$PLATFORM" <<'PY'
import json, sys
path, platform = sys.argv[1], sys.argv[2]
with open(path, encoding='utf-8') as f:
    c = json.load(f)
c['platform'] = platform
with open(path, 'w', encoding='utf-8') as f:
    json.dump(c, f, ensure_ascii=False, indent=2)
    f.write('\n')
PY

# Render control and lifecycle scripts.
sed -e "s|@PACKAGE@|${PACKAGE}|g" \
    -e "s|@VERSION@|${VERSION}|g" \
    -e "s|@ARCH@|${DEB_ARCH}|g" \
    "$DEBIAN_DIR/control.tpl" > "$STAGING/DEBIAN/control"

for script in preinst postinst prerm postrm; do
    [ -f "$DEBIAN_DIR/$script" ] || die "missing $DEBIAN_DIR/$script"
    sed -e "s|@APPID@|${APPID}|g" \
        -e "s|@SYSTEM_ID@|${SYSTEM_ID}|g" \
        -e "s|@USER@|${APP_USER}|g" \
        -e "s|@GROUP@|${APP_GROUP}|g" \
        -e "s|@PACKAGE@|${PACKAGE}|g" \
        -e "s|@VERSION@|${VERSION}|g" \
        -e "s|@ARCH@|${DEB_ARCH}|g" \
        "$DEBIAN_DIR/$script" > "$STAGING/DEBIAN/$script"
    chmod 755 "$STAGING/DEBIAN/$script"
done

# Normalize line endings and reject BOMs in text files.
while IFS= read -r -d '' f; do
    case "$f" in
        *.sh|*.py|*.ini|*.lang|*.service|*.conf|*/DEBIAN/preinst|*/DEBIAN/postinst|*/DEBIAN/prerm|*/DEBIAN/postrm)
            sed -i 's/\r$//' "$f"
            if [ "$(head -c 3 "$f" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ]; then
                die "UTF-8 BOM found in $f"
            fi
            ;;
        */bin/*)
            # Extensionless scripts (shebang) must be LF too.
            if head -c 2 "$f" 2>/dev/null | grep -q '#!'; then
                sed -i 's/\r$//' "$f"
            fi
            ;;
    esac
done < <(find "$STAGING" -type f -print0)

# Required metadata and unit must be in the package-visible layout.
[ -f "$DEST/config.ini" ] || die "missing $DEST/config.ini"
[ -f "$DEST/$APPID.lang" ] || die "missing $DEST/$APPID.lang"
[ -f "$DEST/${ICON#/}" ] || die "missing icon: $DEST/${ICON#/}"
[ -f "$DEST/init.d/$SYSTEM_ID.service" ] || die "missing unit: $DEST/init.d/$SYSTEM_ID.service"
if [ "$IS_WEBUI" = "1" ] && [ ! -f "$DEST/webui.bz2" ]; then
    die "WebUI app requires $DEST/webui.bz2"
fi

OUTPUT="$DIST_DIR/${APPID}_${PLATFORM}.deb"
dpkg-deb --build --root-owner-group "$STAGING" "$OUTPUT" >/dev/null

echo ">>> Package complete: $OUTPUT"
if [ -x "$PWD/validate_deb.sh" ] && [ "${SKIP_VALIDATE:-0}" != "1" ]; then
    "$PWD/validate_deb.sh" "$OUTPUT"
fi

#!/bin/bash
# Validate the pgbackweb TOS 7 deb (Docker Compose wrapper).
#
# This package is a deliberate hybrid: a normal developer deb whose service
# starts containers through the App Center-installed DockerEngine. The unit
# therefore runs as root (docker.sock is root:root 0660); the containers
# themselves are non-root. All other TOS deb rules still apply.
set -euo pipefail

DEB="${1:-}"
if [ -z "$DEB" ] || [ ! -f "$DEB" ]; then
    echo "usage: $0 <package.deb>" >&2
    exit 2
fi

ERRORS=0
err() { echo "FAIL: $*" >&2; ERRORS=$((ERRORS + 1)); }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

dpkg-deb -x "$DEB" "$TMP/root" 2>/dev/null || { echo "FAIL: cannot extract $DEB" >&2; exit 1; }
dpkg-deb -e "$DEB" "$TMP/DEBIAN" 2>/dev/null || { echo "FAIL: cannot extract control files" >&2; exit 1; }

CONFIG=$(find "$TMP/root/usr/local" -maxdepth 3 -type f -name config.ini 2>/dev/null | grep -v '/system_app_data/' | head -n1 || true)
if [ -z "$CONFIG" ]; then
    echo "FAIL: missing usr/local/<appid>/config.ini" >&2
    exit 1
fi
APP_DIR=$(dirname "$CONFIG")
APPID=$(basename "$APP_DIR")

PKG=$(dpkg-deb -f "$DEB" Package 2>/dev/null || true)
VER=$(dpkg-deb -f "$DEB" Version 2>/dev/null || true)
ARCH=$(dpkg-deb -f "$DEB" Architecture 2>/dev/null || true)
DEPENDS=$(dpkg-deb -f "$DEB" Depends 2>/dev/null || true)
[ -n "$DEPENDS" ] || err "control: Depends is empty"

APP_DIR="$APP_DIR" APPID="$APPID" PKG="$PKG" VER="$VER" ARCH="$ARCH" python3 - <<'PY' || ERRORS=$((ERRORS + 1))
import configparser, json, os, re, sys

app_dir = os.environ['APP_DIR']
appid = os.environ['APPID']
pkg = os.environ['PKG']
ver = os.environ['VER']
arch = os.environ['ARCH']
errors = []

def err(msg):
    print(f'FAIL: {msg}', file=sys.stderr)
    errors.append(msg)

try:
    cfg = json.load(open(os.path.join(app_dir, 'config.ini'), encoding='utf-8'))
except Exception as exc:
    print(f'FAIL: config.ini is not valid JSON: {exc}', file=sys.stderr)
    sys.exit(1)

required = ['id', 'icon', 'publisher', 'exec', 'version', 'help', 'category',
            'platform', 'application_type', 'user', 'system_id', 'package']
for key in required:
    if not cfg.get(key):
        err(f'config.ini: required field {key!r} is empty')

if cfg.get('id') != appid:
    err(f'config.ini: id {cfg.get("id")!r} != directory name {appid!r}')
if not re.fullmatch(r'[a-z][a-z0-9-]{0,49}', str(cfg.get('id', ''))):
    err('config.ini: id must match ^[a-z][a-z0-9-]{0,49}$')
if str(cfg.get('id', '')).startswith('tos'):
    err("config.ini: id must not start with the reserved 'tos' prefix")
if cfg.get('application_type') != 'deb':
    err('config.ini: application_type must be "deb"')
if cfg.get('recommend') is not False:
    err('config.ini: recommend must be false')
if len(cfg.get('category') or []) > 3:
    err('config.ini: at most 3 categories are allowed')
if cfg.get('user') in ('root', '0', 0):
    err('config.ini: user must not be root')
if not str(cfg.get('group', '')).strip():
    err('config.ini: group is required (otherwise unit Group= fails with 216/GROUP)')
if not re.fullmatch(r'\d+(\.\d+){0,2}([+~][0-9A-Za-z.+~-]*)?', str(cfg.get('version', ''))):
    err('config.ini: version must be 1-3 numeric segments with optional +/~ suffix')
if cfg.get('package') != pkg:
    err(f'config.ini: package {cfg.get("package")!r} != control Package {pkg!r}')
if cfg.get('version') != ver:
    err(f'config.ini: version {cfg.get("version")!r} != control Version {ver!r}')
expected_platform = {'amd64': 'x86_64', 'arm64': 'aarch64'}.get(arch)
if expected_platform is None:
    err(f'control: unsupported Architecture {arch!r}')
elif cfg.get('platform') != expected_platform:
    err(f'config.ini: platform {cfg.get("platform")!r} != architecture {expected_platform!r}')

has_type = 'type' in cfg
has_open = cfg.get('open_path') is True
if has_type and has_open:
    err('config.ini: type and open_path are mutually exclusive')
path = str(cfg.get('path', ''))
if has_open:
    m = re.match(r'^http://\$\{ip\}:(\d+)$', path)
    if not m:
        err(f'config.ini: open_path expects http://${{ip}}:<port>, got {path!r}')
    else:
        port = int(m.group(1))
        if not (8000 <= port <= 19999):
            err(f'config.ini: port {port} outside recommended 8000-19999')
        if port in {22, 80, 443, 445, 3306, 5050, 5432, 6379, 8181, 8443}:
            err(f'config.ini: port {port} is a TOS reserved port')
elif has_type:
    if cfg.get('type') != 'iframe' or path != f'/{appid}/':
        err('config.ini: only iframe/<appid>/ is supported in this template')
else:
    err('config.ini: expected open_path=true for this package')
if 'relation' in cfg and not isinstance(cfg['relation'], list):
    err('config.ini: relation must be a list')
depend = cfg.get('depend')
if depend is not None:
    if not isinstance(depend, list):
        err('config.ini: depend must be a list')
    else:
        for d in depend:
            if not isinstance(d, str) or not d.strip():
                err('config.ini: depend entries must be non-empty strings')
if 'DockerEngine' not in (cfg.get('depend') or []):
    err('config.ini: depend must include DockerEngine')

icon = str(cfg.get('icon', ''))
if icon != f'/images/icons/{appid}.svg':
    err(f'config.ini: icon must be /images/icons/{appid}.svg, got {icon!r}')
icon_path = os.path.join(app_dir, icon.lstrip('/'))
if not os.path.isfile(icon_path):
    err(f'missing icon file: {icon_path}')
elif os.path.getsize(icon_path) > 50 * 1024:
    err(f'icon exceeds 50 KB: {icon_path}')
elif b'<svg' not in open(icon_path, 'rb').read(512):
    err(f'icon is not SVG: {icon_path}')

system_id = str(cfg.get('system_id', ''))
if not re.fullmatch(r'[A-Za-z0-9:_.@-]+', system_id):
    err('config.ini: system_id contains invalid unit-name characters')
unit = os.path.join(app_dir, 'init.d', f'{system_id}.service')
if not os.path.isfile(unit):
    err(f'missing unit: init.d/{system_id}.service')
else:
    text = open(unit, encoding='utf-8').read()
    if 'ExecStart=' not in text or f'/bin/{appid} run' not in text:
        err(f'unit: ExecStart must run bin/{appid} run')
    if re.search(r'^Restart=', text, re.M):
        err('unit: Restart= must be omitted (platform manages lifecycle)')
    if re.search(r'^PrivateTmp=(true|yes|1)$', text, re.M | re.I):
        err('unit: PrivateTmp=true is not allowed with /var/api')
    if re.search(r'^Requires=', text, re.M):
        err('unit: Requires= must not be used (hard dep may be absent on TOS)')
    m_user = re.search(r'^User=(.+)$', text, re.M)
    if m_user:
        user = m_user.group(1).strip()
        if user == 'root':
            if 'TOS-DEB-DOCKER-WRAPPER' not in text:
                err('unit: User=root only allowed with the TOS-DEB-DOCKER-WRAPPER marker')
        elif user != str(cfg.get('user', '')):
            err(f'unit User={user} != config.ini user={cfg.get("user")!r}')
    m_group = re.search(r'^Group=(.+)$', text, re.M)
    if m_group and m_group.group(1).strip() != str(cfg.get('group', '')).strip():
        err(f'unit Group={m_group.group(1).strip()} != config.ini group={cfg.get("group")!r}')

compose = os.path.join(app_dir, 'docker-compose.yml')
if not os.path.isfile(compose):
    err('missing docker-compose.yml')
else:
    raw = open(compose, encoding='utf-8').read()
    if '\r\n' in raw:
        err('docker-compose.yml: CRLF is not allowed')
    if re.search(r':latest\b', raw):
        err('docker-compose.yml: :latest tag is prohibited')
    if 'privileged: true' in raw or 'network_mode: host' in raw:
        err('docker-compose.yml: privileged/host network is prohibited')
    if 'build:' in raw:
        err('docker-compose.yml: images must be prebuilt')
    try:
        import yaml
        doc = yaml.safe_load(raw)
        services = doc.get('services') or {}
        if not services:
            err('docker-compose.yml: no services')
        for name, svc in services.items():
            if not svc.get('image') or ':' not in str(svc.get('image')):
                err(f'compose: {name} needs a fixed image tag')
            if not svc.get('user') or str(svc.get('user')) == 'root':
                err(f'compose: {name} must run as a non-root user')
            if 'healthcheck' not in svc:
                err(f'compose: {name} needs a healthcheck')
            for vol in svc.get('volumes') or []:
                if isinstance(vol, str) and vol.startswith('/Volume'):
                    err(f'compose: {name} must use relative bind mounts, got {vol}')
    except ImportError:
        pass
    except Exception as exc:
        err(f'docker-compose.yml: parse error: {exc}')

lang_path = os.path.join(app_dir, f'{appid}.lang')
if not os.path.isfile(lang_path):
    err(f'missing language file: {appid}.lang')
else:
    raw = open(lang_path, 'rb').read()
    if raw.startswith(b'\xef\xbb\xbf'):
        err('app.lang: UTF-8 BOM is not allowed')
    if b'\r\n' in raw:
        err('app.lang: CRLF is not allowed')
    cp = configparser.ConfigParser(interpolation=None, strict=False)
    cp.read_string(raw.decode('utf-8'))
    expected = ['zh-cn', 'zh-hk', 'en-us', 'ko-kr', 'ja-jp', 'de-de', 'fr-fr',
                'it-it', 'es-es', 'hu-hu', 'pl-pl', 'tr-tr', 'ru-ru', 'pt-pt',
                'cs-cz', 'da-dk', 'nl-nl', 'nb-no', 'sv-se', 'el-gr', 'ro-ro',
                'th-th', 'vi-vn', 'id-id', 'ar-sa', 'he-il']
    missing = [s for s in expected if s not in cp.sections()]
    if missing:
        err(f'app.lang: missing sections: {missing}')
    for section in cp.sections():
        for key in ('name', 'auth', 'descript'):
            value = (cp.get(section, key, fallback='') or '').strip().strip('"').strip()
            if not value:
                err(f'app.lang: [{section}] {key} is empty')

sys.exit(1 if errors else 0)
PY

# --- package content checks ---
CONTENT=$(dpkg-deb -c "$DEB")
for path in \
    "usr/local/$APPID/config.ini" \
    "usr/local/$APPID/$APPID.lang" \
    "usr/local/$APPID/init.d/$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("system_id",""))' "$CONFIG").service" \
    "usr/local/$APPID/docker-compose.yml" \
    "usr/local/$APPID/bin/$APPID"; do
    if ! echo "$CONTENT" | grep -q "\./$path$"; then
        err "missing package path: $path"
    fi
done
if echo "$CONTENT" | grep -Eq ' \./usr/local/system_app_data/| \./usr/www/| \./etc/| \./lib/systemd/system/'; then
    err 'package must not contain system-app paths (system_app_data, /usr/www, /etc, /lib/systemd/system)'
fi
if [ -d "$APP_DIR/webui" ]; then
    err 'package must not contain a raw webui/ directory (ship webui.bz2 instead)'
fi

# Maintainer scripts: 755, bash -n, no CRLF.
for script in preinst postinst prerm postrm; do
    file="$TMP/DEBIAN/$script"
    if [ ! -f "$file" ]; then
        err "missing DEBIAN/$script"
        continue
    fi
    mode=$(stat -c '%a' "$file")
    [ "$mode" = "755" ] || err "DEBIAN/$script mode is $mode, expected 755"
    bash -n "$file" 2>/dev/null || err "DEBIAN/$script has a syntax error"
    grep -q $'\r' "$file" && err "DEBIAN/$script contains CRLF"
done

# webui.bz2 must contain index.html.
if [ ! -f "$APP_DIR/webui.bz2" ]; then
    err "missing webui.bz2"
elif ! tar -tf "$APP_DIR/webui.bz2" 2>/dev/null | grep -qE '(^|/)index\.html$'; then
    err "webui.bz2 does not contain index.html"
fi

# Text hygiene and no Python bytecode caches.
while IFS= read -r -d '' f; do
    case "$f" in
        *.sh|*.py|*.ini|*.lang|*.service|*.conf|*.yml|*.yaml)
            [ "$(head -c 3 "$f" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ] && err "UTF-8 BOM found in $f"
            grep -q $'\r' "$f" && err "CRLF found in $f"
            ;;
        */bin/*)
            if head -c 2 "$f" 2>/dev/null | grep -q '#!'; then
                grep -q $'\r' "$f" && err "CRLF found in script $f"
            fi
            ;;
    esac
done < <(find "$APP_DIR" -type f -print0)
if find "$APP_DIR" \( -name '__pycache__' -o -name '*.pyc' -o -name '*.pyo' \) -print -quit 2>/dev/null | grep -q .; then
    err 'package contains Python bytecode cache (__pycache__ / *.pyc / *.pyo)'
fi

if [ -n "${SELFTEST_TOOL:-}" ]; then
    if [ ! -x "$SELFTEST_TOOL" ]; then
        err "SELFTEST_TOOL is not executable: $SELFTEST_TOOL"
    elif ! "$SELFTEST_TOOL" -c "$DEB" >/tmp/selftest-$(basename "$DEB").log 2>&1; then
        err "TOSAppSelfTestingTool -c failed (see /tmp/selftest-$(basename "$DEB").log)"
    fi
fi

if [ "$ERRORS" -eq 0 ]; then
    echo "PASS: $DEB"
    exit 0
fi
echo "FAIL: $DEB ($ERRORS blocking check(s) failed)" >&2
exit 1

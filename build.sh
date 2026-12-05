#!/bin/bash
# Build and validate the x86_64 TOS 7 deb for pgbackweb.
set -euo pipefail
cd "$(dirname "$0")"

./build_deb.sh x86_64
sha256sum dist/pgbackweb_x86_64.deb

# PG Back Web for TOS 7 · x86_64 / aarch64 deb

TOS 7 deb packaging for PG Back Web 0.5.2 (package version `0.5.2+3`).
The package runs the upstream `eduardolat/pgbackweb:0.5.2` and `postgres:18`
images through the DockerEngine installed from App Center.

## Requirements

- TOS 7.1, x86_64 (`amd64`) or aarch64 (`arm64`)
- DockerEngine installed and enabled in App Center (the wrapper looks for
  `/Volume*/@apps/DockerEngine/dockerd/bin/docker`, then `docker` in `PATH`)
- Port `8085` free
- ~5 GB free on the app volume for the two images
- The Docker daemon must be able to pull the images, or pre-pull them (see
  "Image pre-pull")

## Build

```bash
./build.sh                 # x86_64
# -> dist/pgbackweb_x86_64.deb

./build_deb.sh aarch64     # aarch64
# -> dist/pgbackweb_aarch64.deb
```

Static validation is part of the build (`validate_deb.sh`). It checks the
package layout, `config.ini`, 26-locale lang, SVG icon, unit rules, Compose
rules, maintainer scripts, LF/BOM, and the webui archive.

## Install (App Center)

Use App Center manual install; do not use `dpkg -i` for acceptance. On a
headless NAS, the local `Application.sock` API can drive the same flow:

```bash
# on the NAS, as a TOS admin (link)
APPCENTER_USER=link /tmp/appcenter-install.sh /tmp/pgbackweb_x86_64.deb pgbackweb /Volume1
```

Expected after install:

```bash
ls -ld /usr/local/pgbackweb            # -> /Volume1/@apps/pgbackweb
readlink -f /usr/local/pgbackweb
systemctl is-active pgbackweb
systemctl is-enabled pgbackweb         # 7.1 steady state: disabled
ls -l /etc/app.d/pgbackweb             # 7.1 marker
curl -sI http://127.0.0.1:8085/ | head -1
```

Open `http://<NAS-IP>:8085` and create the first user immediately. PG Back Web
is single-user; do not leave the port exposed before the first user exists.

## Image pre-pull (when Docker Hub is blocked)

If the NAS cannot reach Docker Hub, pull through a reachable mirror, then
re-tag the official names used by the compose file:

```bash
DOCKER=/Volume1/@apps/DockerEngine/dockerd/bin/docker
$DOCKER pull docker.1panel.live/eduardolat/pgbackweb:0.5.2
$DOCKER tag  docker.1panel.live/eduardolat/pgbackweb:0.5.2 eduardolat/pgbackweb:0.5.2
$DOCKER pull docker.1panel.live/library/postgres:18
$DOCKER tag  docker.1panel.live/library/postgres:18 postgres:18
```

The compose file keeps the official image names; no registry prefix is baked
into the package.

## Lifecycle

- **Start/stop**: App Center only (`/app/start/pgbackweb`, `/app/stop/pgbackweb`
  or the Web UI). Do not `systemctl enable`.
- **Upgrade**: rebuild with a higher `version` in `app/config.ini`, then install
  the new deb through App Center. Containers are recreated; bind-mounted data is
  preserved.
- **Uninstall**:
  - `clean=false`: package removed, `@apps/pgbackweb` data kept.
  - `clean=true`: App Center removes the whole `@apps/pgbackweb` tree,
    **including `backups/` and `pgdata/`**. Back up first.
- The package never deletes `data/`, `backups/`, or `pgdata/` itself.

## Data layout

```text
/Volume1/@apps/pgbackweb/
├── data/       # encryption_key and app data (/data in the container)
├── backups/    # local backup destination (/backups)
└── pgdata/     # postgres:18 metadata cluster (parent mount)
```

## Validation

- x86_64: installed, started, stopped, upgraded, uninstalled with
  `clean=false`, and reinstalled on TOS `7.1.0498-beta` with App Center
  `1.1.0012`. The health endpoint returned `{"server_healthy":true}`; data was
  retained across upgrade and reinstall.
- The systemd unit keeps a supervisor process (`Type=simple`) so App Center's
  start check sees a live main process; cold start after install was validated.
- aarch64: built and statically validated; no ARM hardware install was
  performed.

## Notes

- The systemd unit runs as root because `/var/run/docker.sock` is
  `root:root 0660` on TOS and there is no `docker` group. The application
  containers run as non-root (`1000:1000` and `999:999`).
- The package does not bundle images. Air-gapped installs need the pre-pull
  step above.
- Upstream license: **AGPL-3.0**. Keep `LICENSE` and publish any packaging
  changes.

## License

AGPL-3.0. Upstream: <https://github.com/eduardolat/pgbackweb>.

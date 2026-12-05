Package: @PACKAGE@
Version: @VERSION@
Architecture: @ARCH@
Section: utils
Priority: optional
Maintainer: untank <untank@users.noreply.github.com>
Depends: libc6 (>= 2.34), systemd
Description: PG Back Web for TOS 7 (Docker Compose wrapper)
 PostgreSQL backup and restore with a web UI, packaged for TOS 7.
 This package runs the upstream PG Back Web 0.5.2 and postgres:18
 containers through the App Center-installed DockerEngine.
 .
 Requires DockerEngine (install/enable it in App Center). The systemd
 service runs as root only to access /var/run/docker.sock; the
 application containers run as non-root (1000:1000 and 999:999).

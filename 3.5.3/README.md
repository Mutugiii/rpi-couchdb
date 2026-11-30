### [treehouses/couchdb:3.5.3](https://hub.docker.com/r/treehouses/couchdb/tags)

One tag for every Raspberry Pi and for servers:

| Platform | Image |
| --- | --- |
| `linux/arm/v7` (Pi 2/3/4 on a 32-bit OS) | Built here, `treehouses/couchdb:3.5.3-arm32v7` |
| `linux/arm64` (Pi 3/4/5 on a 64-bit OS) | Apache's official `couchdb:3.5.3` |
| `linux/amd64` | Apache's official `couchdb:3.5.3` |

Apache doesn't publish 32-bit ARM. This image builds the signed release from source and otherwise follows [apache/couchdb-docker](https://github.com/apache/couchdb-docker/tree/a61e7b8f4bbe5f0aa4bf1e2a53514989792b463c/3.5.3): `docker-entrypoint.sh`, `vm.args` and `10-docker-default.ini` are Apache's, unchanged. So every platform behaves the same, and the [official image's documentation](https://hub.docker.com/_/couchdb) applies.

The one 32-bit difference: `default.d/20-no-cfile.ini` sets `use_cfile = false`. 3.5.3's `couch_cfile` NIF builds on 32-bit without an init function, and CouchDB doesn't start while cfile is on. The fallback it switches to is the regular file API, which 2.3.1 used.

A Raspberry Pi 5 can't run this image: its kernel uses 16K pages, and Debian's 32-bit userland doesn't run on that. Pi 5s use the arm64 image.

## Environment variables

- `COUCHDB_USER`, `COUCHDB_PASSWORD`: the admin, written to `local.d/docker.ini` only if that admin isn't there yet. CouchDB 3 refuses to start without an admin.
- `COUCHDB_SECRET`: the cookie auth secret, written the same way.
- `COUCHDB_ERLANG_COOKIE`, `NODENAME`: clustering only.

## Volumes

- `/opt/couchdb/data`: databases.
- `/opt/couchdb/etc/local.d`: runtime configuration. Changes made through `/_node/_local/_config` are saved to `docker.ini` here, so mount it to keep them across container recreation.

CouchDB logs to stderr.

## Moving from 2.3.1

Stop the 2.3.1 container, delete `.shards` in the data volume, and start this one on the same data and `local.d` volumes, with `COUCHDB_USER` and `COUCHDB_PASSWORD` set. Existing databases, their security objects, admins and runtime settings carry over. Treat it as one-way and keep a backup: 2.3.1 is not promised to open files that 3.5 has written.

`.shards` holds only view indexes, which rebuild on first query (19 s for 720 MB of Planet data on a Pi 5). Deleting it matters on a box that ever ran a CouchDB 3 image: 3.5 reuses that image's old index files and trusts their sequence numbers, so views silently miss documents written since. On one test box, 19 of 40 views came up short, by 1.5% to 36%, until `.shards` was deleted.

Two things change on the host:

- **Logs.** 2.3.1 wrote `/opt/couchdb/var/log/couch.log`; this image logs to stderr. Cap Docker's logs (`logging: max-size` in compose), or they grow without limit.
- **32-bit hosts need a recent seccomp.** Debian trixie's armhf userland uses 64-bit `time_t`, so CouchDB makes the newer `*_time64` system calls. Docker's seccomp filter on an old host (libseccomp below 2.4.2; Raspbian Buster ships 2.3.3) can reject them, and CouchDB then fails to start. Check `dpkg -l libseccomp2` and `docker version` on a 32-bit box before moving it.

## Updating to a newer 3.5.x

Copy the new version's `Dockerfile` changes, `docker-entrypoint.sh`, `vm.args` and `10-docker-default.ini` from apache/couchdb-docker, bump `COUCHDB_VERSION`, record the commit above, and check the release's signing key is in `GPG_KEYS`.

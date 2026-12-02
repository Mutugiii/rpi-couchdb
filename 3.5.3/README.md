### [treehouses/couchdb:3.5.3](https://hub.docker.com/r/treehouses/couchdb/tags)

One tag for every Raspberry Pi and for servers:

| Platform | Image |
| --- | --- |
| `linux/arm/v7` (Pi 2/3/4 on a 32-bit OS) | Built here |
| `linux/arm64` (Pi 3/4/5 on a 64-bit OS) | Apache's official `couchdb:3.5.3` |
| `linux/amd64` | Apache's official `couchdb:3.5.3` |

Apache doesn't publish 32-bit ARM. This image builds the signed release from source and otherwise follows [apache/couchdb-docker](https://github.com/apache/couchdb-docker/tree/a61e7b8f4bbe5f0aa4bf1e2a53514989792b463c/3.5.3): `docker-entrypoint.sh`, `vm.args` and `10-docker-default.ini` are Apache's, unchanged. So every platform behaves the same, and the [official image's documentation](https://hub.docker.com/_/couchdb) applies.

The one 32-bit difference: `default.d/20-no-cfile.ini` sets `use_cfile = false`. 3.5.3's `couch_cfile` NIF builds on 32-bit without an init function, and CouchDB doesn't start while cfile is on. The fallback it switches to is the regular file API, which 2.3.1 used.

A Raspberry Pi 5 can't run this image: its kernel uses 16K pages, and Debian's 32-bit userland doesn't run on that. Pi 5s use the arm64 image.

## Environment variables

- `COUCHDB_USER`, `COUCHDB_PASSWORD`: the admin, written to `local.d/docker.ini` only if that admin isn't there yet. CouchDB 3 refuses to start without an admin.
- `COUCHDB_SECRET`: the cookie auth secret, written the same way.
- `COUCHDB_ERLANG_COOKIE`, `NODENAME`: clustering only. A moved install keeps its old `NODENAME` (Planet boxes don't set one), because each database records the node that holds it.

## Volumes

- `/opt/couchdb/data`: databases.
- `/opt/couchdb/etc/local.d`: runtime configuration. CouchDB saves changes made through `/_node/_local/_config` to the last file here by name, `docker.ini` unless another file sorts after it, so mount the whole directory to keep them across container recreation. Mount settings of your own into `default.d` instead, so they never become the file CouchDB writes to. Mount single files, not the directory, which holds the image's own settings, and have them owned by uid 5984: Apache's entrypoint exits without a message when it can't `chown` a read-only file.

CouchDB logs to stderr.

## Moving from 2.3.1

Stop the 2.3.1 container, delete `.shards` in the data volume, and start this one on the same data and `local.d` volumes. Set `COUCHDB_USER` and `COUCHDB_PASSWORD` only if the box has no admin yet (2.3.1 in admin party). Apache's entrypoint finds an existing `COUCHDB_USER` only when it's the first admin in `docker.ini`; otherwise it appends a second `[admins]` block holding the password in plain text, which also overrides later changes to that password. Existing databases, their security objects, admins and runtime settings carry over. Treat it as one-way and keep a backup: 2.3.1 is not promised to open files that 3.5 has written.

`.shards` holds only view indexes, which rebuild on first query (19 s for 720 MB of Planet data on a Pi 5). Deleting it matters on a box that ever ran a CouchDB 3 image: 3.5 reuses that image's old index files and trusts their sequence numbers, so views silently miss documents written since. On one test box, 19 of 40 views came up short, by 1.5% to 36%, until `.shards` was deleted.

Three things change on the host:

- **Logs.** 2.3.1 wrote `/opt/couchdb/var/log/couch.log`; this image logs to stderr. Cap Docker's logs (in compose, `logging:` → `options:` → `max-size: 10m`), or they grow without limit.
- **Data permissions.** Like Apache's image, the entrypoint sets data directories to 0755 and files to 0644 on every start (2.3.1 used 0770), so any account on the host that can reach the data directory can read the databases. Keep the directory above it closed to other users (`chmod 700`); containers are unaffected, since Docker resolves the mount as root.
- **32-bit hosts need a recent seccomp.** Debian trixie's armhf userland uses 64-bit `time_t`, so CouchDB makes the newer `*_time64` system calls. Docker's seccomp filter on an old host (libseccomp below 2.4.2; Raspbian Buster ships 2.3.3) can reject them, and CouchDB then fails to start. Check `dpkg -l libseccomp2` and `docker version` on a 32-bit box before moving it.

## Updating to a newer 3.5.x

Copy the new version's `Dockerfile` changes, `docker-entrypoint.sh`, `vm.args` and `10-docker-default.ini` from apache/couchdb-docker into a new version directory. Bump `COUCHDB_VERSION`, set `COUCHDB_SHA256` from the release's `.sha256` file, record the commit above, and check the release's signing key is in `GPG_KEYS`.

Before tagging, move a real box's data with the new image. Build it for `linux/arm/v7` (`docker buildx build --platform linux/arm/v7 -t couchdb-test --load <version>`), copy it to a 32-bit Pi running Planet (`docker save couchdb-test | ssh <pi> docker load`), and run `sudo ./test.sh real couchdb-test` there (it needs `curl` and `jq`). It moves a copy of `/srv/planet` from 2.3.1, compares every database, setting and view, and deletes the copy.

Pushing a `v<version>` tag then runs the workflow. It builds the arm/v7 image, runs `test.sh`'s `fresh`, `persist`, `upgrade` and `setup` tests on it under QEMU, and publishes the multi-arch tag only if they pass. To see the Debian packages a release was built from: `docker buildx imagetools inspect treehouses/couchdb:<version> --format '{{ json (index .SBOM "linux/arm/v7") }}'`.

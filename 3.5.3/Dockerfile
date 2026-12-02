# The Dockerfile is Licensed under GNU AFFERO GENERAL PUBLIC LICENSE Version 3

# CouchDB for 32-bit ARM, which Apache doesn't publish. Only the build stage
# differs from apache/couchdb-docker 3.5.3 (commit a61e7b8f, Apache License 2.0): it compiles the
# signed release where Apache installs its .deb. The runtime stage,
# docker-entrypoint.sh, vm.args and 10-docker-default.ini follow Apache's (bar
# switching off cfile on 32-bit), so this image behaves like the official amd64
# and arm64 images published beside it.

FROM debian:trixie-slim AS build

ENV COUCHDB_VERSION=3.5.3
# From Apache's apache-couchdb-3.5.3.tar.gz.sha256. The signature proves who
# released the tarball; the hash pins which release it is.
ENV COUCHDB_SHA256=ae0bb374cc89900d6cb1dfb8d8e80c799186dcf2d143ca886296c230af420896
# CouchDB release managers' keys. KEYS only supplies key material: a release
# signed by any other key, or by an expired or revoked one, fails the build.
ENV GPG_KEYS="0BD7A98499C4AB41C910EE65FC04DFBC9657A78E D2B17F9DA23C0A10991AF2E3D9EE01E47852AEE4"

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        erlang-dev \
        erlang-nox \
        erlang-reltool \
        gnupg \
        libicu-dev \
        libmozjs-128-dev \
        pkg-config \
    ; \
    rm -rf /var/lib/apt/lists/*

WORKDIR /usr/src/couchdb

RUN set -eux; \
    dist="https://archive.apache.org/dist/couchdb"; \
    curl -fsSL -o /tmp/KEYS "$dist/KEYS"; \
    curl -fsSL -o /tmp/couchdb.tar.gz "$dist/source/$COUCHDB_VERSION/apache-couchdb-$COUCHDB_VERSION.tar.gz"; \
    echo "$COUCHDB_SHA256  /tmp/couchdb.tar.gz" | sha256sum -c -; \
    curl -fsSL -o /tmp/couchdb.tar.gz.asc "$dist/source/$COUCHDB_VERSION/apache-couchdb-$COUCHDB_VERSION.tar.gz.asc"; \
    export GNUPGHOME="$(mktemp -d)"; \
    gpg --batch --import /tmp/KEYS; \
    signer="$(gpg --batch --status-fd 1 --verify /tmp/couchdb.tar.gz.asc /tmp/couchdb.tar.gz | awk '$2 == "GOODSIG" { good = 1 } $2 == "VALIDSIG" { fpr = $NF } END { if (good) print fpr }')"; \
    case " $GPG_KEYS " in *" ${signer:-none} "*) ;; *) echo "unexpected signer: ${signer:-none}" >&2; exit 1 ;; esac; \
    tar -xzf /tmp/couchdb.tar.gz --strip-components=1; \
    ./configure --disable-docs; \
    make release

FROM debian:trixie-slim
LABEL maintainer="mutugiii@ole.org,dogi@ole.org"

# Add CouchDB user account to make sure the IDs are assigned consistently
RUN groupadd -g 5984 -r couchdb && useradd -u 5984 -d /opt/couchdb -g couchdb couchdb

# The libraries the release links against, plus curl and procps, which Apache's
# .deb pulls in, so health checks written for the official image work here too.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        libicu76 \
        libmozjs-128-0 \
        procps \
        tini \
    ; \
    rm -rf /var/lib/apt/lists/*; \
    tini --version

COPY --from=build --chown=couchdb:couchdb /usr/src/couchdb/rel/couchdb /opt/couchdb

# On 32-bit builds the couch_cfile NIF has no init function, so CouchDB doesn't
# start unless cfile is switched off. default.d, unlike local.d, isn't a mount.
RUN case "$(dpkg --print-architecture)" in \
        armhf|armel|i386) printf '[couchdb]\nuse_cfile = false\n' > /opt/couchdb/etc/default.d/20-no-cfile.ini ;; \
    esac

# The layout and permissions Apache's Dockerfile sets up after its apt install
RUN set -eux; \
    mkdir -p /opt/couchdb/data /opt/couchdb/var/log; \
    find /opt/couchdb \! \( -user couchdb -group couchdb \) -exec chown -f couchdb:couchdb '{}' +; \
    chmod 777 /opt/couchdb/data /opt/couchdb/var/log; \
    find /opt/couchdb/etc -type d ! -perm 0755 -exec chmod -f 0755 '{}' +; \
    find /opt/couchdb/etc -type f ! -perm 0644 -exec chmod -f 0644 '{}' +; \
    chmod -f 0777 /opt/couchdb/etc/local.d

COPY --chown=couchdb:couchdb 10-docker-default.ini /opt/couchdb/etc/default.d/
COPY --chown=couchdb:couchdb vm.args /opt/couchdb/etc/

COPY docker-entrypoint.sh /usr/local/bin
RUN ln -s usr/local/bin/docker-entrypoint.sh /docker-entrypoint.sh # backwards compat
ENTRYPOINT ["tini", "--", "/docker-entrypoint.sh"]

VOLUME /opt/couchdb/data

# 5984: Main CouchDB endpoint
# 4369: Erlang portmap daemon (epmd)
# 9100: CouchDB cluster communication port
EXPOSE 5984 4369 9100
CMD ["/opt/couchdb/bin/couchdb"]

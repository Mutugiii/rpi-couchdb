#!/bin/bash
# Tests a CouchDB image before it's released: ./test.sh <fresh|persist|upgrade|setup|real> <image>
#
# VERSION         the CouchDB version the image must report (fresh)
# PLATFORM        the platform to run the image as, e.g. linux/arm/v7 under QEMU
# PLANET_SCRIPTS  a spare checkout of Planet's scripts/ (upgrade, setup); Planet's setup rewrites files there
#
# The release workflow runs fresh, persist, upgrade and setup. real runs as root on a Planet box:
# it moves a copy of /srv/planet from 2.3.1 to the image, compares everything, and deletes the copy.
set -u
MODE=$1
IMG=$2
OLD=treehouses/couchdb:2.3.1
NAME=couchdb-test
PORT=15984
URL=http://127.0.0.1:$PORT
BOOT=admin:boot-pass
MGR=manager:mgr-pass
ROOT=$(mktemp -d)
PASS=0
FAIL=0
PLATFORM_ARGS=()
[ -n "${PLATFORM:-}" ] && PLATFORM_ARGS=(--platform "$PLATFORM")

cleanup() {
  docker rm -f $NAME >/dev/null 2>&1
  # CouchDB's uid owns the data, so a container deletes it
  docker run --rm "${PLATFORM_ARGS[@]}" --entrypoint rm -v "$ROOT":/r "$IMG" -rf /r/conf /r/data /r/log
  rm -rf "$ROOT"
}
trap cleanup EXIT
mkdir -p "$ROOT"/{conf,data,log}

check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; PASS=$((PASS+1)); else echo "FAIL $1: expected [$2] got [$3]"; FAIL=$((FAIL+1)); fi
}
admin_up() { # auth; CouchDB hashes the bootstrap admin after /_up already answers
  [ "$(curl -s -u "$1" $URL/_session | jq -c .userCtx.roles 2>/dev/null)" = '["_admin"]' ]
}
wait_for() { # command...; five minutes, for QEMU
  for _ in $(seq 1 300); do "$@" && return 0; sleep 1; done
  echo "timed out waiting for: $*"; docker logs --tail 40 $NAME; exit 1
}
start() { # image, [bootstrap admin: yes/no]
  local args=(-v "$ROOT/conf":/opt/couchdb/etc/local.d -v "$ROOT/data":/opt/couchdb/data -v "$ROOT/log":/opt/couchdb/var/log)
  [ "${2:-yes}" = yes ] && args+=(-e COUCHDB_USER=admin -e COUCHDB_PASSWORD=boot-pass)
  [ "$1" = "$IMG" ] && args+=("${PLATFORM_ARGS[@]}")
  docker run -d --name $NAME -p 127.0.0.1:$PORT:5984 "${args[@]}" "$1" >/dev/null
  if [ "${2:-yes}" = yes ]; then wait_for admin_up $BOOT; else wait_for curl -sf -o /dev/null $URL/; fi
}
stop() { docker logs $NAME > "$ROOT/couch.log" 2>&1; docker rm -f $NAME >/dev/null; }
cfg() { curl -s -u "$1" "$URL/_node/_local/_config/$2"; }
put() { # path, body, [curl args]: stops the test unless CouchDB accepts the write
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' -X PUT "$URL/$1" -H 'Content-Type: application/json' -d "$2" "${@:3}")
  case $code in 200|201|202) ;; *) echo "PUT $1 returned $code"; exit 1 ;; esac
}
setcfg() { put "_node/_local/_config/$2" "$3" -u "$1"; }
userdbs() { # count: couch_peruser has made this many user databases
  [ "$(curl -s -u $MGR $URL/_all_dbs | jq '[.[] | select(startswith("userdb-"))] | length')" = "$1" ]
}
planet_setup() { # [admin args]
  (cd "${PLANET_SCRIPTS:?set PLANET_SCRIPTS to a spare checkout of Planet scripts/}" && bash couchdb-setup.sh "$@" -p $PORT -h 127.0.0.1)
}
views() { # auth, database filter: one line per view
  for db in $(curl -s -u "$1" $URL/_all_dbs | jq -r '.[]' | grep -v "$2"); do
    curl -s -u "$1" "$URL/$db/_design_docs?include_docs=true" | jq -r --arg db "$db" '.rows[] | .doc as $d | ($d.views // {}) | to_entries[] | "\($db) \($d._id) \(.key) \(if .value.reduce then "r" else "m" end)"'
  done | while read -r db ddoc view kind; do
    q="limit=0"; [ "$kind" = r ] && q="reduce=false&limit=0"
    echo "view $db/$ddoc/$view $(curl -s -m 3600 -u "$1" "$URL/$db/$ddoc/_view/$view?$q" | jq -c '.total_rows // .error')"
  done
}
snapshot() { # auth: state to compare before and after a move
  echo "dbs $(curl -s -u "$1" $URL/_all_dbs | jq -c 'length')"
  for db in news resources tablet_users _users courses; do echo "sec $db $(curl -s -u "$1" $URL/$db/_security | jq -cS .)"; done
  echo "pin $(cfg "$1" satellite/pin)"
  echo "peruser $(cfg "$1" couch_peruser/enable)"
  echo "admins $(cfg "$1" admins | jq -c 'keys')"
  views "$1" '^_'
}
seed() { # auth: a learner, a satellite-readable tablet_users doc, a voice and a resource
  put _users/org.couchdb.user:learner1 '{"name":"learner1","password":"learner-pass","roles":["learner"],"type":"user"}' -u "$1"
  put news/voice1 '{"message":"hi","viewIn":[{"_id":"x","section":"community"}],"time":1}' -u "$1"
  put resources/res1 '{"title":"r","isDownloadable":true}' -u "$1"
  put tablet_users/learner1 '{"name":"learner1"}' -u "$1"
}
access() { # what non-admins can reach
  echo "learner reads news: $(curl -s -o /dev/null -w '%{http_code}' -u learner1:learner-pass $URL/news/voice1)"
  echo "learner session: $(curl -s -u learner1:learner-pass $URL/_session | jq -c '.userCtx.roles')"
  echo "satellite reads tablet_users: $(curl -s -o /dev/null -w '%{http_code}' -u satellite:sat-pin $URL/tablet_users/learner1)"
  echo "manager session: $(curl -s -u $MGR $URL/_session | jq -c '.userCtx.roles')"
}
snapreal() { # auth: every database's counts and security, Planet's config, every view
  local db
  for db in $(curl -s -u "$1" $URL/_all_dbs | jq -r '.[]'); do
    db=$(jq -rn --arg d "$db" '$d|@uri')
    echo "db $db $(curl -s -u "$1" "$URL/$db" | jq -c '[.doc_count, .doc_del_count]') $(curl -s -u "$1" "$URL/$db/_security" | jq -cS .)"
  done
  echo "admins $(cfg "$1" admins | jq -c 'keys')"
  for k in satellite couch_peruser couch_httpd_auth/users_db_public couch_httpd_auth/public_fields chttpd_auth/users_db_public; do
    echo "cfg $k $(cfg "$1" $k | jq -cS .)"
  done
  views "$1" '^_\|^userdb-'
}
compare() { # before, after
  check "state identical after the move" "" "$(diff "$1" "$2")"
}

case "$MODE" in
fresh)
  start "$IMG"
  check "version" "${VERSION:?set VERSION to the version the image must report}" "$(curl -s $URL/ | jq -r .version)"
  check "admin session" '["_admin"]' "$(curl -s -u $BOOT $URL/_session | jq -c .userCtx.roles)"
  check "node name" '["nonode@nohost"]' "$(curl -s -u $BOOT $URL/_membership | jq -c .all_nodes)"
  check "no plaintext password in local.d" "0" "$(grep -rc 'boot-pass' "$ROOT/conf" | awk -F: '{s+=$2} END {print s+0}')"
  check "logs to stderr, not a file" "0" "$(ls "$ROOT/log" | wc -l)"
  stop ;;
persist)
  start "$IMG"
  # as on any Planet box; without _users, couch_peruser switches itself off at start
  put _users '' -u $BOOT
  setcfg $BOOT satellite/pin '"1234"'
  setcfg $BOOT chttpd_auth/users_db_public '"true"'
  setcfg $BOOT couch_peruser/enable '"true"'
  setcfg $BOOT admins/manager '"mgr-pass"'
  for step in restart recreate; do
    if [ $step = restart ]; then docker restart $NAME >/dev/null; wait_for admin_up $BOOT; else stop; start "$IMG"; fi
    check "$step: pin" '"1234"' "$(cfg $BOOT satellite/pin)"
    check "$step: users_db_public" '"true"' "$(cfg $BOOT chttpd_auth/users_db_public)"
    check "$step: couch_peruser" '"true"' "$(cfg $BOOT couch_peruser/enable)"
    check "$step: manager admin" '["_admin"]' "$(curl -s -u $MGR $URL/_session | jq -c .userCtx.roles)"
    check "$step: one [admins] section" "1" "$(grep -c '^\[admins\]' "$ROOT/conf/docker.ini")"
  done
  stop ;;
upgrade)
  # 2.3.1 in admin party, set up the way Planet's configuration page does it
  start "$OLD" no
  planet_setup > "$ROOT/setup-2.3.1.log" 2>&1
  put _node/nonode@nohost/_config/satellite/pin '"sat-pin"'
  put _node/nonode@nohost/_config/admins/manager '"mgr-pass"'
  put _users/org.couchdb.user:satellite '{"name":"satellite","password":"sat-pin","roles":["learner"],"type":"user"}' -u $MGR
  seed $MGR
  # couch_peruser waits a few seconds after Planet's setup switches it on before making these
  wait_for userdbs 2
  snapshot $MGR > "$ROOT/before.txt"; access > "$ROOT/access-before.txt"
  # without COUCHDB_USER, as the README says for a box that already has an admin
  stop; start "$IMG" no
  snapshot $MGR > "$ROOT/after.txt"; access > "$ROOT/access-after.txt"
  check "Planet's views set up on 2.3.1" yes "$([ "$(grep -c '^view' "$ROOT/before.txt")" -gt 0 ] && echo yes)"
  compare "$ROOT/before.txt" "$ROOT/after.txt"
  check "access identical after the move" "" "$(diff "$ROOT/access-before.txt" "$ROOT/access-after.txt")"
  check "one [admins] section" "1" "$(grep -c '^\[admins\]' "$ROOT/conf/docker.ini")"
  echo "views compared: $(grep -c '^view' "$ROOT/before.txt")"
  stop ;;
setup)
  start "$IMG"
  planet_setup -u admin -w boot-pass > "$ROOT/setup.log" 2>&1
  views $BOOT '^_' > "$ROOT/views.txt"
  check "system databases" '3' "$(curl -s -u $BOOT $URL/_all_dbs | jq -c '[.[] | select(. == "_users" or . == "_replicator" or . == "_global_changes")] | length')"
  check "Planet's views set up" yes "$([ "$(grep -c '^view' "$ROOT/views.txt")" -gt 0 ] && echo yes)"
  # a view that fails to compile or build returns an error in place of its row count
  check "every view builds" "" "$(grep -v ' [0-9][0-9]*$' "$ROOT/views.txt")"
  stop ;;
real)
  cp -a /srv/planet/conf/. "$ROOT/conf/" && cp -a /srv/planet/data/. "$ROOT/data/" || exit 1
  rm -rf "$ROOT/data/.shards"
  printf '\n[admins]\ntester = tester-pass\n' >> "$ROOT/conf/docker.ini"
  start "$OLD" no; snapreal tester:tester-pass > "$ROOT/before.txt"; stop
  start "$IMG" no; snapreal tester:tester-pass > "$ROOT/after.txt"
  check "databases copied" yes "$([ "$(grep -c '^db ' "$ROOT/before.txt")" -gt 0 ] && echo yes)"
  compare "$ROOT/before.txt" "$ROOT/after.txt"
  echo "databases: $(grep -c '^db ' "$ROOT/after.txt"), views: $(grep -c '^view ' "$ROOT/after.txt")"
  echo "beam.smp memory after the views: $(docker exec $NAME sh -c 'ps -o rss= -C beam.smp' | awk '{s+=$1} END {printf "%d MB", s/1024}')"
  stop ;;
*)
  echo "usage: $0 <fresh|persist|upgrade|setup|real> <image>"; exit 2 ;;
esac
echo "== $MODE: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ] || { echo "CouchDB's log:"; tail -40 "$ROOT/couch.log"; exit 1; }

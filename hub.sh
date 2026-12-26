#!/usr/bin/env bash
# Run the memory hub (README.md) on this machine.
#
#   hub.sh init          make the env file with new secrets; keeps one that exists
#                        (MEMORY_HUB_PORT=... before it picks another port than 8787)
#   hub.sh up            build and start, apply a change, or restart a hub that is unhealthy
#   hub.sh build         only build the image, to load it on another machine
#   hub.sh backup        stop writes, save the database and the images, start again
#   hub.sh backup --last the same, but stay stopped: the hub moves to another machine
#   hub.sh restore DIR   load a backup, in place of the first `up`, and start the hub
#   hub.sh connect       on another machine: tunnel, claude-mem's settings, check; also repairs them
#   hub.sh connect --here   the same on the hub's own machine, which needs no tunnel
#   hub.sh check         on any connected machine: what works, and what to do about the rest
#   hub.sh pull HOST     on another machine: copy the backups from the hub's machine (ssh HOST)
#   hub.sh compose ...   any docker compose command on it (ps, logs, down)
#   hub.sh commit        the claude-mem commit it is built from (upstream-commit); every client runs it too
#
# MEMORY_HUB_ENV, MEMORY_HUB_BACKUPS and MEMORY_HUB_PROJECT replace the env file, the backup
# directory and the Compose project; test/run.sh uses them to stay away from the real hub.
# MEMORY_HUB_NO_BUILD=1 makes up and restore use the images already loaded, on a machine whose
# Docker cannot download any (docs/setup.md).
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE=${MEMORY_HUB_ENV:-$HOME/.config/memory-hub/env}
BACKUPS=${MEMORY_HUB_BACKUPS:-$HOME/.local/share/memory-hub/backups}
KEEP=7         # backups on the hub's machine
KEEP_COPIES=5  # on a machine that pulls them
CLIENT_KEYS=(CLAUDE_MEM_CLOUD_SYNC_HUB_URL CLAUDE_MEM_CLOUD_SYNC_TOKEN CLAUDE_MEM_CLOUD_SYNC_USER_ID CLAUDE_MEM_CLOUD_SYNC_KEEP_PULLING CMEM_PRO_ORIGIN)
die() { echo "hub.sh: $*" >&2; exit 1; }
random_hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }

setting() { sed -n "s/^$1=//p"; }

commit() { cat "$DIR/upstream-commit"; }

compose() {
  [ -f "$ENV_FILE" ] || die "no env file at $ENV_FILE; run: hub.sh init"
  local project; project=${MEMORY_HUB_PROJECT:-$(setting MEMORY_HUB_PROJECT < "$ENV_FILE")}
  # Compose prefers the shell's variables to the env file: these must be the file's in every shell.
  UPSTREAM_COMMIT=$(commit) env -u POSTGRES_PASSWORD -u MEMORY_HUB_TOKEN -u MEMORY_HUB_USER_ID \
    docker compose --project-name "${project:-memory-hub}" \
    --env-file "$ENV_FILE" --file "$DIR/compose.yaml" "$@"
}
sql() { compose exec -T db psql -U postgres -d hub -v ON_ERROR_STOP=1 -qAt "$@"; }
images() { compose run --rm --no-deps -T app "$@"; }   # a command with the image volume at /data

init() {
  if [ -f "$ENV_FILE" ]; then echo "keeping $ENV_FILE"; return; fi
  mkdir -p "$(dirname "$ENV_FILE")"
  # Accounts that share a Docker daemon must not share a project: they would replace each other's
  # containers and use each other's volumes.
  (umask 077; printf '%s=%s\n' MEMORY_HUB_PROJECT "${MEMORY_HUB_PROJECT:-memory-hub-u$(id -u)}" \
    MEMORY_HUB_PORT "${MEMORY_HUB_PORT:-8787}" MEMORY_HUB_USER_ID "hub-$(random_hex 8)" \
    MEMORY_HUB_TOKEN "cm_pro_$(random_hex 32)" POSTGRES_PASSWORD "$(random_hex 24)" > "$ENV_FILE")
  echo "wrote $ENV_FILE"
}

# The build needs the shell's proxy; the running hub reaches no other host.
build() { [ -n "${MEMORY_HUB_NO_BUILD:-}" ] || compose build --build-arg http_proxy --build-arg https_proxy --build-arg no_proxy; }
up() {
  build
  compose up --detach --wait && return
  local failed=$?
  # `up` leaves an unhealthy container as it is, also when its process died with containerd.
  compose ps --format '{{.Health}}' | grep -x unhealthy > /dev/null || return "$failed"
  compose restart
  compose up --detach --wait
}

user_id() { setting MEMORY_HUB_USER_ID < "$ENV_FILE"; }

keep_newest() {
  find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' -print0 | sort -zr | tail -z -n +$(($1 + 1)) | xargs -0r rm -rf
}

backup() {
  local name partial
  (umask 077; mkdir -p "$BACKUPS")
  exec 9> "$BACKUPS/.lock"
  flock -n 9 || die "another backup is running"
  # UTC: check.py and notice.py read the age from the name, also on machines in other time zones.
  name=$(date -u +%Y%m%d-%H%M%S) partial=$BACKUPS/.partial
  rm -rf "$partial"; (umask 077; mkdir -p "$partial")
  # Both halves from one moment: a deletion between them would leave a memory without its image.
  if [ "${1:-}" = --last ]; then trap 'echo "the hub is stopped; to start it again: hub.sh compose start app" >&2' EXIT
  else trap 'compose start app' EXIT; fi
  compose stop app
  compose exec -T db pg_dump -U postgres -d hub --format=custom > "$partial/hub.dump"
  images tar -C /data -cf - . > "$partial/images.tar"
  user_id > "$partial/user-id"
  compose exec -T db pg_restore --list < "$partial/hub.dump" > /dev/null
  tar -tf "$partial/images.tar" > /dev/null
  mv "$partial" "$BACKUPS/$name"
  keep_newest "$KEEP"
  echo "$BACKUPS/$name"
}

pull() {
  (umask 077; mkdir -p "$BACKUPS")
  local from=$1:.local/share/memory-hub/backups/ names name wanted=()
  # Finished backups only: their names start with a digit. Only those kept here, or the older ones
  # would be copied again every day.
  names=$(rsync --list-only --include='/[0-9]*/' --exclude='/*' "$from" | awk '$NF ~ /^[0-9]/ { print $NF }' | sort | tail -n "$KEEP_COPIES")
  for name in $names; do wanted+=("--include=/$name/"); done
  rsync -a "${wanted[@]}" --exclude='/*' "$from" "$BACKUPS/"
  keep_newest "$KEEP_COPIES"
}

connect() {
  local here=${1:-} settings port token user new file=$HOME/.claude-mem/.env worker started=
  [ -z "${CLAUDE_MEM_DATA_DIR:-}" ] || die "CLAUDE_MEM_DATA_DIR is set; connect only knows ~/.claude-mem. Set this machine up by hand (docs/setup.md, the part for machines without systemd), with the five lines in \$CLAUDE_MEM_DATA_DIR/.env"
  if [ -n "${http_proxy:-}${HTTP_PROXY:-}" ] && [[ ",${no_proxy:-${NO_PROXY:-}}," != *,127.0.0.1,* ]]; then
    die "http_proxy is set and no_proxy lacks 127.0.0.1: the proxy would get the token. Add it where the proxy is set, open a new shell"
  fi
  if [ "$here" = --here ]; then
    [ -f "$ENV_FILE" ] || die "no env file at $ENV_FILE; run: hub.sh init"
    settings=$(cat "$ENV_FILE")
  else
    # shellcheck disable=SC2016  # expands on the hub's machine
    settings=$(ssh -o BatchMode=yes memory-hub 'grep -E "^MEMORY_HUB_(PORT|TOKEN|USER_ID)=" "$HOME/.config/memory-hub/env"') ||
      die "cannot read the hub's env file: 'ssh memory-hub' must log in without a password, to the account that runs the hub"
  fi
  port=$(setting MEMORY_HUB_PORT <<< "$settings") token=$(setting MEMORY_HUB_TOKEN <<< "$settings") user=$(setting MEMORY_HUB_USER_ID <<< "$settings")
  if [ "$here" != --here ]; then
    mkdir -p "$HOME/.config/memory-hub"
    echo "MEMORY_HUB_PORT=$port" > "$HOME/.config/memory-hub/tunnel"
    # --force: the clone may have moved since the last time.
    systemctl --user enable --force "$DIR/memory-hub-tunnel.service"
    systemctl --user restart memory-hub-tunnel.service
  fi
  # The tunnel needs a moment to log in.
  curl -fsS --noproxy '*' --retry 15 --retry-delay 1 --retry-connrefused "http://127.0.0.1:$port/health" > /dev/null 2>&1 ||
    die "no answer from the hub on 127.0.0.1:$port. Look at 'systemctl --user status memory-hub-tunnel' here and 'hub.sh compose ps' on its machine"
  # On stdin, not as an argument, which other users of the machine can read.
  printf 'header = "%s"\n' "Authorization: Bearer $token" "X-User-Id: $user" |
    curl -fsS --noproxy '*' --config - "http://127.0.0.1:$port/v1/sync/status" > /dev/null ||
    die "the hub on 127.0.0.1:$port does not accept its env file's token; is another program or another person's hub on this port?"

  mkdir -p "$(dirname "$file")"
  new=$(umask 077; mktemp "$file.XXXXXX")
  { [ ! -f "$file" ] || grep -vE "^($(IFS='|'; echo "${CLIENT_KEYS[*]}"))=" "$file" || true
    printf '%s=%s\n' CLAUDE_MEM_CLOUD_SYNC_HUB_URL "http://127.0.0.1:$port" CLAUDE_MEM_CLOUD_SYNC_TOKEN "$token" \
      CLAUDE_MEM_CLOUD_SYNC_USER_ID "$user" CLAUDE_MEM_CLOUD_SYNC_KEEP_PULLING true CMEM_PRO_ORIGIN "http://127.0.0.1:$port"
  } > "$new"
  mv "$new" "$file"
  # Not `restart`: there the old worker starts the new one, which inherits the old values.
  unset "${CLIENT_KEYS[@]}"
  npx claude-mem stop
  npx claude-mem start
  # It reports success even when the worker did not start.
  for _ in {1..10}; do
    worker=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["port"])' "$HOME/.claude-mem/worker.pid" 2> /dev/null) &&
      curl -fsS --noproxy '*' "http://127.0.0.1:$worker/api/readiness" > /dev/null 2>&1 && started=1 && break
    sleep 1
  done
  [ -n "$started" ] ||
    die "claude-mem's settings are written, but its worker is not ready: it did not start, or needs longer. Look at 'npx claude-mem doctor'; once it is ready, run this again"
  python3 -I "$DIR/requeue-images.py"
  echo "connected. The first sync can take a while; 'hub.sh check' shows how far it is."
}

restore() {
  local from=$1
  [ -f "$from/hub.dump" ] && [ -f "$from/images.tar" ] && [ -f "$from/user-id" ] || die "$from is not a backup"
  [ -f "$ENV_FILE" ] || die "no env file at $ENV_FILE; run: hub.sh init"
  # The records belong to this id; under another one the hub would look empty.
  [ "$(user_id)" = "$(cat "$from/user-id")" ] || die "set MEMORY_HUB_USER_ID=$(cat "$from/user-id") in $ENV_FILE first: the backup's records belong to it"
  build
  compose up --detach --wait db
  [ -z "$(sql -c "SELECT to_regclass('sync_ops')")" ] || die "this hub has a database already, from an earlier up or from a restore that failed. restore takes the place of the first up; to delete everything on this hub first: hub.sh compose down --volumes"
  compose exec -T db pg_restore -U postgres -d hub --exit-on-error --single-transaction < "$from/hub.dump"
  # Devices may have read past the backup. A new epoch makes them read from the start and send
  # again what the backup lacks; with the old one they would skip as many new records.
  sql -c "UPDATE sync_users SET epoch = '$(od -An -N7 -tu8 /dev/urandom | tr -d ' \n')',
            projection_lease_token = NULL, projection_lease_expires_at = NULL;
          UPDATE sync_devices SET last_ack_seq = '0';"
  images tar -C /data -xf - < "$from/images.tar"
  compose up --detach --wait
}

case "${1:-}" in
  init|up|build|commit) "$1" ;;
  backup) [ $# = 1 ] || [ "$*" = "backup --last" ] || die "backup takes only --last"; backup "${2:-}" ;;
  connect) [ $# = 1 ] || [ "$*" = "connect --here" ] || die "connect takes only --here"; connect "${2:-}" ;;
  check) exec python3 -I "$DIR/check.py" "$ENV_FILE" "$BACKUPS" ;;
  restore) [ $# = 2 ] || die "restore needs a backup directory"; restore "$2" ;;
  pull) [ $# = 2 ] || die "pull needs the ssh name of the hub's machine"; pull "$2" ;;
  compose) shift; compose "$@" ;;
  *) sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p}' "$0"; exit 2 ;;
esac

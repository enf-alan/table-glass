#!/bin/bash
# Starts the test databases in containers and fills them with the seed data.
#
#   scripts/testdb/up.sh              start everything and seed it
#   scripts/testdb/up.sh postgres     only the named ones (postgres mysql mariadb
#                                     redis valkey mongodb sqlite)
#
# Safe to run again: it reuses running containers and re-creates the seed data.
# Needs podman (or docker: set CONTAINER=docker) and, for SQLite, the sqlite3 tool.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
SEED="$HERE/seed"
CONTAINER="${CONTAINER:-podman}"
PREFIX="tableglass-test"

ALL="postgres mysql mariadb redis valkey mongodb sqlite"
WANTED="${*:-$ALL}"

say() { printf '==> %s\n' "$*"; }

# start <name> <host port> <container port> <image> [run options... -- command...]
start() {
    local name="$PREFIX-$1" host_port="$2" container_port="$3" image="$4"
    shift 4
    if "$CONTAINER" container exists "$name" 2>/dev/null; then
        "$CONTAINER" start "$name" >/dev/null
        return
    fi
    local options=() command=()
    while [ $# -gt 0 ]; do
        if [ "$1" = "--" ]; then shift; command=("$@"); break; fi
        options+=("$1"); shift
    done
    "$CONTAINER" run -d --name "$name" -p "127.0.0.1:$host_port:$container_port" \
        ${options[@]+"${options[@]}"} "$image" ${command[@]+"${command[@]}"} >/dev/null
}

# Runs a command until it succeeds, for up to two minutes.
wait_for() {
    local what="$1"; shift
    local i
    for i in $(seq 1 60); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 2
    done
    echo "error: $what did not become ready" >&2
    return 1
}

# Runs a seed step, again if the server restarts under it (some images restart
# once after their first-run setup).
seed() {
    local what="$1"; shift
    local i
    for i in 1 2 3 4 5; do
        if "$@"; then return 0; fi
        sleep 3
    done
    echo "error: could not seed $what" >&2
    return 1
}

up_postgres() {
    say "PostgreSQL on 127.0.0.1:$TG_TEST_POSTGRES_PORT"
    start postgres "$TG_TEST_POSTGRES_PORT" 5432 docker.io/library/postgres:18 \
        -e POSTGRES_USER="$TG_TEST_USER" -e POSTGRES_PASSWORD="$TG_TEST_PASSWORD" -e POSTGRES_DB="$TG_TEST_DATABASE"
    wait_for PostgreSQL "$CONTAINER" exec "$PREFIX-postgres" psql -h 127.0.0.1 -U "$TG_TEST_USER" -d "$TG_TEST_DATABASE" -c 'select 1'
    seed PostgreSQL sh -c "'$CONTAINER' exec -i '$PREFIX-postgres' psql -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -U '$TG_TEST_USER' -d '$TG_TEST_DATABASE' < '$SEED/postgres.sql' >/dev/null"
}

up_mysql() {
    say "MySQL on 127.0.0.1:$TG_TEST_MYSQL_PORT"
    start mysql "$TG_TEST_MYSQL_PORT" 3306 docker.io/library/mysql:8.4 \
        -e MYSQL_ROOT_PASSWORD="$TG_TEST_PASSWORD" -e MYSQL_USER="$TG_TEST_USER" -e MYSQL_PASSWORD="$TG_TEST_PASSWORD" -e MYSQL_DATABASE="$TG_TEST_DATABASE"
    # Over TCP on purpose: the first-run setup server does not listen on TCP.
    wait_for MySQL "$CONTAINER" exec "$PREFIX-mysql" mysql -h 127.0.0.1 -uroot "-p$TG_TEST_PASSWORD" -e 'select 1'
    seed MySQL sh -c "'$CONTAINER' exec -i '$PREFIX-mysql' mysql -h 127.0.0.1 -uroot '-p$TG_TEST_PASSWORD' '$TG_TEST_DATABASE' < '$SEED/mysql.sql' 2>/dev/null"
}

up_mariadb() {
    say "MariaDB on 127.0.0.1:$TG_TEST_MARIADB_PORT"
    start mariadb "$TG_TEST_MARIADB_PORT" 3306 docker.io/library/mariadb:11.4 \
        -e MARIADB_ROOT_PASSWORD="$TG_TEST_PASSWORD" -e MARIADB_USER="$TG_TEST_USER" -e MARIADB_PASSWORD="$TG_TEST_PASSWORD" -e MARIADB_DATABASE="$TG_TEST_DATABASE"
    wait_for MariaDB "$CONTAINER" exec "$PREFIX-mariadb" mariadb -h 127.0.0.1 -uroot "-p$TG_TEST_PASSWORD" -e 'select 1'
    seed MariaDB sh -c "'$CONTAINER' exec -i '$PREFIX-mariadb' mariadb -h 127.0.0.1 -uroot '-p$TG_TEST_PASSWORD' '$TG_TEST_DATABASE' < '$SEED/mysql.sql'"
}

up_redis() {
    say "Redis on 127.0.0.1:$TG_TEST_REDIS_PORT (with password)"
    start redis "$TG_TEST_REDIS_PORT" 6379 docker.io/library/redis:8 -- redis-server --requirepass "$TG_TEST_PASSWORD"
    wait_for Redis "$CONTAINER" exec "$PREFIX-redis" redis-cli -a "$TG_TEST_PASSWORD" --no-auth-warning ping
    seed Redis sh -c "'$CONTAINER' exec -i '$PREFIX-redis' redis-cli -a '$TG_TEST_PASSWORD' --no-auth-warning < '$SEED/redis.txt' >/dev/null"
}

up_valkey() {
    say "Valkey on 127.0.0.1:$TG_TEST_VALKEY_PORT (no password)"
    start valkey "$TG_TEST_VALKEY_PORT" 6379 docker.io/valkey/valkey:8
    wait_for Valkey "$CONTAINER" exec "$PREFIX-valkey" valkey-cli ping
    seed Valkey sh -c "'$CONTAINER' exec -i '$PREFIX-valkey' valkey-cli < '$SEED/redis.txt' >/dev/null"
}

up_mongodb() {
    say "MongoDB on 127.0.0.1:$TG_TEST_MONGODB_PORT"
    start mongodb "$TG_TEST_MONGODB_PORT" 27017 docker.io/library/mongo:8 \
        -e MONGO_INITDB_ROOT_USERNAME="$TG_TEST_USER" -e MONGO_INITDB_ROOT_PASSWORD="$TG_TEST_PASSWORD"
    local shell=("$CONTAINER" exec -i "$PREFIX-mongodb" mongosh --quiet -u "$TG_TEST_USER" -p "$TG_TEST_PASSWORD" --authenticationDatabase admin)
    wait_for MongoDB "${shell[@]}" --eval 'db.runCommand({ ping: 1 })'
    seed MongoDB sh -c "'$CONTAINER' exec -i '$PREFIX-mongodb' mongosh --quiet -u '$TG_TEST_USER' -p '$TG_TEST_PASSWORD' --authenticationDatabase admin '$TG_TEST_DATABASE' < '$SEED/mongodb.js' >/dev/null"
}

up_sqlite() {
    say "SQLite file $TG_TEST_SQLITE_PATH"
    mkdir -p "$(dirname "$TG_TEST_SQLITE_PATH")"
    rm -f "$TG_TEST_SQLITE_PATH"
    sqlite3 "$TG_TEST_SQLITE_PATH" < "$SEED/sqlite.sql"
}

for target in $WANTED; do
    case "$target" in
        postgres | mysql | mariadb | redis | valkey | mongodb | sqlite) "up_$target" ;;
        *) echo "unknown database: $target (choose from: $ALL)" >&2; exit 2 ;;
    esac
done
say "Ready."

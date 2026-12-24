#!/bin/bash
# Starts the test databases in containers and fills them with the seed data.
#
#   scripts/testdb/up.sh              start everything and seed it
#   scripts/testdb/up.sh postgres     only the named ones (postgres mysql mariadb
#                                     redis valkey mongodb sqlite tls)
#
# "tls" makes throwaway certificates and starts a second PostgreSQL and Valkey
# that let in only a client with a certificate, and a MongoDB replica set of two
# where one user logs in with a certificate; it needs openssl and MySQL up.
#
# Safe to run again: it reuses running containers and re-creates the seed data.
# Needs podman (or docker: set CONTAINER=docker) and, for SQLite, the sqlite3 tool.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
SEED="$HERE/seed"
CONTAINER="${CONTAINER:-podman}"
PREFIX="tableglass-test"

ALL="postgres mysql mariadb redis valkey mongodb sqlite tls"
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

# signed <name> <common name> <extensions>: a key and a certificate of our own authority.
signed() {
    printf '%s\n' "$3" > "$TG_TEST_TLS_DIR/$1.ext"
    openssl req -newkey rsa:2048 -nodes -subj "/CN=$2" \
        -keyout "$TG_TEST_TLS_DIR/$1.key" -out "$TG_TEST_TLS_DIR/$1.csr" 2>/dev/null
    openssl x509 -req -in "$TG_TEST_TLS_DIR/$1.csr" -days 365 -extfile "$TG_TEST_TLS_DIR/$1.ext" \
        -CA "$TG_TEST_TLS_DIR/ca.pem" -CAkey "$TG_TEST_TLS_DIR/ca.key" -CAcreateserial \
        -out "$TG_TEST_TLS_DIR/$1.pem" 2>/dev/null
}

up_tls() {
    say "PostgreSQL on 127.0.0.1:$TG_TEST_POSTGRES_TLS_PORT, Valkey on 127.0.0.1:$TG_TEST_VALKEY_TLS_PORT and MongoDB on 127.0.0.1:$TG_TEST_MONGODB_TLS_PORT and :$TG_TEST_MONGODB_TLS_PORT_2 (client certificate)"
    mkdir -p "$TG_TEST_TLS_DIR"
    openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=TableGlass test authority" \
        -keyout "$TG_TEST_TLS_DIR/ca.key" -out "$TG_TEST_TLS_DIR/ca.pem" 2>/dev/null
    signed server localhost "$(printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth,clientAuth')"
    # PostgreSQL takes the user's name from the certificate.
    signed client "$TG_TEST_USER" "extendedKeyUsage=clientAuth"
    cat "$TG_TEST_TLS_DIR/client.pem" "$TG_TEST_TLS_DIR/client.key" > "$TG_TEST_TLS_DIR/both.pem"
    printf 'local all all trust\nhostssl all all all cert\n' > "$TG_TEST_TLS_DIR/pg_hba.conf"

    # The certificates are new, so these servers are too. They hold no data.
    "$CONTAINER" rm -f "$PREFIX-postgres-tls" "$PREFIX-valkey-tls" "$PREFIX-mongodb-tls" >/dev/null 2>&1 || true
    # The servers want to own their key, so they start from a copy.
    local own='mkdir /tls && cp /certs/ca.pem /certs/server.pem /certs/server.key /certs/pg_hba.conf /tls'
    start postgres-tls "$TG_TEST_POSTGRES_TLS_PORT" 5432 docker.io/library/postgres:18 \
        -v "$TG_TEST_TLS_DIR:/certs:ro" --entrypoint sh \
        -e POSTGRES_USER="$TG_TEST_USER" -e POSTGRES_PASSWORD="$TG_TEST_PASSWORD" -e POSTGRES_DB="$TG_TEST_DATABASE" \
        -- -c "$own && chown -R postgres /tls && chmod 600 /tls/server.key && exec docker-entrypoint.sh postgres \
            -c ssl=on -c ssl_ca_file=/tls/ca.pem -c ssl_cert_file=/tls/server.pem -c ssl_key_file=/tls/server.key -c hba_file=/tls/pg_hba.conf"
    start valkey-tls "$TG_TEST_VALKEY_TLS_PORT" 6379 docker.io/valkey/valkey:8 \
        -v "$TG_TEST_TLS_DIR:/certs:ro" --entrypoint sh \
        -- -c "$own && chown -R valkey /tls && exec docker-entrypoint.sh valkey-server --port 0 --tls-port 6379 \
            --tls-ca-cert-file /tls/ca.pem --tls-cert-file /tls/server.pem --tls-key-file /tls/server.key --tls-auth-clients yes"
    # Two members of one replica set, under the same names inside and outside.
    local one="$TG_TEST_MONGODB_TLS_PORT" two="$TG_TEST_MONGODB_TLS_PORT_2"
    local mongod="mongod --replSet tg --bind_ip_all --keyFile /tls/shared --tlsMode requireTLS --tlsCAFile /tls/ca.pem --tlsCertificateKeyFile /tls/server-both.pem --tlsAllowConnectionsWithoutCertificates --wiredTigerCacheSizeGB 0.25"
    start mongodb-tls "$one" "$one" docker.io/library/mongo:8 \
        -p "127.0.0.1:$two:$two" -v "$TG_TEST_TLS_DIR:/certs:ro" --entrypoint sh \
        -- -c "$own && cat /tls/server.pem /tls/server.key > /tls/server-both.pem && echo tableglasstest > /tls/shared \
            && chmod 600 /tls/* && mkdir -p /data/one /data/two \
            && ($mongod --port $two --dbpath /data/two & exec $mongod --port $one --dbpath /data/one)"
    local shell=("$CONTAINER" exec "$PREFIX-mongodb-tls" mongosh --quiet --port "$one" --tls --tlsCAFile /certs/ca.pem --host localhost)
    wait_for "MongoDB with certificates" "${shell[@]}" --eval \
        "try { rs.status() } catch (e) { rs.initiate({ _id: 'tg', members: [{ _id: 0, host: 'localhost:$one', priority: 2 }, { _id: 1, host: 'localhost:$two' }] }) }"
    wait_for "the MongoDB replica set" "${shell[@]}" --eval "if (!db.hello().isWritablePrimary) quit(1)"
    "${shell[@]}" --eval "
        db.getSiblingDB('admin').createUser({ user: '$TG_TEST_USER', pwd: '$TG_TEST_PASSWORD', roles: ['root'] });
        db.getSiblingDB('admin').auth('$TG_TEST_USER', '$TG_TEST_PASSWORD');
        db.getSiblingDB('\$external').runCommand({ createUser: 'CN=$TG_TEST_USER', roles: [{ role: 'root', db: 'admin' }] });
        db.getSiblingDB('$TG_TEST_DATABASE').members.insertOne({ name: 'one' }, { writeConcern: { w: 2 } })" >/dev/null
    # Over TCP: the first-run setup server does not listen on TCP.
    wait_for "PostgreSQL with certificates" "$CONTAINER" exec "$PREFIX-postgres-tls" pg_isready -h 127.0.0.1
    wait_for "Valkey with certificates" "$CONTAINER" exec "$PREFIX-valkey-tls" valkey-cli --tls \
        --cacert /certs/ca.pem --cert /certs/client.pem --key /certs/client.key ping

    # MySQL makes certificates of its own; one user gets in only with one.
    local file
    for file in ca.pem client-cert.pem client-key.pem; do
        "$CONTAINER" exec "$PREFIX-mysql" cat "/var/lib/mysql/$file" > "$TG_TEST_TLS_DIR/mysql-$file"
    done
    "$CONTAINER" exec "$PREFIX-mysql" mysql -h 127.0.0.1 -uroot "-p$TG_TEST_PASSWORD" \
        -e "CREATE USER IF NOT EXISTS 'tg_tmp_x509'@'%' IDENTIFIED BY 'tg-tmp' REQUIRE X509" 2>/dev/null
}

for target in $WANTED; do
    case "$target" in
        postgres | mysql | mariadb | redis | valkey | mongodb | sqlite | tls) "up_$target" ;;
        *) echo "unknown database: $target (choose from: $ALL)" >&2; exit 2 ;;
    esac
done
say "Ready."

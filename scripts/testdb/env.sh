# Where the test databases listen. Source this file: `. scripts/testdb/env.sh`.
#
# These are throwaway databases on this machine only (bound to 127.0.0.1),
# so the passwords here are not secrets. Never point these variables at a
# database that holds real data: the tests drop and recreate everything.
#
# To use servers you started some other way (for example in CI), set the same
# variables before sourcing; values already set are kept.

: "${TG_TEST_USER:=tableglass}"
: "${TG_TEST_PASSWORD:=tableglass-test}"
: "${TG_TEST_DATABASE:=tableglass}"

: "${TG_TEST_POSTGRES_HOST:=127.0.0.1}"
: "${TG_TEST_POSTGRES_PORT:=54320}"
: "${TG_TEST_MYSQL_HOST:=127.0.0.1}"
: "${TG_TEST_MYSQL_PORT:=33061}"
: "${TG_TEST_MARIADB_HOST:=127.0.0.1}"
: "${TG_TEST_MARIADB_PORT:=33062}"
: "${TG_TEST_REDIS_HOST:=127.0.0.1}"
: "${TG_TEST_REDIS_PORT:=63790}"          # needs TG_TEST_PASSWORD
: "${TG_TEST_VALKEY_HOST:=127.0.0.1}"
: "${TG_TEST_VALKEY_PORT:=63791}"         # no password
: "${TG_TEST_MONGODB_HOST:=127.0.0.1}"
: "${TG_TEST_MONGODB_PORT:=27018}"

# The SQLite test database is a file, created by scripts/testdb/up.sh.
if [ -z "${TG_TEST_SQLITE_PATH:-}" ]; then
    TG_TEST_SQLITE_PATH="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)/build/testdb/tableglass.sqlite"
fi

# Two servers that let in only a client with a certificate, and the folder with
# the certificates, made by scripts/testdb/up.sh. Without the folder their tests are skipped.
: "${TG_TEST_POSTGRES_TLS_PORT:=54329}"
: "${TG_TEST_VALKEY_TLS_PORT:=63799}"
: "${TG_TEST_MONGODB_TLS_PORT:=27019}"
: "${TG_TEST_MONGODB_TLS_PORT_2:=27020}"
: "${TG_TEST_TLS_DIR:=$(dirname "$TG_TEST_SQLITE_PATH")/tls}"

export TG_TEST_USER TG_TEST_PASSWORD TG_TEST_DATABASE \
    TG_TEST_POSTGRES_HOST TG_TEST_POSTGRES_PORT \
    TG_TEST_MYSQL_HOST TG_TEST_MYSQL_PORT \
    TG_TEST_MARIADB_HOST TG_TEST_MARIADB_PORT \
    TG_TEST_REDIS_HOST TG_TEST_REDIS_PORT \
    TG_TEST_VALKEY_HOST TG_TEST_VALKEY_PORT \
    TG_TEST_MONGODB_HOST TG_TEST_MONGODB_PORT \
    TG_TEST_SQLITE_PATH \
    TG_TEST_POSTGRES_TLS_PORT TG_TEST_VALKEY_TLS_PORT TG_TEST_TLS_DIR \
    TG_TEST_MONGODB_TLS_PORT TG_TEST_MONGODB_TLS_PORT_2

#!/bin/bash
# Stops and removes the test database containers and the SQLite test file.
# It only touches containers named tableglass-test-*.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
CONTAINER="${CONTAINER:-podman}"

for name in postgres mysql mariadb redis valkey mongodb postgres-tls valkey-tls mongodb-tls; do
    if "$CONTAINER" container exists "tableglass-test-$name" 2>/dev/null; then
        "$CONTAINER" rm -f "tableglass-test-$name" >/dev/null
        echo "removed tableglass-test-$name"
    fi
done
rm -f "$TG_TEST_SQLITE_PATH"
rm -rf "$(dirname "$TG_TEST_SQLITE_PATH")/tls"

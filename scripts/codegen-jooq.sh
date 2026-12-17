#!/usr/bin/env bash
# Regenerates all jOOQ clients and embeds xq-db.properties into the client jars.
# Prerequisite: throwaway migrated DB from scripts/build-db.sh (container xq-db-ci,
# jdbc:postgresql://localhost:5432/xq, user postgres / password ci).
#
# Usage:
#   bash scripts/build-db.sh
#   bash scripts/codegen-jooq.sh
# Optional: XQ_DB_GIT_SHA / GITHUB_SHA to pin the image tag (default: git rev-parse HEAD).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=/dev/null
source versions.env

C=xq-db-ci
ready=0
for _ in $(seq 1 30); do
  if docker exec "$C" pg_isready -h 127.0.0.1 -U postgres -d xq >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "::error::Postgres not ready in container $C on localhost:5432." >&2
  echo "Run: bash scripts/build-db.sh" >&2
  exit 1
fi

export XQ_DB_GIT_SHA="${XQ_DB_GIT_SHA:-${GITHUB_SHA:-$(git rev-parse HEAD)}}"
echo "codegen-jooq: regenerating clients + embeds (PG_VERSION=$PG_VERSION sha=$XQ_DB_GIT_SHA)"

./gradlew codegenJooq

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for schema in routine exercise portfolio; do
  props_jar=""
  for candidate in client/"${schema}"-jooq/build/libs/xq-db-"${schema}"-jooq-*.jar; do
    case "$candidate" in
      *-sources.jar) continue ;;
      *) props_jar=$candidate; break ;;
    esac
  done
  if [ -z "$props_jar" ] || [ ! -f "$props_jar" ]; then
    echo "::error::missing jar for $schema (expected under client/${schema}-jooq/build/libs/)" >&2
    exit 1
  fi
  echo "--- $props_jar ---"
  (cd "$tmp" && jar xf "$ROOT/$props_jar" xq-db.properties && cat xq-db.properties)
  rm -f "$tmp/xq-db.properties"
done

echo "codegen-jooq: done"

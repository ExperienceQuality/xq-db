#!/usr/bin/env bash
# Codegen + publish one jOOQ client jar with an explicit consumer semver.
# Prerequisite: throwaway migrated DB from scripts/build-db.sh (container xq-db-ci).
#
# Usage:
#   bash scripts/build-db.sh
#   bash scripts/publish-jooq-clients.sh <schema> <semver>           # GitHub Packages
#   bash scripts/publish-jooq-clients.sh <schema> <semver> --local   # publishToMavenLocal only
#
# Env:
#   XQ_DB_GIT_SHA / GITHUB_SHA — image pin embedded in xq-db.properties (default: git HEAD)
#   GITHUB_ACTOR + GITHUB_TOKEN — required for GitHub Packages (not for --local)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
  echo "Usage: $0 <schema> <semver> [--local]" >&2
  echo "  schema   routine | exercise | portfolio" >&2
  echo "  semver   Consumer Maven version for that jar (e.g. 1.0.0). No SNAPSHOT or latest." >&2
  echo "  --local  publishToMavenLocal only (skip GitHub Packages)" >&2
  exit 2
}

if [ "${1:-}" = "" ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  usage
fi

SCHEMA="$1"
shift || true

if [ "${1:-}" = "" ]; then
  usage
fi

VERSION="$1"
shift || true

LOCAL=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --local) LOCAL=1 ;;
    *)
      echo "::error::unknown argument: $1" >&2
      usage
      ;;
  esac
  shift
done

case "$SCHEMA" in
  routine | exercise | portfolio) ;;
  *)
    echo "::error::unknown schema: $SCHEMA (expected routine, exercise, or portfolio)" >&2
    exit 1
    ;;
esac

# Reject floating / non-release versions for published artifacts.
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]]; then
  echo "::error::version must look like semver (e.g. 1.0.0 or 1.0.0-rc.1), got: $VERSION" >&2
  exit 1
fi
case "$VERSION" in
  *SNAPSHOT* | latest | *LATEST*)
    echo "::error::refusing SNAPSHOT or latest as a publish version: $VERSION" >&2
    exit 1
    ;;
esac

export XQ_DB_GIT_SHA="${XQ_DB_GIT_SHA:-${GITHUB_SHA:-$(git rev-parse HEAD)}}"
echo "publish-jooq-clients: schema=$SCHEMA version=$VERSION sha=$XQ_DB_GIT_SHA local=$LOCAL"

# Ensure Postgres is up (same check as codegen-jooq.sh).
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

GRADLE_TASK=":client:${SCHEMA}-jooq:publish"
if [ "$LOCAL" -eq 1 ]; then
  GRADLE_TASK=":client:${SCHEMA}-jooq:publishToMavenLocal"
fi

if [ "$LOCAL" -eq 1 ]; then
  ./gradlew "$GRADLE_TASK" -PxqDbClientVersion="$VERSION"
else
  if [ -z "${GITHUB_TOKEN:-}" ] || [ -z "${GITHUB_ACTOR:-}" ]; then
    echo "::error::GITHUB_ACTOR and GITHUB_TOKEN are required for GitHub Packages publish." >&2
    echo "Use --local for publishToMavenLocal, or set both env vars." >&2
    exit 1
  fi
  ./gradlew "$GRADLE_TASK" -PxqDbClientVersion="$VERSION"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

props_jar=""
for candidate in client/"${SCHEMA}"-jooq/build/libs/xq-db-"${SCHEMA}"-jooq-"${VERSION}".jar; do
  if [ -f "$candidate" ]; then
    props_jar=$candidate
    break
  fi
done
if [ -z "$props_jar" ] || [ ! -f "$props_jar" ]; then
  echo "::error::missing jar for $SCHEMA at version $VERSION" >&2
  exit 1
fi
echo "--- $props_jar ---"
(cd "$tmp" && jar xf "$ROOT/$props_jar" xq-db.properties && cat xq-db.properties)
if ! grep -q "xq.db.postgres.image=.*-${XQ_DB_GIT_SHA}$" "$tmp/xq-db.properties"; then
  echo "::error::jar image SHA does not match XQ_DB_GIT_SHA=$XQ_DB_GIT_SHA" >&2
  cat "$tmp/xq-db.properties" >&2
  exit 1
fi
rm -f "$tmp/xq-db.properties"

echo "publish-jooq-clients: done (com.xq:xq-db-${SCHEMA}-jooq:$VERSION)"
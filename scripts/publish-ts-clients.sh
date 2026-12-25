#!/usr/bin/env bash
# Codegen + publish one TypeScript Kysely client package with an explicit consumer semver.
# Prerequisite: throwaway migrated DB from scripts/build-db.sh (container xq-db-ci).
#
# Usage:
#   bash scripts/build-db.sh
#   bash scripts/publish-ts-clients.sh <schema> <semver>           # GitHub Packages
#   bash scripts/publish-ts-clients.sh <schema> <semver> --dry-run # npm publish --dry-run only
#
# Env:
#   XQ_DB_GIT_SHA / GITHUB_SHA — image pin embedded in xqDbPins (default: git HEAD)
#   NODE_AUTH_TOKEN or NPM_TOKEN — required for GitHub Packages publish (not for --dry-run view checks when token set)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=/dev/null
source versions.env

NPM_REGISTRY="${NPM_REGISTRY:-https://npm.pkg.github.com}"

usage() {
  echo "Usage: $0 <schema> <semver> [--dry-run]" >&2
  echo "  schema    portfolio (more schemas later)" >&2
  echo "  semver    Consumer npm version (e.g. 1.0.0). No SNAPSHOT or latest." >&2
  echo "  --dry-run npm publish --dry-run only (no upload)" >&2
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

DRY_RUN=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    *)
      echo "::error::unknown argument: $1" >&2
      usage
      ;;
  esac
  shift
done

case "$SCHEMA" in
  portfolio) PKG_DIR="client/portfolio-kysely" ;;
  *)
    echo "::error::unknown schema: $SCHEMA (expected portfolio)" >&2
    exit 1
    ;;
esac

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
echo "publish-ts-clients: schema=$SCHEMA version=$VERSION sha=$XQ_DB_GIT_SHA dry_run=$DRY_RUN"

PKG_JSON="$ROOT/$PKG_DIR/package.json"
PKG_NAME="$(node -p "require('$PKG_JSON').name")"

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

if [ -n "${NODE_AUTH_TOKEN:-${NPM_TOKEN:-}}" ]; then
  if existing="$(NPM_CONFIG_REGISTRY="$NPM_REGISTRY" npm view "${PKG_NAME}@${VERSION}" version 2>/dev/null)"; then
    echo "::error::refusing to republish existing version ${PKG_NAME}@${VERSION} (registry has $existing)" >&2
    exit 1
  fi
fi

bash scripts/codegen-kysely.sh

(
  cd "$PKG_DIR"
  npm ci
  npm version "$VERSION" --no-git-tag-version --allow-same-version
  npm run build
)

export XQ_DB_GIT_SHA
node --input-type=module <<VERIFY
import { xqDbPins } from "./client/portfolio-kysely/dist/generated/pins.js";

const wantSha = process.env.XQ_DB_GIT_SHA;
if (xqDbPins.schema !== "$SCHEMA") {
  throw new Error(\`xqDbPins.schema=\${xqDbPins.schema}, expected $SCHEMA\`);
}
if (xqDbPins.minSchemaVersion < 1) {
  throw new Error(\`xqDbPins.minSchemaVersion=\${xqDbPins.minSchemaVersion}, expected >= 1\`);
}
if (!xqDbPins.postgresImage.endsWith("-" + wantSha)) {
  throw new Error(\`xqDbPins.postgresImage=\${xqDbPins.postgresImage}, expected suffix -\${wantSha}\`);
}
console.log("xqDbPins ok:", JSON.stringify(xqDbPins));
VERIFY

echo "--- dist/generated/pins.js (excerpt) ---"
head -12 "$ROOT/$PKG_DIR/dist/generated/pins.js"

(
  cd "$PKG_DIR"
  if [ "$DRY_RUN" -eq 1 ]; then
    NPM_CONFIG_REGISTRY="$NPM_REGISTRY" npm publish --dry-run --access restricted
  else
    if [ -z "${NODE_AUTH_TOKEN:-${NPM_TOKEN:-}}" ]; then
      echo "::error::NODE_AUTH_TOKEN or NPM_TOKEN is required for GitHub Packages publish." >&2
      echo "Use --dry-run for a local pack check." >&2
      exit 1
    fi
    NPM_CONFIG_REGISTRY="$NPM_REGISTRY" npm publish --access restricted
  fi
)

echo "publish-ts-clients: done (${PKG_NAME}@${VERSION})"
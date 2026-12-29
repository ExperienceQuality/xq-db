#!/usr/bin/env bash
# Regenerates portfolio SQLAlchemy declarative models (models.py).
# Prerequisite: throwaway migrated DB from scripts/build-db.sh (container xq-db-ci,
# postgres://postgres:ci@127.0.0.1:5432/xq).
#
# Usage:
#   bash scripts/build-db.sh
#   bash scripts/codegen-sqlalchemy.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=/dev/null
source versions.env

PKG="$ROOT/client/portfolio-sqlalchemy"
OUT="$PKG/src/xq_db_portfolio_sqlalchemy/models.py"
JDBC_URL="${XQ_SQLALCHEMY_DATABASE_URL:-postgresql+psycopg://postgres:ci@127.0.0.1:5432/xq}"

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

tables="$(
  docker exec "$C" psql -h 127.0.0.1 -U postgres -d xq -v ON_ERROR_STOP=1 -tA -c \
    "SELECT string_agg(table_name, ',' ORDER BY table_name)
     FROM information_schema.tables
     WHERE table_schema = 'portfolio' AND table_name <> 'flyway_schema_history'"
)"

if [ -z "$tables" ]; then
  echo "::error::No portfolio tables found for codegen (excluding flyway_schema_history)." >&2
  exit 1
fi

echo "codegen-sqlalchemy: portfolio models (PG_VERSION=$PG_VERSION tables=$tables)"

uv sync --frozen --package xq-db-portfolio-sqlalchemy --group dev

(
  cd "$PKG"
  uv run sqlacodegen \
    --generator declarative \
    --schemas portfolio \
    --tables "$tables" \
    --outfile "$OUT" \
    "$JDBC_URL"
)

echo "--- $OUT (head) ---"
head -40 "$OUT"
echo "codegen-sqlalchemy: done"
#!/usr/bin/env bash
# Builds and verifies a throwaway migrated xq database in container xq-db-ci on localhost:5432.
set -euo pipefail
source versions.env
C=xq-db-ci

docker rm -f "$C" >/dev/null 2>&1 || true
docker run -d --name "$C" -e POSTGRES_PASSWORD=ci -e POSTGRES_DB=xq -p 5432:5432 -v "$PWD:/repo:ro" "postgres:$PG_VERSION-bookworm"
for i in $(seq 1 60); do docker exec "$C" pg_isready -h 127.0.0.1 -U postgres -d xq >/dev/null 2>&1 && break; sleep 1; done

as_super() { docker exec -e PGPASSWORD=ci "$C" psql -h 127.0.0.1 -U postgres -d xq -v ON_ERROR_STOP=1 -tA "$@"; }
as_role()  { local role=$1; shift; docker exec -e PGPASSWORD="$role"_test "$C" psql -h 127.0.0.1 -U "$role" -d xq -v ON_ERROR_STOP=1 -tA "$@"; }
fw()       { docker run --rm --network host -v "$PWD:/repo:ro" -w /repo -e FLYWAY_URL=jdbc:postgresql://localhost:5432/xq -e FLYWAY_USER="$1"_migrator -e FLYWAY_PASSWORD="$1"_migrator_test "flyway/flyway:$FLYWAY_VERSION" -configFiles="flyway/$1.toml" "$2"; }
expect()   { local got; got=$(as_super -c "$1"); if [ "$got" != "$2" ]; then echo "::error::expected $2 from: $1 (got $got)"; exit 1; fi; }
expect_err() {
  local role=$1 state=$2 sql=$3 out rc=0
  out=$(docker exec -e PGPASSWORD="$role"_test "$C" psql -h 127.0.0.1 -U "$role" -d xq -tA -c "$sql" 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then echo "::error::expected SQLSTATE $state from: $sql"; exit 1; fi
  if ! echo "$out" | grep -q "$state"; then echo "::error::expected SQLSTATE $state from: $sql (got: $out)"; exit 1; fi
}

as_super -f /repo/image/initdb/00-roles.sql
for s in exercise routine portfolio; do
  as_role "$s"_migrator -f "/repo/guard/$s.sql"
  fw "$s" migrate
  as_role "$s"_migrator -f "/repo/guard/$s.sql"
  fw "$s" validate
done

expect "select has_schema_privilege('routine_app', 'exercise', 'USAGE')" f
expect "select has_schema_privilege('exercise_app', 'routine', 'USAGE')" f
expect "select has_schema_privilege('routine_app', 'routine', 'CREATE')" f
expect "select has_schema_privilege('exercise_app', 'exercise', 'CREATE')" f
expect "select has_database_privilege('routine_app', 'xq', 'CREATE')" f
expect "select has_database_privilege('exercise_app', 'xq', 'CREATE')" f
expect "select has_schema_privilege('portfolio_app', 'routine', 'USAGE')" f
expect "select has_schema_privilege('portfolio_app', 'exercise', 'USAGE')" f
expect "select has_schema_privilege('routine_app', 'portfolio', 'USAGE')" f
expect "select has_schema_privilege('exercise_app', 'portfolio', 'USAGE')" f
expect "select has_schema_privilege('portfolio_app', 'portfolio', 'CREATE')" f
expect "select has_database_privilege('portfolio_app', 'xq', 'CREATE')" f
for t in asset asset_price fx_rate unit_transaction; do
  for p in SELECT INSERT UPDATE DELETE; do
    expect "select has_table_privilege('portfolio_app', 'portfolio.$t', '$p')" t
  done
done
for s in exercise routine portfolio; do
  app="$s"_app
  if [ "$(as_super -c "select to_regclass('$s.flyway_schema_history') is not null")" = t ]; then
    expect "select has_table_privilege('$app', '$s.flyway_schema_history', 'SELECT')" t
    expect "select has_table_privilege('$app', '$s.flyway_schema_history', 'INSERT')" f
    echo "$s version: $(as_role "$app" -c "select coalesce(max(cast(version as integer)), 0) from $s.flyway_schema_history where success and version is not null")"
  fi
done

portfolio_asset=$(as_role portfolio_app -c "insert into asset (owner_id, code, name, asset_type, currency) values ('ci-owner', 'CI1', 'CI Asset', 'STOCK', 'USD') returning id" | head -1)
as_role portfolio_app -c "insert into unit_transaction (asset_id, direction, units, occurred_at) values ('$portfolio_asset', 'ADD', 10, now())"
expect "select (units = 10) from portfolio.asset where id = '$portfolio_asset'" t
as_role portfolio_app -c "insert into unit_transaction (asset_id, direction, units, occurred_at) values ('$portfolio_asset', 'SUBTRACT', 3, now())"
expect "select (units = 7) from portfolio.asset where id = '$portfolio_asset'" t
expect_err portfolio_app asset_units_non_negative "insert into unit_transaction (asset_id, direction, units, occurred_at) values ('$portfolio_asset', 'SUBTRACT', 100, now())"

as_role portfolio_app -c "insert into asset_price (asset_id, effective_at, price) values ('$portfolio_asset', '2020-01-01', 1)"
as_role portfolio_app -c "insert into fx_rate (owner_id, from_currency, to_currency, effective_at, rate) values ('ci-owner', 'USD', 'EUR', '2020-01-01', 1.1)"

for ht in unit_transaction asset_price fx_rate; do
  expect_err portfolio_app append-only "update $ht set recorded_at = recorded_at where true"
  expect_err portfolio_app append-only "delete from $ht"
  expect_err portfolio_app "permission denied" "truncate $ht"
done

as_role portfolio_app -c "update asset set archived_at = now() where id = '$portfolio_asset'"
expect_err portfolio_app "is archived" "insert into unit_transaction (asset_id, direction, units, occurred_at) values ('$portfolio_asset', 'ADD', 1, now())"
expect_err portfolio_app "is archived" "insert into asset_price (asset_id, effective_at, price) values ('$portfolio_asset', '2021-01-01', 2)"
expect_err portfolio_app "violates foreign key constraint" "insert into unit_transaction (asset_id, direction, units, occurred_at) values ('00000000-0000-7000-8000-000000000000', 'ADD', 1, now())"

echo "xq database verified"

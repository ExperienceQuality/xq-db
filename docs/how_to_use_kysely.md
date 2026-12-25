# How to use xq-db TypeScript clients (Kysely)

Consumer guide for the published `@experiencequality/xq-db-*-kysely` packages. Design: [`adr/0001-ts-db-client-kysely.md`](adr/0001-ts-db-client-kysely.md).

The portfolio TypeScript client is **runtime-approved where the `portfolio` schema is deployed** (tests and services). It is not a substitute for the **test-only** Java jOOQ jars (`docs/how_to_use.md`). Neon production wiring for `portfolio` in xq-db (`migrate-prod.sh`, migrator secrets) is still deferred; today only `routine` and `exercise` are on Neon prod.

## What you get

| Artifact | npm package | Schema |
|----------|-------------|--------|
| Portfolio client | `@experiencequality/xq-db-portfolio-kysely` | `portfolio` |

Each publish includes:

- Generated Kysely `DB` and table types for that schema (`"portfolio.asset"`, …)
- `createPortfolioDb(pool)` — thin factory over your `pg` pool
- `XQ_DB_SQLSTATE` and type guards for trigger SQLSTATEs
- `xqDbPins` — `schema`, `minSchemaVersion`, and GHCR image tags for that publish

Pin an **exact semver**. Do not use floating npm ranges (`latest`, `^` in production lockfiles without review).

## Install

Registry: `https://npm.pkg.github.com` (scope `@experiencequality`).

Project `.npmrc`:

```ini
@experiencequality:registry=https://npm.pkg.github.com
//npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}
```

Use a PAT or `GITHUB_TOKEN` with `read:packages` for CI and local installs.

```bash
npm install @experiencequality/xq-db-portfolio-kysely@1.0.0 kysely pg
```

Peers: `kysely ^0.29.0`, `pg ^8.0.0` (you own the pool and connection settings).

## Usage

```typescript
import { Pool } from "pg";
import {
  createPortfolioDb,
  XQ_DB_SQLSTATE,
  isAppendOnlySqlState,
  isArchivedAssetSqlState,
} from "@experiencequality/xq-db-portfolio-kysely";

const pool = new Pool({
  host: "localhost",
  port: 5432,
  database: "xq",
  user: "portfolio_app",
  password: "portfolio_app_test",
});

const db = createPortfolioDb(pool);

try {
  const rows = await db
    .selectFrom("portfolio.asset")
    .select(["id", "units"])
    .limit(10)
    .execute();

  // numeric(38,18) columns are string — never compare to number without a decimal library.
  for (const row of rows) {
    if (typeof row.units !== "string") throw new Error("expected string units");
  }
} catch (err: unknown) {
  const code =
    err && typeof err === "object" && "code" in err
      ? String((err as { code: unknown }).code)
      : undefined;
  if (code && isAppendOnlySqlState(code)) {
    // History table UPDATE/DELETE — SQLSTATE 55000
  }
  if (code && isArchivedAssetSqlState(code)) {
    // Archived asset write — SQLSTATE XQ001
  }
  throw err;
} finally {
  await db.destroy();
}
```

Table keys are **schema-qualified** (`"portfolio.asset"`), so queries resolve correctly even when `search_path` is not `portfolio`.

## Type rules

| Postgres | TypeScript |
|----------|------------|
| `numeric(38,18)` | `string` |
| `timestamptz(3)` | `Date` (via `pg`) |
| `uuid` | `string` |
| `unit_transaction.direction` | `'ADD' \| 'SUBTRACT'` |
| `unit_transaction.signed_units` | not settable on insert/update (generated column) |

## Database rules (not enforced by types)

- `unit_transaction`, `asset_price`, and `fx_rate` are **append-only**: `UPDATE`, `DELETE`, and `TRUNCATE` raise SQLSTATE **`55000`** (`XQ_DB_SQLSTATE.APPEND_ONLY`).
- Inserts into `unit_transaction` or `asset_price` for an **archived** asset raise SQLSTATE **`XQ001`** (`XQ_DB_SQLSTATE.ARCHIVED_ASSET`).

Catch these on `error.code` from `pg` (see example above).

## Pins

`xqDbPins` on the package records the publish’s minimum Flyway version and GHCR image SHA (`ghcr.io/experiencequality/xq-db-postgres:18.7-<sha>`). Use the SHA tag in Testcontainers or CI for reproducible schema. Connection settings for the test image: [`how_to_use.md`](how_to_use.md) (Test image / portfolio).
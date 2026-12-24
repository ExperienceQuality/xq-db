/**
 * Live smoke test against xq-db-ci (portfolio_app). Run after `npm run build`.
 */
import { execSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { Pool } from "pg";

import {
  XQ_DB_SQLSTATE,
  createPortfolioDb,
  isAppendOnlySqlState,
  isArchivedAssetSqlState,
} from "../dist/index.js";

const JDBC = {
  host: "127.0.0.1",
  port: 5432,
  database: "xq",
  user: "portfolio_app",
  password: "portfolio_app_test",
};

function fail(message) {
  console.error(`smoke: FAIL ${message}`);
  process.exit(1);
}

function assert(condition, message) {
  if (!condition) fail(message);
}

function pgCode(err) {
  if (err && typeof err === "object" && "code" in err && err.code != null) {
    return String(err.code);
  }
  return undefined;
}

function assertAppendOnly(err, label) {
  const code = pgCode(err);
  assert(code === XQ_DB_SQLSTATE.APPEND_ONLY, `${label}: expected SQLSTATE ${XQ_DB_SQLSTATE.APPEND_ONLY}, got ${code ?? err}`);
  assert(isAppendOnlySqlState(code), `${label}: isAppendOnlySqlState guard failed`);
}

function assertArchivedAsset(err, label) {
  const code = pgCode(err);
  assert(code === XQ_DB_SQLSTATE.ARCHIVED_ASSET, `${label}: expected SQLSTATE ${XQ_DB_SQLSTATE.ARCHIVED_ASSET}, got ${code ?? err}`);
  assert(isArchivedAssetSqlState(code), `${label}: isArchivedAssetSqlState guard failed`);
}

async function main() {
  const pool = new Pool(JDBC);
  const db = createPortfolioDb(pool);

  try {
    const ownerId = `smoke-${Date.now()}`;
    const suffix = String(Date.now());

    const asset = await db
      .insertInto("portfolio.asset")
      .values({
        owner_id: ownerId,
        code: `SMK${suffix}`.slice(0, 32),
        name: "Smoke asset",
        asset_type: "STOCK",
        currency: "USD",
      })
      .returning("id")
      .executeTakeFirstOrThrow();

    const rateStr = "12345678901234567890.123456789012345678";
    const fxEffective = new Date("2020-06-15T12:34:56.789Z");

    await db
      .insertInto("portfolio.fx_rate")
      .values({
        owner_id: ownerId,
        from_currency: "USD",
        to_currency: "EUR",
        effective_at: fxEffective,
        rate: rateStr,
      })
      .execute();

    const fxRow = await db
      .selectFrom("portfolio.fx_rate")
      .select(["rate", "effective_at"])
      .where("owner_id", "=", ownerId)
      .where("from_currency", "=", "USD")
      .where("to_currency", "=", "EUR")
      .where("effective_at", "=", fxEffective)
      .executeTakeFirstOrThrow();

    assert(typeof fxRow.rate === "string", "numeric rate must be string");
    assert(fxRow.rate === rateStr, `numeric precision: expected ${rateStr}, got ${fxRow.rate}`);
    assert(fxRow.effective_at instanceof Date, "timestamptz effective_at must be Date");

    const occurredAt = new Date("2021-03-01T08:00:00.123Z");
    await db
      .insertInto("portfolio.unit_transaction")
      .values({
        asset_id: asset.id,
        direction: "ADD",
        units: "1",
        occurred_at: occurredAt,
      })
      .execute();

    const txRow = await db
      .selectFrom("portfolio.unit_transaction")
      .select("occurred_at")
      .where("asset_id", "=", asset.id)
      .where("occurred_at", "=", occurredAt)
      .executeTakeFirstOrThrow();

    assert(txRow.occurred_at instanceof Date, "timestamptz occurred_at must be Date");

    const priceEffective = new Date("2020-01-02T00:00:00.000Z");
    await db
      .insertInto("portfolio.asset_price")
      .values({
        asset_id: asset.id,
        effective_at: priceEffective,
        price: "1",
      })
      .execute();

    try {
      await db
        .updateTable("portfolio.unit_transaction")
        .set({ recorded_at: new Date() })
        .where("asset_id", "=", asset.id)
        .execute();
      fail("unit_transaction UPDATE should raise append-only SQLSTATE");
    } catch (err) {
      assertAppendOnly(err, "unit_transaction UPDATE");
    }

    try {
      await db.deleteFrom("portfolio.unit_transaction").where("asset_id", "=", asset.id).execute();
      fail("unit_transaction DELETE should raise append-only SQLSTATE");
    } catch (err) {
      assertAppendOnly(err, "unit_transaction DELETE");
    }

    try {
      await db
        .updateTable("portfolio.asset_price")
        .set({ price: "2" })
        .where("asset_id", "=", asset.id)
        .execute();
      fail("asset_price UPDATE should raise append-only SQLSTATE");
    } catch (err) {
      assertAppendOnly(err, "asset_price UPDATE");
    }

    try {
      await db.deleteFrom("portfolio.asset_price").where("asset_id", "=", asset.id).execute();
      fail("asset_price DELETE should raise append-only SQLSTATE");
    } catch (err) {
      assertAppendOnly(err, "asset_price DELETE");
    }

    try {
      await db
        .updateTable("portfolio.fx_rate")
        .set({ rate: "1.2" })
        .where("owner_id", "=", ownerId)
        .execute();
      fail("fx_rate UPDATE should raise append-only SQLSTATE");
    } catch (err) {
      assertAppendOnly(err, "fx_rate UPDATE");
    }

    try {
      await db.deleteFrom("portfolio.fx_rate").where("owner_id", "=", ownerId).execute();
      fail("fx_rate DELETE should raise append-only SQLSTATE");
    } catch (err) {
      assertAppendOnly(err, "fx_rate DELETE");
    }

    await db
      .updateTable("portfolio.asset")
      .set({ archived_at: new Date() })
      .where("id", "=", asset.id)
      .execute();

    try {
      await db
        .insertInto("portfolio.unit_transaction")
        .values({
          asset_id: asset.id,
          direction: "ADD",
          units: "1",
          occurred_at: new Date(),
        })
        .execute();
      fail("unit_transaction on archived asset should raise XQ001");
    } catch (err) {
      assertArchivedAsset(err, "archived unit_transaction");
    }

    try {
      await db
        .insertInto("portfolio.asset_price")
        .values({
          asset_id: asset.id,
          effective_at: new Date("2022-01-01T00:00:00.000Z"),
          price: "2",
        })
        .execute();
      fail("asset_price on archived asset should raise XQ001");
    } catch (err) {
      assertArchivedAsset(err, "archived asset_price");
    }

    const publicPool = new Pool({
      ...JDBC,
      options: "-c search_path=public",
    });
    const publicDb = createPortfolioDb(publicPool);
    try {
      await publicDb.selectFrom("portfolio.asset").select("id").limit(1).execute();
    } finally {
      await publicDb.destroy();
    }

    const pkgRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
    const ls = execSync("npm ls kysely", { cwd: pkgRoot, encoding: "utf8" });
    const versions = [];
    for (const line of ls.split("\n")) {
      if (line.includes("portfolio-kysely@") || line.includes("kysely-codegen@")) {
        continue;
      }
      const match = line.match(/kysely@([0-9]+\.[0-9]+\.[0-9]+)/);
      if (match) versions.push(match[1]);
    }
    const unique = new Set(versions);
    assert(
      unique.size === 1,
      `npm ls kysely must resolve to one kysely version, got ${[...unique].join(", ")}:\n${ls}`,
    );

    console.log("smoke: PASS");
  } finally {
    await db.destroy();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
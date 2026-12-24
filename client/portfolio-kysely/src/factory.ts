import { Kysely, PostgresDialect } from "kysely";
import type { Pool } from "pg";

import type { DB } from "./generated/db.types.js";

export function createPortfolioDb(pool: Pool): Kysely<DB> {
  return new Kysely<DB>({
    dialect: new PostgresDialect({ pool }),
  });
}
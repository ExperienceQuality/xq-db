export const XQ_DB_SQLSTATE = {
  APPEND_ONLY: "55000",
  ARCHIVED_ASSET: "XQ001",
} as const;

export type XqDbSqlState =
  (typeof XQ_DB_SQLSTATE)[keyof typeof XQ_DB_SQLSTATE];

export function isAppendOnlySqlState(
  code: string,
): code is typeof XQ_DB_SQLSTATE.APPEND_ONLY {
  return code === XQ_DB_SQLSTATE.APPEND_ONLY;
}

export function isArchivedAssetSqlState(
  code: string,
): code is typeof XQ_DB_SQLSTATE.ARCHIVED_ASSET {
  return code === XQ_DB_SQLSTATE.ARCHIVED_ASSET;
}
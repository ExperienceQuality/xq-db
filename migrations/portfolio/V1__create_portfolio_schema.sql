-- xq-db: migrations/portfolio/V1__create_portfolio_schema.sql
-- Schema "portfolio" is created by guard/portfolio.sql, never here (lint-migrations.sh).

create table portfolio.asset (
    id          uuid primary key default uuidv7(),          -- PG 18 built-in
    owner_id    varchar(255) not null,                      -- JWT sub
    code        varchar(32)  not null,
    name        varchar(120) not null,
    asset_type  varchar(32)  not null,
    currency    varchar(6)   not null,
    units       numeric(38, 18) not null default 0,         -- maintained by trigger only
    archived_at timestamptz(3),
    created_at  timestamptz(3) not null default now(),
    updated_at  timestamptz(3) not null default now(),
    constraint asset_owner_not_blank    check (length(btrim(owner_id)) > 0),
    constraint asset_code_normalized    check (code ~ '^\S(.*\S)?$' and code = upper(code)),
    constraint asset_name_normalized    check (name ~ '^\S(.*\S)?$'),
    constraint asset_type_slug          check (asset_type ~ '^[A-Z][A-Z0-9_]{0,31}$'),
    constraint asset_currency_code      check (currency ~ '^[A-Z]{3,6}$'),
    constraint asset_units_non_negative check (units >= 0)
);

-- Asset code unique per owner (among active assets); also the summary's owner index.
create unique index asset_owner_code_active_uq
    on portfolio.asset (owner_id, code) where archived_at is null;

create table portfolio.asset_price (
    asset_id     uuid not null references portfolio.asset (id) on delete restrict,
    effective_at timestamptz(3) not null,
    price        numeric(38, 18) not null,
    recorded_at  timestamptz(3) not null default now(),
    constraint asset_price_pk           primary key (asset_id, effective_at),
    constraint asset_price_non_negative check (price >= 0)
);

create table portfolio.fx_rate (
    owner_id      varchar(255) not null,
    from_currency varchar(6)   not null,
    to_currency   varchar(6)   not null,
    effective_at  timestamptz(3) not null,
    rate          numeric(38, 18) not null,
    recorded_at   timestamptz(3) not null default now(),
    constraint fx_rate_pk            primary key (owner_id, from_currency, to_currency, effective_at),
    constraint fx_rate_positive      check (rate > 0),
    constraint fx_rate_distinct_pair check (from_currency <> to_currency),
    constraint fx_rate_from_code     check (from_currency ~ '^[A-Z]{3,6}$'),
    constraint fx_rate_to_code       check (to_currency ~ '^[A-Z]{3,6}$')
);

create table portfolio.unit_transaction (
    id           uuid primary key default uuidv7(),       -- client may supply (idempotency, like the app)
    asset_id     uuid not null references portfolio.asset (id) on delete restrict,
    direction    varchar(8) not null,
    units        numeric(38, 18) not null,
    signed_units numeric(38, 18) generated always as
                 (case direction when 'ADD' then units else -units end) stored,  -- PG 18 defaults to VIRTUAL
    occurred_at  timestamptz(3) not null,
    recorded_at  timestamptz(3) not null default now(),
    constraint unit_transaction_direction      check (direction in ('ADD', 'SUBTRACT')),
    constraint unit_transaction_units_positive check (units > 0)
);

create index unit_transaction_asset_occurred_idx
    on portfolio.unit_transaction (asset_id, occurred_at desc, id);

-- Never-negative balance: the UPDATE row-locks the asset, so concurrent inserts for one
-- asset serialize; the loser re-reads the committed balance and fails asset_units_non_negative.
create function portfolio.apply_unit_transaction() returns trigger
    language plpgsql as $$
begin
    update portfolio.asset
       set units = units + new.signed_units,
           updated_at = now()
     where id = new.asset_id;
    return null;
end
$$;

create trigger unit_transaction_apply
    after insert on portfolio.unit_transaction
    for each row execute function portfolio.apply_unit_transaction();

-- Append-only, even for roles that bypass grants.
create function portfolio.reject_history_change() returns trigger
    language plpgsql as $$
begin
    raise exception '% is append-only', tg_table_name using errcode = '55000';
end
$$;

create trigger unit_transaction_append_only
    before update or delete on portfolio.unit_transaction
    for each row execute function portfolio.reject_history_change();

create trigger unit_transaction_no_truncate
    before truncate on portfolio.unit_transaction
    for each statement execute function portfolio.reject_history_change();

-- Decided 2026-12-14 (1): a price or FX rate is corrected by a new row with a fresh
-- effective_at. The PKs reject a duplicate effective_at; these triggers reject edits.
create trigger asset_price_append_only
    before update or delete on portfolio.asset_price
    for each row execute function portfolio.reject_history_change();

create trigger asset_price_no_truncate
    before truncate on portfolio.asset_price
    for each statement execute function portfolio.reject_history_change();

create trigger fx_rate_append_only
    before update or delete on portfolio.fx_rate
    for each row execute function portfolio.reject_history_change();

create trigger fx_rate_no_truncate
    before truncate on portfolio.fx_rate
    for each statement execute function portfolio.reject_history_change();

-- Decided 2026-12-14 (3): no new unit_transaction or asset_price rows on an archived asset.
-- FOR NO KEY UPDATE waits for an in-flight archive, re-reads the committed row and holds the
-- lock until commit, so an archive cannot land between this check and the insert. It is the
-- same lock the apply trigger's UPDATE takes, so two concurrent inserts cannot deadlock on a
-- share-to-exclusive upgrade (FOR SHARE would risk that).
create function portfolio.reject_archived_asset_write() returns trigger
    language plpgsql as $$
declare
    archived timestamptz;
begin
    select a.archived_at into archived
      from portfolio.asset a
     where a.id = new.asset_id
       for no key update;
    if archived is not null then
        raise exception 'asset % is archived; no new rows in %', new.asset_id, tg_table_name
            using errcode = 'XQ001';
    end if;
    return new;  -- an unknown asset_id falls through to the FK check (23503)
end
$$;

create trigger unit_transaction_reject_archived
    before insert on portfolio.unit_transaction
    for each row execute function portfolio.reject_archived_asset_write();

create trigger asset_price_reject_archived
    before insert on portfolio.asset_price
    for each row execute function portfolio.reject_archived_asset_write();
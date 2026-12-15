do $$
begin
  if current_user <> 'portfolio_migrator' then
    raise exception 'guard/portfolio.sql must run as portfolio_migrator, not %', current_user;
  end if;
end $$;

create schema if not exists portfolio;

do $$
begin
  if (select nspowner::regrole::text from pg_namespace where nspname = 'portfolio') <> 'portfolio_migrator' then
    raise exception 'schema portfolio exists but is not owned by portfolio_migrator';
  end if;
end $$;

revoke all on schema portfolio from public;
grant usage on schema portfolio to portfolio_app;
grant select, insert, update, delete on all tables in schema portfolio to portfolio_app;
grant usage, select on all sequences in schema portfolio to portfolio_app;
alter default privileges in schema portfolio grant select, insert, update, delete on tables to portfolio_app;
alter default privileges in schema portfolio grant usage, select on sequences to portfolio_app;

-- F2: the app role may read, never write, its Flyway history.
do $$
begin
  if to_regclass('portfolio.flyway_schema_history') is not null then
    execute 'revoke insert, update, delete, truncate on portfolio.flyway_schema_history from portfolio_app';
    execute 'grant select on portfolio.flyway_schema_history to portfolio_app';
  end if;
end $$;
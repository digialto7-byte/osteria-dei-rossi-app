-- SP5 test 8 (platform plan §4.1 last rule, §10a SP5; docs/plans/2026-12-03-sp5-entitlements.md §2): tenant data outside public. pgTAP 001 covers public only;
-- this covers every other schema (Supabase's own schemas aside). Every table there with a tenant_id column is in the named list below, has RLS on, a
-- non-null tenant_id, and no privilege at all for anon or authenticated. A new such table not in the list fails here until it is added on purpose.
begin;
create extension if not exists pgtap with schema extensions;
select plan(5);

create temp table expected (name text primary key) on commit drop;
insert into expected values
  ('app.alert_refusal'), ('app.connector_booking_nonce'), ('app.connector_call'), ('app.connector_context'), ('app.connector_write_pending'),
  ('app.demo_purge_log'), ('app.demo_state'), ('app.entitlement_observation'), ('app.mfa_failure'), ('app.reservation_throttle'),
  ('app.session_tenant'), ('platform.audit_event');

create temp view found as
  select n.nspname || '.' || c.relname as name, c.oid
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    join pg_attribute a on a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped
   where c.relkind in ('r', 'p')
     and n.nspname not in ('public', 'pg_catalog', 'information_schema', 'auth', 'storage', 'extensions', 'cron', 'net', 'vault', 'realtime',
                           'supabase_functions', 'supabase_migrations', 'graphql', 'graphql_public', 'pgsodium', 'pgsodium_masks', 'pgbouncer')
     and n.nspname not like 'pg\_%';

select set_eq($$ select name from found $$, $$ select name from expected $$,
  'the tables with a tenant_id outside public are exactly the named list (a new one fails until it is added on purpose)');
select is_empty($$ select name from found f join pg_class c on c.oid = f.oid where not c.relrowsecurity $$, 'each has RLS on');
-- platform.audit_event keeps a nullable tenant_id on purpose (SP3: console and script rows that concern no tenant); every other one is not null.
select is_empty($$ select f.name from found f join pg_attribute a on a.attrelid = f.oid and a.attname = 'tenant_id'
                    where not a.attnotnull and f.name <> 'platform.audit_event' $$,
  'each has a non-null tenant_id (platform.audit_event excepted on purpose: rows about no tenant)');
select is_empty($$ select f.name, r, p from found f, unnest(array['anon', 'authenticated']) r,
                         unnest(array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger']) p
                    where has_table_privilege(r, f.oid, p) $$,
  'anon and authenticated hold no privilege on any of them');
select is((select count(*)::int from found where name = 'app.entitlement_observation'), 1, 'the SP5 observation log is one of them');

select * from finish();
rollback;

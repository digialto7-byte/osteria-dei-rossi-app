-- M0 acceptance test 2: every table in `public` has RLS enabled, a tenant_id column and at least
-- one policy. New tables in later milestones are covered automatically.
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select isnt_empty(
  $$ select 1 from pg_tables where schemaname = 'public' $$,
  'public has tables to check'
);

select is_empty(
  $$ select c.relname::text
       from pg_class c
       join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p') and not c.relrowsecurity $$,
  'every public table has row level security enabled'
);

select is_empty(
  $$ select t.tablename::text
       from pg_tables t
      where t.schemaname = 'public'
        and not exists (
          select 1 from information_schema.columns col
           where col.table_schema = 'public'
             and col.table_name = t.tablename
             and col.column_name = 'tenant_id'
             and col.is_nullable = 'NO'
        ) $$,
  'every public table has a non-null tenant_id column'
);

select is_empty(
  $$ select t.tablename::text
       from pg_tables t
      where t.schemaname = 'public'
        -- M20: applied_op is the one table with RLS on and NO policy by design (default deny): no API role reads it, only the
        -- apply_op definer does (pgTAP 208 pins the missing policy and the missing grants).
        and t.tablename <> 'applied_op'
        -- MCP connector PR 1 (step 4): connector_grant has RLS on and no policy yet, on purpose: no API role reads it (pgTAP 449 pins the missing
        -- grants), only the definer procedures do. PR 2 (step 6) gives the access-token hook its select policy; this exception then goes.
        and t.tablename <> 'connector_grant'
        -- Web push (ADR-051), on purpose: the outbox and its deliveries have RLS on and no policy (default deny). No API role reads them; only the
        -- definer trigger, claim and finish do (pgTAP 459 pins the missing grants).
        and t.tablename not in ('push_outbox', 'push_delivery')
        and not exists (
          select 1 from pg_policies p
           where p.schemaname = 'public' and p.tablename = t.tablename
        ) $$,
  'every public table has at least one policy (applied_op, deliberately policy-free, and connector_grant until MCP PR 2, excepted)'
);

select is_empty(
  $$ select c.relname::text
       from pg_class c
       join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and exists (
          select 1 from unnest(array['authenticated', 'service_role']) api_role
           where has_table_privilege(api_role, c.oid, 'delete')
              or has_table_privilege(api_role, c.oid, 'truncate')
        ) $$,
  'no public table can be deleted from or truncated by authenticated or service_role'
);

select is_empty(
  $$ select c.relname::text
       from pg_class c
       join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm')
        and (has_table_privilege('anon', c.oid, 'select, insert, update, delete, truncate')
             or has_any_column_privilege('anon', c.oid, 'select, insert, update')) $$,
  'anon has no privilege on any public table or view'
);

select * from finish();
rollback;

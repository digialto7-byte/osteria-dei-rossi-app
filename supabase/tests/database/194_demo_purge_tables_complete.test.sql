-- Demo data step 4 (ADR-018, plan §3.9): app.demo_purge_tables() lists every public table that has a tenant_id column, once,
-- and nothing else. A milestone that adds a tenant table must add it to the list (in delete order, in a migration of its own);
-- until then this test fails, and so does a purge (a foreign key from the new table to the tenant or its users).
begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

select is_empty(
  $$ select c.table_name::text
       from information_schema.columns c
       join pg_tables t on t.schemaname = c.table_schema and t.tablename = c.table_name
      where c.table_schema = 'public' and c.column_name = 'tenant_id'
        and c.table_name <> all (app.demo_purge_tables())
        -- SP1 (2026-11-18, ADR-018 note): tenant configuration tables are not operational data; a purge keeps them (pgTAP 193 asserts it) and
        -- begin_demo_data must still accept a tenant that has them. An exact list: a new table is NOT exempt unless it is named here on purpose.
        -- MCP connector PR 1 (steps 3 and 4), on purpose: the connector switch and the consent grants are the venue's settings and consents, not
        -- operational data; a demo purge keeps them (the grants stay revocable and their audit trail of record is the grant row itself).
        and c.table_name not in ('tenant_vat_rate', 'tenant_close_code', 'tenant_connector_event', 'connector_grant') $$,
  'every public table with a tenant_id column is in the purge list, but the tenant configuration tables (exact list: tenant_vat_rate, tenant_close_code, and the MCP connector''s tenant_connector_event and connector_grant)');

select is_empty(
  $$ select n::text from unnest(app.demo_purge_tables()) n
      where not exists (select 1 from information_schema.columns c
                         where c.table_schema = 'public' and c.table_name = n and c.column_name = 'tenant_id') $$,
  'every name in the list is a public table with a tenant_id column');

select is((select count(*)::int from unnest(app.demo_purge_tables())), (select count(distinct n)::int from unnest(app.demo_purge_tables()) n), 'the list has no duplicates');

select is((select array_agg(c.table_name::text order by c.table_name) from information_schema.columns c
            where c.table_schema = 'app' and c.column_name = 'tenant_id'),
          -- re-pinned on purpose by SP2 (review of PR 2, lead-approved; was alert_refusal, demo_purge_log, demo_state, mfa_failure, reservation_throttle)
          array['alert_refusal', 'demo_purge_log', 'demo_state', 'mfa_failure', 'reservation_throttle', 'session_tenant'], 'the only tables in schema app with a tenant_id are alert_refusal and demo_state (both purged), demo_purge_log (the record of every purge) reservation_throttle (daily abuse hashes: no foreign key points at it, the retention job deletes it), mfa_failure (P2-1 wrong second-factor codes: it points at the users with on delete cascade, so a purge clears it, and the 30-day retention job deletes the rest) and session_tenant (SP2 per-session venue choice: on delete cascade from its membership, so a purge clears the demo users'' rows, pgTAP 434; the 31-day auth purge deletes the rest)');

select is((select array_agg(c.table_name::text order by c.table_name) from information_schema.columns c
            -- re-pinned on purpose by SP2 (review of PR 2, lead-approved; was: session_tenant not in this list): session_tenant is cleared by the cascade
            where c.table_schema = 'app' and c.column_name = 'tenant_id' and c.table_name not in ('demo_purge_log', 'demo_state', 'mfa_failure', 'reservation_throttle', 'session_tenant')),
          array['alert_refusal'], 'and the counts and the purge treat alert_refusal as the one extra table (demo_state is deleted by the purge itself)');

select is(app.demo_tenant_counts('00000000-0000-0000-0000-000000000000') ? 'alert_refusal', true, 'demo_tenant_counts covers alert_refusal');
select is((select count(*)::int from jsonb_object_keys(app.demo_tenant_counts('00000000-0000-0000-0000-000000000000'))),
          cardinality(app.demo_purge_tables()) + 1, 'and every listed table, nothing more');

select * from finish();
rollback;

-- Migration 20261212100000_extraction_credit_note_and_error_detail.sql: the schema_invalid detail in
-- extraction_error, the credit_note gate flag and its approval blocker, and the competence month (fixed costs of that month,
-- set by owner/admin in review or after approval, audited). Fake data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(22);
set local timezone = 'UTC';

insert into public.tenant (id, name, vat_number) values
  ('11111111-1111-4111-8111-111111111111', 'Osteria Demo A', 'IT00000000000');
insert into public.supplier (id, tenant_id, name, vat_number, payment_terms_days) values
  ('5a000000-0000-4000-8000-00000000005a', '11111111-1111-4111-8111-111111111111',
   'Fornitore Demo Srl', 'IT12345678903', 30);
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status,
    supplier_vat, supplier_name, number_raw, invoice_date, due_date, net_total, vat_total, gross_total,
    supplier_id, gate_flags)
  values ('a1000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/2026/a1000000-0000-4000-8000-0000000000a1.pdf',
   'application/pdf', 1000, 'review', 'IT12345678903', 'Fornitore Demo Srl', 'NC 1', '1998-09-29',
   '1998-10-31', 0, 0, 0, '5a000000-0000-4000-8000-00000000005a', '{}');

-- extraction_error: the plain codes and schema_invalid:<path=code,...>.
select lives_ok($$ update public.invoice set extraction_error = 'schema_invalid'
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, 'plain schema_invalid is still accepted');
select lives_ok($$ update public.invoice
    set extraction_error = 'schema_invalid:lines.0.line_amount=negative_not_credit_note,root=unrecognized_keys'
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, 'schema_invalid with a path=code detail is accepted');
select throws_ok($$ update public.invoice set extraction_error = 'schema_invalid:Fornitore Rossi'
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, '23514', null,
  'a detail with spaces or capitals (document text) is refused');
select throws_ok($$ update public.invoice set extraction_error = 'schema_invalid:' || repeat('a', 201)
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, '23514', null,
  'a detail over 200 characters is refused');
select throws_ok($$ update public.invoice set extraction_error = 'refused:x'
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, '23514', null,
  'only schema_invalid carries a detail');
select throws_ok($$ update public.invoice set extraction_error = 'foo'
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, '23514', null,
  'an unknown code is still refused');

-- gate flag credit_note and the approval blocker.
select lives_ok($$ update public.invoice
    set extraction_error = null, gate_flags = '{credit_note,low_confidence}'
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, 'credit_note is an accepted gate flag');
select throws_ok($$ update public.invoice set gate_flags = '{foo}'
    where id = 'a1000000-0000-4000-8000-0000000000a1' $$, '23514', null,
  'an unknown gate flag is still refused');
select ok(app.approval_blockers('a1000000-0000-4000-8000-0000000000a1', null)
    @> '[{"code": "credit_note_unsupported"}]'::jsonb,
  'a credit note is blocked with credit_note_unsupported');
update public.invoice set gate_flags = '{}' where id = 'a1000000-0000-4000-8000-0000000000a1';
select ok(not app.approval_blockers('a1000000-0000-4000-8000-0000000000a1', null)
    @> '[{"code": "credit_note_unsupported"}]'::jsonb,
  'without the flag there is no credit_note_unsupported blocker');

-- Competence month.
insert into auth.users (id, email) values
  ('a0000000-0000-4000-8000-00000000000a', 'owner-a@example.test'),
  ('a0000000-0000-4000-8000-00000000000c', 'chef-a@example.test');
insert into public.app_user (id, tenant_id, auth_id, role, display_name) values
  ('a1000000-0000-4000-8000-00000000000a', '11111111-1111-4111-8111-111111111111',
   'a0000000-0000-4000-8000-00000000000a', 'owner', 'Titolare Demo'),
  ('a1000000-0000-4000-8000-00000000000c', '11111111-1111-4111-8111-111111111111',
   'a0000000-0000-4000-8000-00000000000c', 'chef', 'Cuoco Demo');
insert into public.cost_centre (id, tenant_id, name, created_by) values
  ('cc000000-0000-4000-8000-0000000000c1', '11111111-1111-4111-8111-111111111111', 'Utenze',
   'a1000000-0000-4000-8000-00000000000a');
-- An approved electricity bill dated 2026-12-09: one non-stock line of 100.00, net_total 100.00.
insert into public.invoice (id, tenant_id, file_path, file_mime, file_size_bytes, status, invoice_date, net_total)
  values ('a2000000-0000-4000-8000-0000000000a2', '11111111-1111-4111-8111-111111111111',
   '11111111-1111-4111-8111-111111111111/2026/a2000000-0000-4000-8000-0000000000a2.pdf', 'application/pdf', 1000,
   'approved', '2026-12-09', 100.00);
insert into public.invoice_line (tenant_id, invoice_id, position, raw_description, qty, line_amount, is_stock, cost_centre_id,
    field_confidence, extracted)
  values ('11111111-1111-4111-8111-111111111111', 'a2000000-0000-4000-8000-0000000000a2', 1, 'Fornitura energia', 1, 100.00,
   false, 'cc000000-0000-4000-8000-0000000000c1', '{}', '{}');

create function pg_temp.month_net(p_month date) returns numeric language sql as $$
  select coalesce(sum(x.net_eur), 0)
    from app.fixed_cost_centres('11111111-1111-4111-8111-111111111111', p_month) x
$$;
create function pg_temp.act_as(auth_id uuid, app_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', auth_id, 'role', 'authenticated', 'tenant_id', '11111111-1111-4111-8111-111111111111',
    'app_role', app_role, 'aal', 'aal1')::text, true)
$$;
create function pg_temp.set_month(p_invoice uuid, p_month date) returns text language plpgsql as $$
declare
  state text;
  msg text;
begin
  perform public.set_invoice_competence_month(p_invoice, p_month);
  return 'ok';
exception when others then
  get stacked diagnostics state = returned_sqlstate, msg = message_text;
  return state || ' ' || msg;
end
$$;

select is(pg_temp.month_net('2026-12-01'), 100.00, 'without a competence month the bill counts in its invoice month');
select throws_ok($$ update public.invoice set competence_month = '2026-11-15'
    where id = 'a2000000-0000-4000-8000-0000000000a2' $$, '23514', null,
  'a competence month must be the first day of a month');

select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a', 'owner');
select is(pg_temp.set_month('a2000000-0000-4000-8000-0000000000a2', '2026-11-01'), 'ok',
  'the owner sets the competence month of an approved invoice');
select is(pg_temp.month_net('2026-11-01'), 100.00, 'a bill dated 2026-12-09 with competence month 2026-11 counts in November');
select is(pg_temp.month_net('2026-12-01'), 0::numeric, '... and not in December');
select is((select count(*) from public.audit_event where entity_id = 'a2000000-0000-4000-8000-0000000000a2'
             and action = 'invoice.competence_month_set'
             and before = '{"competence_month": null}' and after = '{"competence_month": "2026-11-01"}'), 1::bigint,
  'the change is audited with before and after');
select is(pg_temp.set_month('a2000000-0000-4000-8000-0000000000a2', '2026-11-01'), 'ok', 'setting the same month again is allowed');
select is((select count(*) from public.audit_event where entity_id = 'a2000000-0000-4000-8000-0000000000a2'), 1::bigint,
  '... and writes no second audit event');
select is(pg_temp.set_month('a2000000-0000-4000-8000-0000000000a2', '2026-11-02'), 'P0001 invalid_request',
  'a day other than the first is refused');
select is(pg_temp.set_month('a1000000-0000-4000-8000-0000000000a1', '2026-11-01'), 'ok',
  'an invoice in review can be set too');
update public.invoice set status = 'rejected' where id = 'a1000000-0000-4000-8000-0000000000a1';
select is(pg_temp.set_month('a1000000-0000-4000-8000-0000000000a1', null), 'P0001 invoice_not_in_review',
  'a rejected invoice is refused');
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000c', 'chef');
select is(pg_temp.set_month('a2000000-0000-4000-8000-0000000000a2', null), '42501 insufficient_privilege',
  'a chef cannot set it');

select * from finish();
rollback;

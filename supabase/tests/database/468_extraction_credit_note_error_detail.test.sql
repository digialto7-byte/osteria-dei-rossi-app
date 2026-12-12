-- Migration 20261212100000_extraction_credit_note_and_error_detail.sql: the schema_invalid detail in
-- extraction_error, the credit_note gate flag and its approval blocker.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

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

select * from finish();
rollback;

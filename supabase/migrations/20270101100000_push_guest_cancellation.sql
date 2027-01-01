-- Web push when a guest cancels (ADR-051, amended 2027-01-01; founder 2027-01-01). The public cancel link is the only writer of the event cancelled_by_customer
-- (app.cancel_reservation_at, never a person of the venue: a decline, a no-show and the jobs have their own kinds), so the existing trigger enqueues on it too:
--   reservation.cancelled           the guest cancelled a confirmed booking
--   reservation.request_cancelled   the guest withdrew a request nobody had confirmed yet
-- The event carries no previous status and the booking already reads cancelled, so the history decides: an 'accepted' or 'created_by_staff' event means confirmed.
-- Payload, recipients, claim, retries and the SP5 skip are those of the other kinds (app.push_claim_at is untouched); the cancel RPC and its answer do not change.
alter table public.push_outbox drop constraint push_outbox_kind_check;
alter table public.push_outbox add constraint push_outbox_kind_check
  check (kind in ('reservation.request', 'reservation.new', 'reservation.cancelled', 'reservation.request_cancelled'));

-- From 20261209100000_web_push.sql (its only definition): the kind is worked out first, cancelled_by_customer is accepted; the rest is unchanged. Grants are kept.
create or replace function app.push_enqueue_reservation() returns trigger
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_exclude uuid := new.created_by;
  v_kind text;
  v_date date;
  v_outbox uuid;
begin
  if new.kind not in ('requested', 'created_by_staff', 'cancelled_by_customer') then
    return null;
  end if;
  if not exists (
       select 1 from public.push_subscription s
         join public.app_user u on u.tenant_id = s.tenant_id and u.id = s.app_user_id
        where s.tenant_id = new.tenant_id and u.is_active and u.role in ('owner', 'admin') and s.app_user_id is distinct from v_exclude) then
    return null;
  end if;
  v_kind := case
    when new.kind = 'requested' then 'reservation.request'
    when new.kind = 'created_by_staff' then 'reservation.new'
    when exists (select 1 from public.reservation_event e
                  where e.tenant_id = new.tenant_id and e.reservation_id = new.reservation_id and e.kind in ('accepted', 'created_by_staff')) then 'reservation.cancelled'
    else 'reservation.request_cancelled'
  end;
  select r.business_date into v_date from public.reservation r where r.tenant_id = new.tenant_id and r.id = new.reservation_id;
  insert into public.push_outbox (tenant_id, kind, business_date, exclude_user)
    values (new.tenant_id, v_kind, v_date, v_exclude)
    returning id into v_outbox;
  insert into public.push_delivery (tenant_id, outbox_id, subscription_id)
    select s.tenant_id, v_outbox, s.id
      from public.push_subscription s
      join public.app_user u on u.tenant_id = s.tenant_id and u.id = s.app_user_id
     where s.tenant_id = new.tenant_id and u.is_active and u.role in ('owner', 'admin') and s.app_user_id is distinct from v_exclude;
  return null;
end
$$;

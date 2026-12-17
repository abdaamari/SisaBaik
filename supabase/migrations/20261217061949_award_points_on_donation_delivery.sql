-- Synced with hosted migration 20261217061949_award_points_on_donation_delivery.
-- Prevents point farming via create-then-cancel or short-expiry donations:
-- +10 points are now awarded strictly once when a donation transitions to 'delivered'.

alter table public.donations
  add column if not exists points_awarded_at timestamptz;

-- Backfill pre-existing donations (already rewarded on INSERT under previous rule)
-- so in-flight donations cannot be rewarded twice upon delivery.
update public.donations
set points_awarded_at = created_at
where points_awarded_at is null;

create or replace function private.award_donation_points()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or new.provider_id <> auth.uid()
     or public.current_user_role() is distinct from 'provider'::public.user_role then
    raise exception 'Penyedia tidak valid' using errcode = '42501';
  end if;
  return new;
end;
$$;

create or replace function private.award_donation_points_on_delivery()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Clients cannot forge or clear points_awarded_at directly.
  if new.status is distinct from 'delivered'::public.donation_status
     or old.status = 'delivered'::public.donation_status
     or old.points_awarded_at is not null then
    new.points_awarded_at := old.points_awarded_at;
    return new;
  end if;

  new.points_awarded_at := now();

  update public.profiles
  set points = points + 10
  where id = new.provider_id;

  insert into public.point_transactions (user_id, type, amount, description)
  values (
    new.provider_id,
    'earned'::public.point_transaction_type,
    10,
    'Donasi tersalurkan "' || new.food_name || '"'
  );

  insert into public.notifications (user_id, type, title, message, data)
  values (
    new.provider_id,
    'system'::public.notification_type,
    '+10 poin kebaikan!',
    'Donasi "' || new.food_name || '" telah selesai disalurkan.',
    jsonb_build_object('donation_id', new.id)
  );

  return new;
end;
$$;

create or replace trigger award_donation_points_on_delivery
  before update of status, points_awarded_at on public.donations
  for each row
  execute function private.award_donation_points_on_delivery();

create or replace function private.notify_order_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  target uuid;
  food text;
begin
  if auth.uid() is null or new.partner_id <> auth.uid() then
    raise exception 'Mitra tidak valid' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' and new.status = old.status then return new; end if;
  select d.provider_id, d.food_name into target, food from public.donations d where d.id = new.donation_id;
  insert into public.notifications(user_id, type, title, message, data)
  values (
    target,
    case when tg_op = 'INSERT' then 'donation_claimed'::public.notification_type else 'order_status_changed'::public.notification_type end,
    case when tg_op = 'INSERT' then 'Donasi diklaim' else 'Status pesanan berubah' end,
    food || ': ' || case new.status
      when 'pending' then 'menunggu penjemputan'
      when 'in_transit' then 'sedang dijemput'
      when 'completed' then 'selesai disalurkan'
      else 'dibatalkan'
    end,
    jsonb_build_object('donation_id', new.donation_id, 'order_id', new.id)
  );
  return new;
end;
$$;

notify pgrst, 'reload schema';

-- DRAFT MIGRATION (F-01): Close pickup_code read leak, disable code-free completion, & add brute-force lockout
-- DO NOT APPLY BEFORE COMPLETING THIS DEPLOY CHECKLIST:
--   [ ] 1. Web `src/app/(partner)/partner/dashboard/page.tsx` lines 94-95:
--          Change `.from('orders').select('*', { count: 'exact', head: true })`
--          to     `.from('orders').select('id', { count: 'exact', head: true })`
--          (Otherwise revoking table-level SELECT on `orders` will break `select('*')`!)
--   [ ] 2. Web `src/app/(partner)/partner/orders/page.tsx` line 148:
--          Update the "Selesai" action to prompt for the 4-digit pickup code and call
--          `complete_order_with_code(p_order_id, p_pickup_code)` (matching mobile).
--   [ ] 3. Deploy updated Web & Mobile builds to production BEFORE running this migration.

-- 1) Add brute-force lockout columns for 4-digit pickup code (10,000 keyspace)
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS pickup_code_attempts integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS pickup_code_locked_until timestamptz;

-- 2) Revoke table-level SELECT/INSERT/UPDATE/DELETE on `orders` from anon & authenticated,
--    then grant SELECT ONLY on safe non-secret columns (excluding `pickup_code`, `pickup_code_attempts`, `pickup_code_locked_until`).
--    All mutations on `orders` already go through SECURITY DEFINER RPCs (`claim_donation`, `update_order_status`, `complete_order_with_code`).
REVOKE ALL ON TABLE public.orders FROM anon, authenticated;
GRANT SELECT (id, donation_id, partner_id, status, claimed_at, completed_at)
  ON TABLE public.orders TO authenticated;

-- 3) Block code-free `'completed'` transition in `update_order_status`
CREATE OR REPLACE FUNCTION public.update_order_status(
  p_order_id uuid,
  p_new_status order_status
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_order orders%rowtype;
  v_donation donations%rowtype;
  v_donation_status donation_status;
begin
  if not public.is_verified_partner() then
    raise exception 'Akses ditolak: akun belum terverifikasi.';
  end if;

  if p_new_status = 'completed' then
    raise exception 'Penyelesaian pesanan wajib memasukkan kode serah-terima 4 digit.';
  end if;

  select * into v_order
  from orders
  where id = p_order_id and partner_id = auth.uid()
  for update;

  if not found then
    raise exception 'Akses ditolak: Anda bukan pemilik order ini.';
  end if;

  select * into v_donation from donations where id = v_order.donation_id for update;

  if not (
    (v_order.status = 'pending'    and p_new_status in ('in_transit', 'cancelled')) or
    (v_order.status = 'in_transit' and p_new_status = 'cancelled')
  ) then
    raise exception 'Transisi status tidak valid: % -> %', v_order.status, p_new_status;
  end if;

  update orders
  set status = p_new_status
  where id = p_order_id
  returning * into v_order;

  if p_new_status = 'cancelled' then
    update donations
    set status = case
      when v_donation.expiry_time > now() then 'available'::donation_status
      else 'cancelled'::donation_status
    end
    where id = v_donation.id;
  end if;

  select status into v_donation_status from donations where id = v_donation.id;

  return json_build_object(
    'success', true,
    'order_id', v_order.id,
    'new_status', v_order.status,
    'donation_status', v_donation_status
  );
exception when others then
  return json_build_object('success', false, 'error', sqlerrm);
end;
$function$;

-- 4) Harden `complete_order_with_code` with max 5 failed attempts -> 15-minute cooldown
CREATE OR REPLACE FUNCTION public.complete_order_with_code(
  p_order_id uuid,
  p_pickup_code text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_order orders%rowtype;
  v_donation donations%rowtype;
  v_clean_code text;
  v_attempts int;
begin
  if not public.is_verified_partner() then
    raise exception 'Akses ditolak: akun belum terverifikasi.';
  end if;

  select * into v_order
  from orders
  where id = p_order_id and partner_id = auth.uid()
  for update;

  if not found then
    raise exception 'Akses ditolak: Anda bukan pemilik order ini.';
  end if;

  if v_order.status <> 'in_transit' then
    raise exception 'Pesanan harus berstatus sedang dijemput sebelum diselesaikan.';
  end if;

  if v_order.pickup_code_locked_until is not null and v_order.pickup_code_locked_until > now() then
    raise exception 'Terlalu banyak percobaan kode salah. Coba lagi dalam 15 menit.';
  end if;

  v_clean_code := regexp_replace(coalesce(p_pickup_code, ''), '[^0-9]', '', 'g');
  if length(v_clean_code) <> 4 or v_clean_code <> v_order.pickup_code then
    v_attempts := case
      when v_order.pickup_code_locked_until is not null and v_order.pickup_code_locked_until <= now() then 1
      else coalesce(v_order.pickup_code_attempts, 0) + 1
    end;

    update orders
    set pickup_code_attempts = v_attempts,
        pickup_code_locked_until = case when v_attempts >= 5 then now() + interval '15 minutes' else null end
    where id = p_order_id;

    if v_attempts >= 5 then
      return json_build_object(
        'success', false,
        'error', 'Terlalu banyak percobaan kode salah (5x). Verifikasi dikunci selama 15 menit.'
      );
    end if;

    return json_build_object(
      'success', false,
      'error', 'Kode serah-terima tidak cocok. Pastikan kode 4 digit sesuai dengan yang dimiliki penyedia.'
    );
  end if;

  select * into v_donation from donations where id = v_order.donation_id for update;

  update orders
  set status = 'completed',
      completed_at = now(),
      pickup_code_attempts = 0,
      pickup_code_locked_until = null
  where id = p_order_id
  returning * into v_order;

  update donations
  set status = 'delivered'
  where id = v_donation.id;

  return json_build_object(
    'success', true,
    'order_id', v_order.id,
    'new_status', v_order.status,
    'donation_status', 'delivered'
  );
exception when others then
  return json_build_object('success', false, 'error', sqlerrm);
end;
$function$;

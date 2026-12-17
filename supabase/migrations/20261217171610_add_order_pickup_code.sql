ALTER TABLE public.orders
ADD COLUMN IF NOT EXISTS pickup_code text NOT NULL DEFAULT lpad((floor(random() * 10000))::int::text, 4, '0');

UPDATE public.orders
SET pickup_code = lpad((floor(random() * 10000))::int::text, 4, '0')
WHERE pickup_code IS NULL OR length(trim(pickup_code)) <> 4;

CREATE OR REPLACE FUNCTION public.get_donation_pickup_code(p_donation_id uuid)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_donation donations%rowtype;
  v_order record;
  v_is_admin boolean;
begin
  select * into v_donation from donations where id = p_donation_id;
  if not found then
    return json_build_object('success', false, 'error', 'Donasi tidak ditemukan.');
  end if;

  select exists(
    select 1 from profiles where id = auth.uid() and role = 'admin'
  ) into v_is_admin;

  if v_donation.provider_id <> auth.uid() and not v_is_admin then
    return json_build_object('success', false, 'error', 'Akses ditolak.');
  end if;

  select o.id, o.status, o.pickup_code, o.claimed_at, p.organization_name as partner_name
  into v_order
  from orders o
  left join profiles p on p.id = o.partner_id
  where o.donation_id = p_donation_id
    and o.status in ('pending', 'in_transit')
  order by o.claimed_at desc
  limit 1;

  if not found then
    return json_build_object('success', true, 'has_active_order', false);
  end if;

  return json_build_object(
    'success', true,
    'has_active_order', true,
    'order_id', v_order.id,
    'status', v_order.status,
    'pickup_code', v_order.pickup_code,
    'claimed_at', v_order.claimed_at,
    'partner_name', v_order.partner_name
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.complete_order_with_code(p_order_id uuid, p_pickup_code text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_order orders%rowtype;
  v_donation donations%rowtype;
  v_clean_code text;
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

  v_clean_code := regexp_replace(coalesce(p_pickup_code, ''), '[^0-9]', '', 'g');
  if length(v_clean_code) <> 4 or v_clean_code <> v_order.pickup_code then
    raise exception 'Kode serah-terima tidak cocok. Pastikan kode 4 digit sesuai dengan yang dimiliki penyedia.';
  end if;

  select * into v_donation from donations where id = v_order.donation_id for update;

  update orders
  set status = 'completed',
      completed_at = now()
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

GRANT EXECUTE ON FUNCTION public.get_donation_pickup_code(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_order_with_code(uuid, text) TO authenticated;

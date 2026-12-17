-- Ensures get_donation_pickup_code checks admin role directly against public.profiles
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

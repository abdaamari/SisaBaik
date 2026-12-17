-- Keep a single permanent donation chat room per (provider_id, partner_id) pair
CREATE OR REPLACE FUNCTION public.get_or_create_donation_chat(p_donation_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_provider_id uuid;
  v_provider_name text;
  v_partner_name text;
  v_food_name text;
  v_status public.donation_status;
  v_expiry_time timestamptz;
  v_thread_id uuid;
  v_has_order boolean;
begin
  if auth.uid() is null then raise exception 'Silakan masuk untuk memulai percakapan.'; end if;
  if public.current_user_role() is distinct from 'partner' or not public.is_verified_partner() then
    raise exception 'Hanya mitra terverifikasi yang dapat menghubungi penyedia.';
  end if;

  select d.provider_id, d.food_name, d.status, d.expiry_time, p.organization_name
    into v_provider_id, v_food_name, v_status, v_expiry_time, v_provider_name
  from public.donations d join public.profiles p on p.id = d.provider_id
  where d.id = p_donation_id;
  if not found then raise exception 'Donasi tidak ditemukan.'; end if;

  -- Serialize creation per (provider, partner) pair so only one permanent room exists
  perform pg_advisory_xact_lock(hashtext('donation_chat:' || v_provider_id::text || ':' || auth.uid()::text));

  -- Always reuse existing permanent room between this provider and partner
  select id into v_thread_id
  from public.chat_threads
  where kind = 'donation'
    and provider_id = v_provider_id
    and partner_id = auth.uid()
  order by last_message_at desc nulls last, created_at asc
  limit 1;

  if v_thread_id is not null then
    return v_thread_id;
  end if;

  select organization_name into v_partner_name from public.profiles where id = auth.uid();
  select exists (
    select 1 from public.orders o
    where o.donation_id = p_donation_id and o.partner_id = auth.uid()
  ) into v_has_order;

  if (v_status <> 'available' or v_expiry_time <= now()) and not v_has_order then
    raise exception 'Chat baru hanya bisa dimulai untuk donasi yang masih tersedia.';
  end if;

  insert into public.chat_threads (kind, donation_id, provider_id, partner_id, subject)
  values (
    'donation',
    p_donation_id,
    v_provider_id,
    auth.uid(),
    format('%s ↔ %s', v_provider_name, coalesce(v_partner_name, 'Mitra'))
  )
  on conflict (donation_id, partner_id) where kind = 'donation'
  do nothing
  returning id into v_thread_id;

  if v_thread_id is null then
    select id into v_thread_id
    from public.chat_threads
    where kind = 'donation'
      and provider_id = v_provider_id
      and partner_id = auth.uid()
    order by last_message_at desc nulls last, created_at asc
    limit 1;
  else
    insert into public.notifications (user_id, type, title, message, data)
    values (
      v_provider_id,
      'system'::public.notification_type,
      'Mitra ingin menghubungi Anda',
      format('%s memulai percakapan tentang donasi "%s".', coalesce(v_partner_name, 'Mitra'), v_food_name),
      jsonb_build_object('chat_thread_id', v_thread_id, 'donation_id', p_donation_id)
    );
  end if;

  return v_thread_id;
end;
$function$;

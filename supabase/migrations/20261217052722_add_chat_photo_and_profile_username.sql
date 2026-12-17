-- Synced with hosted migration 20261217052722_add_chat_photo_and_profile_username.
-- Adds image_url support for chat_messages, get_chat_profiles_v2 (with username),
-- and send_chat_photo_message RPC (backwards-compatible with text-only clients).

alter table public.chat_messages
  add column if not exists image_url text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.chat_messages'::regclass
      and conname = 'chat_messages_image_url_check'
  ) then
    alter table public.chat_messages
      add constraint chat_messages_image_url_check check (
        image_url is null
        or (
          char_length(image_url) <= 1000
          and image_url ~ '^https://[^/]+/storage/v1/object/public/donation-images/'
        )
      );
  end if;
end $$;

create or replace function public.get_chat_profiles_v2()
returns table (
  id uuid,
  username text,
  full_name text,
  organization_name text,
  avatar_url text,
  role text
)
language sql stable security definer set search_path = ''
as $$
  select p.id, p.username, p.full_name, p.organization_name, p.avatar_url, p.role::text
  from public.profiles p
  where auth.uid() is not null and exists (
    select 1 from public.chat_threads t
    where public.can_access_chat_thread(t.id)
      and (
        p.id in (t.provider_id, t.partner_id, t.requester_id)
        or (t.kind in ('provider_admin', 'partner_admin') and p.role = 'admin')
      )
  );
$$;

revoke all on function public.get_chat_profiles_v2() from public, anon;
grant execute on function public.get_chat_profiles_v2() to authenticated;

create or replace function public.send_chat_photo_message(
  p_thread_id uuid,
  p_image_url text,
  p_body text default ''
)
returns uuid language plpgsql security definer set search_path = public
as $$
declare
  v_thread public.chat_threads%rowtype;
  v_message_id uuid;
  v_image text := nullif(btrim(coalesce(p_image_url, '')), '');
  v_caption text := btrim(coalesce(p_body, ''));
  v_body text;
  v_preview text;
  v_recipient uuid;
  v_title text;
begin
  if auth.uid() is null then raise exception 'Silakan masuk untuk mengirim pesan.'; end if;
  if v_image is null
     or char_length(v_image) > 1000
     or v_image !~ '^https://[^/]+/storage/v1/object/public/donation-images/' then
    raise exception 'URL foto tidak valid.';
  end if;
  if char_length(v_caption) > 2000 then
    raise exception 'Keterangan foto maksimal 2000 karakter.';
  end if;

  select * into v_thread from public.chat_threads where id = p_thread_id;
  if not found or not public.can_access_chat_thread(p_thread_id) then
    raise exception 'Percakapan tidak ditemukan atau akses ditolak.';
  end if;

  v_body := case when v_caption <> '' then v_caption else '📷' end;

  insert into public.chat_messages (thread_id, sender_id, body, image_url)
  values (p_thread_id, auth.uid(), v_body, v_image)
  returning id into v_message_id;

  v_preview := case
    when v_caption <> '' then '📷 ' || left(v_caption, 160)
    else '📷 Mengirim foto'
  end;

  if v_thread.kind = 'donation' then
    v_recipient := case when auth.uid() = v_thread.provider_id then v_thread.partner_id else v_thread.provider_id end;
    insert into public.notifications (user_id, type, title, message, data)
    values (v_recipient, 'system'::public.notification_type, 'Pesan baru tentang donasi', v_preview,
      jsonb_build_object('chat_thread_id', p_thread_id));
  elsif auth.uid() = v_thread.requester_id then
    v_title := case when v_thread.kind = 'partner_admin' then 'Pesan baru dari mitra' else 'Pesan baru dari provider' end;
    insert into public.notifications (user_id, type, title, message, data)
    select p.id, 'system'::public.notification_type, v_title, v_preview,
      jsonb_build_object('chat_thread_id', p_thread_id)
    from public.profiles p where p.role = 'admin';
  else
    insert into public.notifications (user_id, type, title, message, data)
    values (v_thread.requester_id, 'system'::public.notification_type, 'Balasan baru dari Admin', v_preview,
      jsonb_build_object('chat_thread_id', p_thread_id));
  end if;
  return v_message_id;
end;
$$;

revoke all on function public.send_chat_photo_message(uuid, text, text) from public, anon;
grant execute on function public.send_chat_photo_message(uuid, text, text) to authenticated;

notify pgrst, 'reload schema';

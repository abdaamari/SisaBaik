-- DRAFT MIGRATION (F-03): Pin Supabase project hostname & chat path in send_chat_photo_message
-- Review carefully before applying to Supabase.
--
-- Pre-check verified chat photo upload path on both web & mobile:
--   {userId}/chat/{filename}
-- Rejects external hosts, path traversal ('..'), query strings ('?'), and fragments ('#').

CREATE OR REPLACE FUNCTION public.send_chat_photo_message(
  p_thread_id uuid,
  p_image_url text,
  p_body text DEFAULT ''::text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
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
  if auth.uid() is null then
    raise exception 'Silakan masuk untuk mengirim pesan.';
  end if;

  if v_image is null
     or char_length(v_image) > 1000
     or position('..' in v_image) > 0
     or position('?' in v_image) > 0
     or position('#' in v_image) > 0
     or v_image !~ '^https://llfwmekdxalzwzljfefc\.supabase\.co/storage/v1/object/public/donation-images/[0-9a-f-]+/chat/[A-Za-z0-9._-]+$' then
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
$function$;

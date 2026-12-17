-- Synced with hosted migration 20261217061150_add_chat_thread_previews.
-- Returns the latest message preview per accessible chat thread (SECURITY INVOKER respects RLS).

create or replace function public.get_chat_thread_previews()
returns table (
  thread_id uuid,
  sender_id uuid,
  body text,
  image_url text,
  created_at timestamptz
)
language sql stable security invoker set search_path = ''
as $$
  select distinct on (m.thread_id)
    m.thread_id,
    m.sender_id,
    m.body,
    m.image_url,
    m.created_at
  from public.chat_messages m
  order by m.thread_id, m.created_at desc, m.id desc;
$$;

revoke all on function public.get_chat_thread_previews() from public, anon;
grant execute on function public.get_chat_thread_previews() to authenticated;

notify pgrst, 'reload schema';

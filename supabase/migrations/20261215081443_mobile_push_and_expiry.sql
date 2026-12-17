create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
revoke usage on schema net from public, anon, authenticated;

-- The foreground RPC and scheduled job share the same per-user lock and 24h window.
create function private.send_expiry_alerts(viewer uuid) returns integer
language plpgsql security invoker set search_path = '' as $$
declare sent integer;
begin
  if viewer is null or (current_user <> 'postgres' and viewer is distinct from auth.uid()) then
    raise exception 'Silakan masuk' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(viewer::text || ':expiry', 0));
  insert into public.notifications(user_id, type, title, message, data)
  select viewer, 'system', 'Donasi segera kedaluwarsa',
    d.food_name || ' · batas konsumsi ' || to_char(d.expiry_time at time zone 'Asia/Jakarta', 'DD Mon HH24:MI') || ' WIB',
    jsonb_build_object('donation_id', d.id, 'type', 'expiry_warning')
  from public.donations d
  where d.expiry_time > now() and d.expiry_time <= now() + interval '24 hours'
    and ((d.provider_id = viewer and d.status = 'available')
      or exists (select 1 from public.orders o where o.donation_id = d.id
        and o.partner_id = viewer and o.status in ('pending', 'in_transit')))
    and not exists (select 1 from public.notifications n where n.user_id = viewer
      and n.data @> jsonb_build_object('donation_id', d.id, 'type', 'expiry_warning')
      and n.created_at > now() - interval '24 hours');
  get diagnostics sent = row_count;
  return sent;
end;
$$;
revoke all on function private.send_expiry_alerts(uuid) from public, anon;
grant execute on function private.send_expiry_alerts(uuid) to authenticated;

create or replace function public.check_my_expiry_alerts() returns integer
language sql security invoker set search_path = ''
return private.send_expiry_alerts(auth.uid());
revoke all on function public.check_my_expiry_alerts() from public, anon;
grant execute on function public.check_my_expiry_alerts() to authenticated;

select cron.schedule('sisabaik-expiry', '*/5 * * * *', $job$
  select private.send_expiry_alerts(viewer)
  from (
    select provider_id as viewer from public.donations
    where status = 'available' and expiry_time > now() and expiry_time <= now() + interval '24 hours'
    union
    select o.partner_id from public.orders o join public.donations d on d.id = o.donation_id
    where o.status in ('pending', 'in_transit') and d.expiry_time > now() and d.expiry_time <= now() + interval '24 hours'
  ) recipients order by viewer;
$job$);

-- No client can list devices. A new login on the same phone displaces the old registration.
create table private.push_devices (
  session_id uuid primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  token text not null unique check (token ~ '^Expo(nent)?PushToken\[[a-zA-Z0-9_-]{10,200}\]$')
);
create index push_devices_user_idx on private.push_devices(user_id);
alter table private.push_devices enable row level security;

create function private.set_push_token(p_token text) returns void
language plpgsql security definer set search_path = '' as $$
declare sid uuid := (auth.jwt() ->> 'session_id')::uuid;
begin
  if not exists (select 1 from auth.sessions s where s.id = sid and s.user_id = auth.uid()
      and (s.not_after is null or s.not_after > now())) then
    raise exception 'Sesi tidak aktif' using errcode = '42501';
  end if;
  delete from private.push_devices where session_id = sid and token is distinct from p_token;
  if p_token is not null then
    delete from private.push_devices where token = p_token and session_id <> sid;
    insert into private.push_devices(session_id, user_id, token) values (sid, auth.uid(), p_token)
      on conflict (session_id) do nothing;
  end if;
end;
$$;
revoke all on function private.set_push_token(text) from public, anon;
grant execute on function private.set_push_token(text) to authenticated;
create function public.set_push_token(p_token text) returns void
language sql security invoker set search_path = ''
return private.set_push_token(p_token);
revoke all on function public.set_push_token(text) from public, anon;
grant execute on function public.set_push_token(text) to authenticated;

create table private.push_queue (
  session_id uuid references private.push_devices(session_id) on delete cascade,
  notification_id uuid references public.notifications(id) on delete cascade,
  primary key(session_id, notification_id),
  due_at timestamptz not null default now(),
  request_id bigint,
  ticket text,
  attempts integer not null default 0
);
create index push_queue_notification_idx on private.push_queue(notification_id);
create index push_queue_due_idx on private.push_queue(due_at);
alter table private.push_queue enable row level security;
revoke all on private.push_devices, private.push_queue from public, anon, authenticated;

create function private.queue_mobile_push() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into private.push_queue(session_id, notification_id)
    select session_id, new.id from private.push_devices where user_id = new.user_id;
  return new;
end;
$$;
revoke all on function private.queue_mobile_push() from public, anon, authenticated;
create trigger queue_mobile_push after insert on public.notifications
for each row when (not new.read) execute function private.queue_mobile_push();

-- Network requests run after commit, off the donation/order transaction path.
create function private.deliver_mobile_push() returns void
language plpgsql security invoker set search_path = '' as $$
declare
  job record;
  response jsonb;
  request bigint;
begin
  delete from private.push_devices d where not exists (
    select 1 from auth.sessions s where s.id = d.session_id and s.user_id = d.user_id
      and (s.not_after is null or s.not_after > now()));
  for job in
    select q.*, d.token, n.type, n.data, n.read, n.created_at, r.status_code, r.content
    from private.push_queue q
    join private.push_devices d using (session_id)
    join public.notifications n on n.id = q.notification_id and n.user_id = d.user_id
    left join net._http_response r on r.id = q.request_id
    where q.due_at <= now() order by q.due_at limit 100 for update of q skip locked
  loop
    if job.request_id is not null then
      response := null;
      if job.status_code = 200 and job.content is json then
        response := job.content::jsonb -> 'data';
        response := case when job.ticket is not null then response -> job.ticket
          when jsonb_typeof(response) = 'array' then response -> 0 else response end;
      end if;
      if response #>> '{details,error}' = 'DeviceNotRegistered' then
        delete from private.push_devices where session_id = job.session_id and token = job.token;
        continue;
      elsif job.ticket is null and response ->> 'status' = 'ok' and response ->> 'id' is not null then
        update private.push_queue set ticket = response ->> 'id', request_id = null,
          attempts = 0, due_at = now() + interval '15 minutes'
          where session_id = job.session_id and notification_id = job.notification_id;
        continue;
      elsif response ->> 'status' in ('ok', 'error') or job.attempts >= 3
          or (job.status_code between 400 and 499 and job.status_code <> 429) then
        if response ->> 'status' is distinct from 'ok' then
          raise warning 'Mobile push failed: HTTP %, Expo %', job.status_code, response #>> '{details,error}';
        end if;
        delete from private.push_queue where session_id = job.session_id and notification_id = job.notification_id;
        continue;
      end if;
    end if;
    if job.ticket is not null then
      request := net.http_post(url := 'https://exp.host/--/api/v2/push/getReceipts',
        body := jsonb_build_object('ids', jsonb_build_array(job.ticket)), timeout_milliseconds := 10000);
    elsif job.read or job.created_at < now() - interval '1 hour' then
      delete from private.push_queue where session_id = job.session_id and notification_id = job.notification_id;
      continue;
    else
      -- Keep names, addresses and message text off the lock screen.
      request := net.http_post(url := 'https://exp.host/--/api/v2/push/send', timeout_milliseconds := 10000,
        body := jsonb_build_object('to', job.token, 'title', 'SisaBaik', 'sound', 'default',
          'channelId', 'sisabaik', 'ttl', 3600, 'data', jsonb_build_object('notification_id', job.notification_id),
          'body', case
            when job.data ? 'chat_thread_id' then 'Ada pesan baru untuk Anda.'
            when job.data ->> 'type' = 'expiry_warning' then 'Donasi segera kedaluwarsa.'
            when job.type = 'new_donation' then 'Ada donasi baru yang tersedia.'
            when job.type = 'donation_claimed' then 'Donasi Anda telah diklaim.'
            when job.type = 'order_status_changed' then 'Status penyaluran donasi berubah.'
            else 'Ada notifikasi baru untuk Anda.' end));
    end if;
    update private.push_queue set request_id = request, attempts = attempts + 1,
      due_at = now() + interval '1 minute' * (attempts + 1)
      where session_id = job.session_id and notification_id = job.notification_id;
  end loop;
end;
$$;
revoke all on function private.deliver_mobile_push() from public, anon, authenticated;
select cron.schedule('sisabaik-push', '* * * * *', 'select private.deliver_mobile_push();');

-- Role guards and the inbox already subscribe to these RLS-protected tables.
do $$
declare relation text;
begin
  foreach relation in array array['profiles', 'chat_threads'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
      and schemaname = 'public' and tablename = relation) then
      execute format('alter publication supabase_realtime add table public.%I', relation);
    end if;
  end loop;
end;
$$;

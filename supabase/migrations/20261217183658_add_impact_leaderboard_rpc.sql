-- Public impact leaderboard RPC for authenticated users (Providers & Distribution Partners)
-- Aggregates delivered food portions & completed count cleanly without relaxing RLS on donations/orders.

create or replace function public.get_impact_leaderboard(
  p_role text default 'provider',
  p_limit int default 30
)
returns table (
  rank bigint,
  user_id uuid,
  organization_name text,
  username text,
  avatar_url text,
  total_units bigint,
  completed_count bigint
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text := case when p_role = 'partner' then 'partner' else 'provider' end;
  v_limit int := greatest(1, least(coalesce(p_limit, 30), 100));
begin
  if auth.uid() is null then
    raise exception 'Silakan masuk untuk melihat papan peringkat.';
  end if;

  if v_role = 'provider' then
    return query
    with agg as (
      select
        p.id as user_id,
        coalesce(nullif(trim(p.organization_name), ''), nullif(trim(p.full_name), ''), 'Penyedia SisaBaik') as organization_name,
        p.username,
        p.avatar_url,
        coalesce(sum(d.quantity), 0)::bigint as total_units,
        count(d.id)::bigint as completed_count
      from public.profiles p
      left join public.donations d
        on d.provider_id = p.id
        and d.status = 'delivered'
      where p.role = 'provider'
      group by p.id, p.organization_name, p.full_name, p.username, p.avatar_url
      having coalesce(sum(d.quantity), 0) > 0 or p.id = auth.uid()
    ),
    ranked as (
      select
        row_number() over (order by a.total_units desc, a.completed_count desc, a.organization_name asc)::bigint as rank,
        a.user_id,
        a.organization_name,
        a.username,
        a.avatar_url,
        a.total_units,
        a.completed_count
      from agg a
    )
    select r.rank, r.user_id, r.organization_name, r.username, r.avatar_url, r.total_units, r.completed_count
    from ranked r
    where r.rank <= v_limit or r.user_id = auth.uid()
    order by r.rank asc;
  else
    return query
    with agg as (
      select
        p.id as user_id,
        coalesce(nullif(trim(p.organization_name), ''), nullif(trim(p.full_name), ''), 'Mitra SisaBaik') as organization_name,
        p.username,
        p.avatar_url,
        coalesce(sum(d.quantity), 0)::bigint as total_units,
        count(o.id)::bigint as completed_count
      from public.profiles p
      left join public.orders o
        on o.partner_id = p.id
        and o.status = 'completed'
      left join public.donations d
        on d.id = o.donation_id
      where p.role = 'partner'
      group by p.id, p.organization_name, p.full_name, p.username, p.avatar_url
      having coalesce(sum(d.quantity), 0) > 0 or p.id = auth.uid()
    ),
    ranked as (
      select
        row_number() over (order by a.total_units desc, a.completed_count desc, a.organization_name asc)::bigint as rank,
        a.user_id,
        a.organization_name,
        a.username,
        a.avatar_url,
        a.total_units,
        a.completed_count
      from agg a
    )
    select r.rank, r.user_id, r.organization_name, r.username, r.avatar_url, r.total_units, r.completed_count
    from ranked r
    where r.rank <= v_limit or r.user_id = auth.uid()
    order by r.rank asc;
  end if;
end;
$$;

grant execute on function public.get_impact_leaderboard(text, int) to authenticated;

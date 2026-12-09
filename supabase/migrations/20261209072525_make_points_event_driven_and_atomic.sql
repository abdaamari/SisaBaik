create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create function private.award_donation_points() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null or new.provider_id <> auth.uid()
     or public.current_user_role() is distinct from 'provider'::public.user_role then
    raise exception 'Penyedia tidak valid' using errcode = '42501';
  end if;
  update public.profiles set points = points + 10 where id = new.provider_id;
  insert into public.point_transactions (user_id, type, amount, description)
  values (new.provider_id, 'earned', 10, 'Donasi "' || new.food_name || '"');
  return new;
end;
$$;
revoke all on function private.award_donation_points() from public, anon, authenticated;
create trigger award_donation_points after insert on public.donations
for each row execute function private.award_donation_points();

create function private.process_reward_points() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  reward public.rewards%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Silakan masuk terlebih dahulu' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' then
    if new.user_id <> auth.uid()
       or public.current_user_role() is distinct from 'provider'::public.user_role
       or new.status <> 'pending' then
      raise exception 'Permintaan penukaran tidak valid' using errcode = '42501';
    end if;
    select * into reward from public.rewards where id = new.reward_id for update;
    if not found or not reward.is_active or reward.stock <= 0 or reward.points_cost <= 0 then
      raise exception 'Hadiah tidak tersedia';
    end if;
    -- The database price is authoritative; never trust the client's points_spent.
    new.points_spent := reward.points_cost;
    update public.profiles set points = points - reward.points_cost
      where id = new.user_id and points >= reward.points_cost;
    if not found then raise exception 'Poin tidak cukup'; end if;
    insert into public.point_transactions (user_id, type, amount, description)
      values (new.user_id, 'redeemed', reward.points_cost, 'Tukar hadiah "' || reward.name || '"');
  else
    if public.current_user_role() is distinct from 'admin'::public.user_role then
      raise exception 'Hanya admin yang dapat memproses penukaran' using errcode = '42501';
    end if;
    if new.id is distinct from old.id or new.user_id is distinct from old.user_id
       or new.reward_id is distinct from old.reward_id or new.points_spent is distinct from old.points_spent
       or new.created_at is distinct from old.created_at then
      raise exception 'Detail penukaran tidak boleh diubah';
    end if;
    if new.status = old.status then return new; end if;
    if old.status <> 'pending' or new.status not in ('fulfilled', 'cancelled') then
      raise exception 'Penukaran sudah diproses';
    end if;
    if new.status = 'fulfilled' then
      update public.rewards set stock = stock - 1
        where id = old.reward_id and stock > 0;
      if not found then raise exception 'Stok hadiah habis'; end if;
    else
      update public.profiles set points = points + old.points_spent where id = old.user_id;
      insert into public.point_transactions (user_id, type, amount, description)
        values (old.user_id, 'earned', old.points_spent, 'Refund penukaran ' || old.id::text);
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$$;
revoke all on function private.process_reward_points() from public, anon, authenticated;
create trigger process_reward_points before insert or update on public.reward_redemptions
for each row execute function private.process_reward_points();

revoke execute on function public.add_points(uuid, integer, text) from public, anon, authenticated;
revoke insert, update, delete, truncate, references, trigger on public.point_transactions from public, anon, authenticated;
revoke truncate, references, trigger on public.profiles, public.donations, public.reward_redemptions from public, anon, authenticated;

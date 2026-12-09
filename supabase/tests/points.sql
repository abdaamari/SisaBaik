-- Run as postgres in a test database with provider/admin profiles. All changes roll back.
begin;
do $test$
declare
  provider_id uuid := (select id from public.profiles where role = 'provider' limit 1);
  admin_id uuid := (select id from public.profiles where role = 'admin' limit 1);
  reward_id uuid := gen_random_uuid();
  redemption_id uuid;
  balance integer;
  price integer;
begin
  if provider_id is null or admin_id is null then raise exception 'Missing test roles'; end if;
  update public.profiles set points = 100 where id = provider_id;
  insert into public.rewards(id, name, points_cost, stock)
    values (reward_id, '__points_test__', 30, 1);
  perform set_config('request.jwt.claim.sub', provider_id::text, true);
  set local role authenticated;
  begin
    perform public.add_points(provider_id, 1000, 'blocked');
    raise exception 'FAIL: arbitrary points allowed';
  exception when insufficient_privilege then null;
  end;
  begin
    update public.profiles set points = 999 where id = provider_id;
    raise exception 'FAIL: direct points update allowed';
  exception when insufficient_privilege then null;
  end;
  insert into public.donations(provider_id, food_name, category, quantity, expiry_time, pickup_address)
    values (provider_id, '__points_test__', 'Makanan Berat', 1, now() + interval '1 hour', 'test');
  insert into public.reward_redemptions(user_id, reward_id, points_spent)
    values (provider_id, reward_id, 1) returning id, points_spent into redemption_id, price;
  select points into balance from public.profiles where id = provider_id;
  if balance <> 80 or price <> 30 then raise exception 'FAIL: award/debit/price'; end if;
  perform set_config('request.jwt.claim.sub', admin_id::text, true);
  update public.reward_redemptions set status = 'cancelled' where id = redemption_id;
  update public.reward_redemptions set status = 'cancelled' where id = redemption_id;
  select points into balance from public.profiles where id = provider_id;
  if balance <> 110 then raise exception 'FAIL: refund exactly once'; end if;
  reset role;
  update public.rewards set points_cost = 1000 where id = reward_id;
  perform set_config('request.jwt.claim.sub', provider_id::text, true);
  set local role authenticated;
  begin
    insert into public.reward_redemptions(user_id, reward_id, points_spent)
      values (provider_id, reward_id, 1);
    raise exception 'FAIL: insufficient balance accepted';
  exception when raise_exception then
    if sqlerrm = 'FAIL: insufficient balance accepted' then raise; end if;
  end;
  select points into balance from public.profiles where id = provider_id;
  if balance <> 110 then raise exception 'FAIL: failed redemption charged'; end if;
  reset role;
end;
$test$;
rollback;

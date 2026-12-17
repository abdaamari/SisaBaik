-- Run as postgres after the mobile_feature_parity migration. No changes survive.
begin;
do $test$
declare
  provider uuid := (select id from public.profiles where role = 'provider' limit 1);
  other_provider uuid := (select id from public.profiles where role = 'provider' and id <> provider limit 1);
  partner uuid := (select id from public.profiles where role = 'partner' limit 1);
  donation uuid := gen_random_uuid();
  order_id uuid;
  result json;
  earned_before bigint;
  earned_after bigint;
  warnings_before bigint;
begin
  if provider is null or other_provider is null or partner is null then
    raise exception 'Requires two providers and one partner';
  end if;
  update public.profiles set is_verified = false where id = partner;
  perform set_config('request.jwt.claim.sub', provider::text, true);
  set local role authenticated;
  select earned into earned_before from public.get_my_point_totals();
  insert into public.donations(id, provider_id, food_name, category, quantity, expiry_time, pickup_address)
    values (donation, provider, '__mobile_parity_test__', 'Makanan Siap Saji', 1, now() + interval '2 hours', 'Test only');
  select earned into earned_after from public.get_my_point_totals();
  if earned_after <> earned_before + 10 then raise exception 'Donation points changed'; end if;
  perform public.check_my_expiry_alerts();
  select count(*) into warnings_before from public.notifications
    where data @> jsonb_build_object('donation_id', donation, 'type', 'expiry_warning');
  perform public.check_my_expiry_alerts();
  if warnings_before <> 1 or (select count(*) from public.notifications
    where data @> jsonb_build_object('donation_id', donation, 'type', 'expiry_warning')) <> 1 then
    raise exception 'Expiry alert missing or duplicated';
  end if;
  perform set_config('request.jwt.claim.sub', partner::text, true);
  if not exists (select 1 from public.donations where id = donation) then
    raise exception 'Unverified partner cannot browse';
  end if;
  result := public.claim_donation(donation);
  if (result->>'success')::boolean then raise exception 'Unverified claim allowed'; end if;
  reset role;
  update public.profiles set is_verified = true where id = partner;
  set local role authenticated;
  result := public.claim_donation(donation);
  if not coalesce((result->>'success')::boolean, false) then raise exception 'Claim failed: %', result; end if;
  order_id := (result->>'order_id')::uuid;
  begin
    insert into public.reviews(donation_id, provider_id, partner_id, rating) values (donation, provider, partner, 5);
    raise exception 'Review before completion allowed';
  exception when insufficient_privilege then null;
  end;
  result := public.update_order_status(order_id, 'in_transit');
  if not coalesce((result->>'success')::boolean, false) then raise exception 'Transit failed: %', result; end if;
  result := public.update_order_status(order_id, 'completed');
  if not coalesce((result->>'success')::boolean, false) then raise exception 'Completion failed: %', result; end if;
  begin
    insert into public.reviews(donation_id, provider_id, partner_id, rating) values (donation, other_provider, partner, 5);
    raise exception 'Review for wrong provider allowed';
  exception when insufficient_privilege then null;
  end;
  insert into public.reviews(donation_id, provider_id, partner_id, rating) values (donation, provider, partner, 5);
  begin
    insert into public.reviews(donation_id, provider_id, partner_id, rating) values (donation, provider, partner, 4);
    raise exception 'Duplicate review allowed';
  exception when unique_violation then null;
  end;
  perform set_config('request.jwt.claim.sub', provider::text, true);
  if (select count(*) from public.notifications where data @> jsonb_build_object('order_id', order_id)) <> 3 then
    raise exception 'Missing claim/transit/completion notifications';
  end if;
  begin
    insert into public.notifications(user_id, type, title) values (partner, 'system', 'forbidden');
    raise exception 'Cross-user client notification allowed';
  exception when insufficient_privilege then null;
  end;
  reset role;
end;
$test$;
rollback;

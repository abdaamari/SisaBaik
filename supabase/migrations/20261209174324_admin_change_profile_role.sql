create or replace function private.admin_change_profile_role(
  p_profile_id uuid,
  p_role public.user_role
)
returns json
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role public.user_role;
begin
  if auth.uid() is null or public.current_user_role() is distinct from 'admin'::public.user_role then
    raise exception 'Akses ditolak: hanya admin yang dapat mengubah peran.';
  end if;

  if p_profile_id = auth.uid() then
    raise exception 'Peran akun admin yang sedang digunakan tidak dapat diubah.';
  end if;

  -- Serialize simultaneous demotions before checking the caller's role again.
  perform id from public.profiles where id in (auth.uid(), p_profile_id) order by id for update;
  if public.current_user_role() is distinct from 'admin'::public.user_role then
    raise exception 'Akses ditolak.';
  end if;
  update public.profiles
  set role = p_role,
      is_verified = case
        when role = 'partner'::public.user_role and p_role = 'partner'::public.user_role
          then is_verified
        else false
      end
  where id = p_profile_id
  returning role into v_role;

  if not found then
    raise exception 'Pengguna tidak ditemukan.';
  end if;

  return json_build_object('success', true, 'profile_id', p_profile_id, 'role', v_role);
exception when others then
  return json_build_object('success', false, 'error', sqlerrm);
end;
$$;

revoke all on function private.admin_change_profile_role(uuid, public.user_role) from public, anon;
grant execute on function private.admin_change_profile_role(uuid, public.user_role) to authenticated;

create or replace function public.admin_change_profile_role(p_profile_id uuid, p_role public.user_role)
returns json language sql security invoker set search_path = ''
return private.admin_change_profile_role(p_profile_id, p_role);
revoke all on function public.admin_change_profile_role(uuid, public.user_role) from public, anon;
grant execute on function public.admin_change_profile_role(uuid, public.user_role) to authenticated;

revoke execute on function public.add_points(uuid, integer, text) from public, anon;
grant execute on function public.add_points(uuid, integer, text) to authenticated, service_role;
alter function public.set_updated_at() set search_path = '';

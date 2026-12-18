-- DRAFT MIGRATION (F-06): Revoke unnecessary PUBLIC/anon EXECUTE on SECURITY DEFINER functions
-- Review carefully before applying to Supabase.
--
-- Pre-check classification of the 9 flagged functions:
--   SAFE TO REVOKE (Trigger functions - never called directly via RPC):
--     - public.handle_new_user()
--     - public.touch_chat_thread_after_message()
--   SAFE TO REVOKE FROM PUBLIC/anon (Authenticated-only RPCs):
--     - public.complete_order_with_code(uuid, text)
--     - public.get_donation_pickup_code(uuid)
--     - public.get_impact_leaderboard(text, integer)
--   KEPT INTACT (RLS helper functions referenced by `TO public` RLS policies):
--     - public.can_view_profile(uuid)
--     - public.current_user_role()
--     - public.is_verified_partner()
--     - public.owns_donation(uuid)
--     (Do NOT revoke anon on these 4 until their referencing RLS policies are narrowed from `TO public` to `TO authenticated`.)

REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.touch_chat_thread_after_message() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.complete_order_with_code(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_order_with_code(uuid, text) TO authenticated;

REVOKE ALL ON FUNCTION public.get_donation_pickup_code(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_donation_pickup_code(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_impact_leaderboard(text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_impact_leaderboard(text, integer) TO authenticated;

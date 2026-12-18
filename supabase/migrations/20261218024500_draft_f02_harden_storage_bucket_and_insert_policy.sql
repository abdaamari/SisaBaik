-- DRAFT MIGRATION (F-02): Harden storage bucket `donation-images`
-- Review carefully before applying to Supabase.
--
-- Pre-check verified upload paths (web & mobile, all using upsert: false):
--   - Provider donations : {auth.uid()}/{timestamp}-...
--   - Profile avatars    : {auth.uid()}/profiles/...
--   - Chat photos        : {auth.uid()}/chat/...
--   - Admin rewards      : rewards/{rewardId}/...
--
-- 1) Enforce 5 MB server-side file size limit & explicit image MIME allowlist.
UPDATE storage.buckets
SET
  file_size_limit = 5242880,
  allowed_mime_types = ARRAY[
    'image/jpeg',
    'image/png',
    'image/webp',
    'image/heic',
    'image/heif'
  ]
WHERE id = 'donation-images';

-- 2) Replace overly broad INSERT policy with owner-prefix / admin-rewards enforcement.
--    Note: No UPDATE policy is added because all web & mobile uploaders use upsert: false.
DROP POLICY IF EXISTS "donation_images_insert_authenticated 36r9xv_0" ON storage.objects;
DROP POLICY IF EXISTS "donation_images_insert_owner_or_admin_rewards" ON storage.objects;

CREATE POLICY "donation_images_insert_owner_or_admin_rewards"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'donation-images'
  AND (
    split_part(name, '/', 1) = auth.uid()::text
    OR (
      split_part(name, '/', 1) = 'rewards'
      AND public.current_user_role() = 'admin'::public.user_role
    )
  )
);

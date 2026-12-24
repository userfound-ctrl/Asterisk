
-- ASTERISK — STAGE 3: STORAGE BUCKET AND SECURITY POLICIES

BEGIN;

-- 1. Create or update the public image bucket (5 MB maximum).
INSERT INTO storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
)
VALUES (
  'site-images',
  'site-images',
  true,
  5242880,
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']::text[]
)
ON CONFLICT (id) DO UPDATE SET
  name = EXCLUDED.name,
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

-- 2. Enable RLS on storage objects.
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

-- 3. Remove only our previous Asterisk policies, if present.
DROP POLICY IF EXISTS site_images_select_public ON storage.objects;
DROP POLICY IF EXISTS site_images_select_management ON storage.objects;
DROP POLICY IF EXISTS site_images_insert_publisher_own_folder ON storage.objects;
DROP POLICY IF EXISTS site_images_insert_owner_all ON storage.objects;
DROP POLICY IF EXISTS site_images_update_publisher_own_folder ON storage.objects;
DROP POLICY IF EXISTS site_images_update_owner_all ON storage.objects;
DROP POLICY IF EXISTS site_images_delete_publisher_own_folder ON storage.objects;
DROP POLICY IF EXISTS site_images_delete_owner_all ON storage.objects;

-- 4. Publishers can list only their own folder.
CREATE POLICY site_images_select_management
ON storage.objects
FOR SELECT
TO authenticated
USING (
  bucket_id = 'site-images'
  AND (
    (
      public.current_user_role() = 'publisher'
      AND (storage.foldername(name))[1] = auth.uid()::text
    )
    OR public.is_owner()
  )
);

-- 5. Publishers can upload only into their own folder.
CREATE POLICY site_images_insert_publisher_own_folder
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'site-images'
  AND public.current_user_role() = 'publisher'
  AND (storage.foldername(name))[1] = auth.uid()::text
  AND position('..' IN name) = 0
  AND lower(storage.extension(name)) IN ('jpg', 'jpeg', 'png', 'webp', 'gif')
  AND lower(coalesce(metadata->>'mimetype', '')) IN (
    'image/jpeg', 'image/png', 'image/webp', 'image/gif'
  )
);

-- 6. Publishers can update only their own images.
CREATE POLICY site_images_update_publisher_own_folder
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'site-images'
  AND public.current_user_role() = 'publisher'
  AND (storage.foldername(name))[1] = auth.uid()::text
)
WITH CHECK (
  bucket_id = 'site-images'
  AND public.current_user_role() = 'publisher'
  AND (storage.foldername(name))[1] = auth.uid()::text
  AND position('..' IN name) = 0
  AND lower(storage.extension(name)) IN ('jpg', 'jpeg', 'png', 'webp', 'gif')
  AND lower(coalesce(metadata->>'mimetype', '')) IN (
    'image/jpeg', 'image/png', 'image/webp', 'image/gif'
  )
);

-- 7. Publishers can delete only their own images.
CREATE POLICY site_images_delete_publisher_own_folder
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'site-images'
  AND public.current_user_role() = 'publisher'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

-- 8. Owner can upload anywhere in this bucket.
CREATE POLICY site_images_insert_owner_all
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'site-images'
  AND public.is_owner()
  AND position('..' IN name) = 0
  AND lower(storage.extension(name)) IN ('jpg', 'jpeg', 'png', 'webp', 'gif')
  AND lower(coalesce(metadata->>'mimetype', '')) IN (
    'image/jpeg', 'image/png', 'image/webp', 'image/gif'
  )
);

-- 9. Owner can update anywhere in this bucket.
CREATE POLICY site_images_update_owner_all
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'site-images'
  AND public.is_owner()
)
WITH CHECK (
  bucket_id = 'site-images'
  AND public.is_owner()
  AND position('..' IN name) = 0
  AND lower(storage.extension(name)) IN ('jpg', 'jpeg', 'png', 'webp', 'gif')
  AND lower(coalesce(metadata->>'mimetype', '')) IN (
    'image/jpeg', 'image/png', 'image/webp', 'image/gif'
  )
);

-- 10. Owner can delete anywhere in this bucket.
CREATE POLICY site_images_delete_owner_all
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'site-images'
  AND public.is_owner()
);

COMMIT;

USING (public.is_owner());

-- 5.8 SITE CONTENT
CREATE POLICY site_content_public_read
ON public.site_content
FOR SELECT
TO anon, authenticated
USING (true);

CREATE POLICY site_content_owner_insert
ON public.site_content
FOR INSERT
TO authenticated
WITH CHECK (public.is_owner());

CREATE POLICY site_content_owner_update
ON public.site_content
FOR UPDATE
TO authenticated
USING (public.is_owner())
WITH CHECK (public.is_owner());

CREATE POLICY site_content_owner_delete
ON public.site_content
FOR DELETE
TO authenticated
USING (public.is_owner());

-- 5.9 NEWSLETTER SUBSCRIBERS
CREATE POLICY newsletter_public_insert
ON public.newsletter_subscribers
FOR INSERT
TO anon, authenticated
WITH CHECK (
  char_length(btrim(email)) BETWEEN 5 AND 254
  AND unsubscribed_at IS NULL
);

CREATE POLICY newsletter_owner_read
ON public.newsletter_subscribers
FOR SELECT
TO authenticated
USING (public.is_owner());

CREATE POLICY newsletter_owner_update
ON public.newsletter_subscribers
FOR UPDATE
TO authenticated
USING (public.is_owner())
WITH CHECK (public.is_owner());

CREATE POLICY newsletter_owner_delete
ON public.newsletter_subscribers
FOR DELETE
TO authenticated
USING (public.is_owner());

COMMIT;

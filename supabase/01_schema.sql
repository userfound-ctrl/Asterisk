BEGIN;

-- ============================================================================
-- ASTERISK — STAGE 2, TASK 1: FOUNDATIONAL DATABASE SCHEMA (FINAL)
-- File: supabase/01_schema.sql
-- Safe to re-run; no fake essays/engagement data; no keys or passwords.
--
-- IMPORTANT RE-RUN WARNING:
-- Section 5 runs REVOKE ALL on all 9 tables to enforce a fail-closed baseline.
-- If you re-run supabase/01_schema.sql AFTER supabase/02_security.sql has
-- been applied, it will revoke the table permissions granted by 02_security.sql.
-- Always re-run supabase/02_security.sql immediately afterward to restore them.
--
-- BOOTSTRAPPING THE FIRST OWNER (Manual SQL Editor Only):
-- After signing up and confirming email via the app:
--   UPDATE public.user_roles SET role = 'owner' WHERE user_id = '<USER-UUID>';
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ----------------------------------------------------------------------------
-- 1. TABLES, SAFE CONSTRAINTS & INDEXES
-- ----------------------------------------------------------------------------

-- 1.1 User profiles (emails stay in auth.users; roles live in user_roles).
CREATE TABLE IF NOT EXISTS public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name text NOT NULL,
  username text UNIQUE,
  avatar_url text,
  bio text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT profiles_display_name_length CHECK (char_length(btrim(display_name)) BETWEEN 1 AND 80),
  CONSTRAINT profiles_username_valid CHECK (username IS NULL OR (char_length(username) BETWEEN 3 AND 32 AND username ~ '^[a-z0-9_]+$')),
  CONSTRAINT profiles_avatar_url_valid CHECK (avatar_url IS NULL OR btrim(avatar_url) = '' OR (avatar_url ~* '^https?://' AND char_length(avatar_url) <= 500)),
  CONSTRAINT profiles_bio_length CHECK (bio IS NULL OR char_length(bio) <= 300)
);

-- 1.2 Authoritative role assignments (separated from editable profiles).
CREATE TABLE IF NOT EXISTS public.user_roles (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL DEFAULT 'member',
  assigned_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT user_roles_role_valid CHECK (role IN ('owner', 'publisher', 'member'))
);

CREATE INDEX IF NOT EXISTS user_roles_role_idx ON public.user_roles (role);

-- Enforce at most one Owner at the database constraint level.
CREATE UNIQUE INDEX IF NOT EXISTS user_roles_single_owner_idx
  ON public.user_roles (role)
  WHERE role = 'owner';

-- 1.3 Essays (drafts private by default; body is a JSONB array of paragraphs).
-- Uses category_label and byline (Stage 1 JS maps these to catLabel / author).
CREATE TABLE IF NOT EXISTS public.essays (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE,
  author_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  byline text NOT NULL,
  title text NOT NULL,
  category text NOT NULL,
  category_label text NOT NULL,
  read_time text NOT NULL DEFAULT '7 min read',
  cover_url text,
  summary text NOT NULL,
  body jsonb NOT NULL DEFAULT '[]'::jsonb,
  status text NOT NULL DEFAULT 'draft',
  featured boolean NOT NULL DEFAULT false,
  published_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT essays_slug_valid CHECK (char_length(slug) BETWEEN 2 AND 120 AND slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  CONSTRAINT essays_byline_length CHECK (char_length(btrim(byline)) BETWEEN 1 AND 80),
  CONSTRAINT essays_title_length CHECK (char_length(btrim(title)) BETWEEN 1 AND 200),
  CONSTRAINT essays_category_valid CHECK (category IN ('neuroscience', 'physics', 'mathematics', 'culture')),
  CONSTRAINT essays_category_label_length CHECK (char_length(btrim(category_label)) BETWEEN 1 AND 80),
  CONSTRAINT essays_read_time_length CHECK (char_length(btrim(read_time)) BETWEEN 1 AND 40),
  CONSTRAINT essays_cover_url_valid CHECK (cover_url IS NULL OR btrim(cover_url) = '' OR (cover_url ~* '^https?://' AND char_length(cover_url) <= 500)),
  CONSTRAINT essays_summary_length CHECK (char_length(btrim(summary)) BETWEEN 1 AND 600),
  CONSTRAINT essays_status_valid CHECK (status IN ('draft', 'published')),
  CONSTRAINT essays_featured_must_be_published CHECK (NOT featured OR status = 'published')
);

-- Non-destructive column rename if upgrading from an earlier draft of 01_schema.sql.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'essays' AND column_name = 'cat_label'
  ) AND NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'essays' AND column_name = 'category_label'
  ) THEN
    ALTER TABLE public.essays RENAME COLUMN cat_label TO category_label;
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'essays' AND column_name = 'author_name'
  ) AND NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'essays' AND column_name = 'byline'
  ) THEN
    ALTER TABLE public.essays RENAME COLUMN author_name TO byline;
  END IF;
END $$;

-- Safe JSONB array validation (CASE prevents jsonb_array_length() errors on non-arrays).
ALTER TABLE public.essays DROP CONSTRAINT IF EXISTS essays_body_is_array;
ALTER TABLE public.essays DROP CONSTRAINT IF EXISTS essays_body_length;
ALTER TABLE public.essays DROP CONSTRAINT IF EXISTS essays_body_valid;
ALTER TABLE public.essays ADD CONSTRAINT essays_body_valid CHECK (
  CASE
    WHEN jsonb_typeof(body) = 'array' THEN
      jsonb_array_length(body) <= 500 AND (status = 'draft' OR jsonb_array_length(body) >= 1)
    ELSE false
  END
);

ALTER TABLE public.essays DROP CONSTRAINT IF EXISTS essays_published_has_timestamp;
ALTER TABLE public.essays ADD CONSTRAINT essays_published_has_timestamp CHECK (
  status = 'draft' OR published_at IS NOT NULL
);

CREATE INDEX IF NOT EXISTS essays_status_published_idx ON public.essays (status, published_at DESC);
CREATE INDEX IF NOT EXISTS essays_author_id_idx ON public.essays (author_id);
CREATE INDEX IF NOT EXISTS essays_category_status_idx ON public.essays (category, status, published_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS essays_single_featured_idx ON public.essays (featured) WHERE featured = true;

-- 1.4 Server-maintained essay statistics (no direct client writes).
CREATE TABLE IF NOT EXISTS public.essay_stats (
  essay_id uuid PRIMARY KEY REFERENCES public.essays(id) ON DELETE CASCADE,
  reads_count bigint NOT NULL DEFAULT 0,
  likes_count bigint NOT NULL DEFAULT 0,
  saves_count bigint NOT NULL DEFAULT 0,
  comments_count bigint NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT essay_stats_reads_non_negative CHECK (reads_count >= 0),
  CONSTRAINT essay_stats_likes_non_negative CHECK (likes_count >= 0),
  CONSTRAINT essay_stats_saves_non_negative CHECK (saves_count >= 0),
  CONSTRAINT essay_stats_comments_non_negative CHECK (comments_count >= 0)
);

-- 1.5 Per-user likes (one like per user per essay).
CREATE TABLE IF NOT EXISTS public.likes (
  essay_id uuid NOT NULL REFERENCES public.essays(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (essay_id, user_id)
);

CREATE INDEX IF NOT EXISTS likes_user_id_idx ON public.likes (user_id, created_at DESC);

-- 1.6 Per-user saves (one save per user per essay).
CREATE TABLE IF NOT EXISTS public.saves (
  essay_id uuid NOT NULL REFERENCES public.essays(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (essay_id, user_id)
);

CREATE INDEX IF NOT EXISTS saves_user_id_idx ON public.saves (user_id, created_at DESC);

-- 1.7 Reader Margin Notes (Members only; hidden_at supports Owner moderation).
CREATE TABLE IF NOT EXISTS public.comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  essay_id uuid NOT NULL REFERENCES public.essays(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  author_name text NOT NULL,
  body text NOT NULL,
  hidden_at timestamptz,
  hidden_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT comments_author_name_length CHECK (char_length(btrim(author_name)) BETWEEN 1 AND 80),
  CONSTRAINT comments_body_length CHECK (char_length(btrim(body)) BETWEEN 1 AND 2000)
);

ALTER TABLE public.comments ADD COLUMN IF NOT EXISTS hidden_at timestamptz;
ALTER TABLE public.comments ADD COLUMN IF NOT EXISTS hidden_by uuid REFERENCES auth.users(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS comments_essay_created_idx ON public.comments (essay_id, created_at DESC);
CREATE INDEX IF NOT EXISTS comments_visible_essay_idx ON public.comments (essay_id, created_at DESC) WHERE hidden_at IS NULL;
CREATE INDEX IF NOT EXISTS comments_user_id_idx ON public.comments (user_id, created_at DESC);

-- 1.8 Singleton editable site copy, hero image & authoritative featured_essay_id.
-- featured_essay_id is the single source of truth; triggers mirror it to essays.featured.
CREATE TABLE IF NOT EXISTS public.site_content (
  id text PRIMARY KEY DEFAULT 'main',
  featured_essay_id uuid REFERENCES public.essays(id) ON DELETE SET NULL,
  brand_name text NOT NULL DEFAULT 'asterisk✳',
  topline_left text NOT NULL DEFAULT 'Independent science & culture journal',
  topline_right text NOT NULL DEFAULT 'Vol. 01 — Curiosity, uninterrupted',
  hero_img text NOT NULL DEFAULT 'https://images.unsplash.com/photo-1462331940025-496dfbfc7564?auto=format&fit=crop&w=1800&q=85',

hero_stamp text NOT NULL DEFAULT 'THINK BEYOND THE OBVIOUS ✳',
hero_caption text NOT NULL DEFAULT 'The universe is stranger than the stories we tell about it.',
intro_head_prefix text NOT NULL DEFAULT 'A little science. A little wonder.',
intro_head_em text NOT NULL DEFAULT 'A lot of questions.',
intro_copy text NOT NULL DEFAULT 'Asterisk is an independent science publication for people who can''t leave a question alone. We move from the microscopic to the cosmic, from the classroom to the culture around us — making room for deep dives, strange ideas and the occasional wonderfully unnecessary fact.',
manifesto_copy text NOT NULL DEFAULT 'We think science belongs everywhere — in the studio, in the cinema, in the classroom, in the group chat at 2 a.m. Asterisk makes space for the complicated and the curious, the rigorous and the ridiculous. Come for a question. Stay because you found twelve more.',
updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
created_at timestamptz NOT NULL DEFAULT now(),
updated_at timestamptz NOT NULL DEFAULT now(),
CONSTRAINT site_content_singleton CHECK (id = 'main'),
CONSTRAINT site_content_brand_name_length CHECK (char_length(btrim(brand_name)) BETWEEN 1 AND 40),
CONSTRAINT site_content_topline_left_length CHECK (char_length(btrim(topline_left)) BETWEEN 1 AND 120),
CONSTRAINT site_content_topline_right_length CHECK (char_length(btrim(topline_right)) BETWEEN 1 AND 120),
CONSTRAINT site_content_hero_img_valid CHECK (hero_img ~* '^https?://' AND char_length(hero_img) <= 500),
CONSTRAINT site_content_hero_stamp_length CHECK (char_length(btrim(hero_stamp)) BETWEEN 1 AND 80),
CONSTRAINT site_content_hero_caption_length CHECK (char_length(btrim(hero_caption)) BETWEEN 1 AND 200),
CONSTRAINT site_content_intro_prefix_length CHECK (char_length(btrim(intro_head_prefix)) BETWEEN 1 AND 160),
CONSTRAINT site_content_intro_em_length CHECK (char_length(btrim(intro_head_em)) BETWEEN 1 AND 120),
CONSTRAINT site_content_intro_copy_length CHECK (char_length(btrim(intro_copy)) BETWEEN 1 AND 1500),
CONSTRAINT site_content_manifesto_copy_length CHECK (char_length(btrim(manifesto_copy)) BETWEEN 1 AND 1500)
);

ALTER TABLE public.site_content ADD COLUMN IF NOT EXISTS featured_essay_id uuid REFERENCES public.essays(id) ON DELETE SET NULL;

-- Seed only the existing Stage 1 copy (no fake essays or engagement data).
INSERT INTO public.site_content (id) VALUES ('main') ON CONFLICT (id) DO NOTHING;

-- 1.9 Newsletter subscribers (case-insensitive unique emails + unsubscribe support).
CREATE TABLE IF NOT EXISTS public.newsletter_subscribers (
id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
email text NOT NULL UNIQUE,
unsubscribed_at timestamptz,
created_at timestamptz NOT NULL DEFAULT now(),
updated_at timestamptz NOT NULL DEFAULT now(),
CONSTRAINT newsletter_email_valid CHECK (char_length(email) BETWEEN 5 AND 254 AND email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')
);

ALTER TABLE public.newsletter_subscribers ADD COLUMN IF NOT EXISTS unsubscribed_at timestamptz;

CREATE INDEX IF NOT EXISTS newsletter_active_idx ON public.newsletter_subscribers (created_at DESC) WHERE unsubscribed_at IS NULL;


-- 2. ROLE HELPER FUNCTIONS & OWNER RPC


-- 2.1 Non-recursive role helper: returns ONLY auth.uid()'s role (NULL for anon).
CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
SELECT ur.role
FROM public.user_roles ur
WHERE auth.uid() IS NOT NULL
AND ur.user_id = auth.uid();
$$;

REVOKE ALL ON FUNCTION public.current_user_role() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.current_user_role() TO anon, authenticated;

-- 2.2 Boolean role helpers for RLS policies and Storage policies.
CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
SELECT COALESCE(public.current_user_role() = 'owner', false);
$$;

REVOKE ALL ON FUNCTION public.is_owner() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_owner() TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.is_publisher_or_owner()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
SELECT COALESCE(public.current_user_role() IN ('publisher', 'owner'), false);
$$;

REVOKE ALL ON FUNCTION public.is_publisher_or_owner() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_publisher_or_owner() TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.is_member()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
SELECT COALESCE(public.current_user_role() = 'member', false);
$$;

REVOKE ALL ON FUNCTION public.is_member() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_member() TO anon, authenticated;

-- 2.3 Owner-only RPC for promoting/demoting other users between 'member' and 'publisher'.
CREATE OR REPLACE FUNCTION public.set_user_role(
p_target_user_id uuid,
p_new_role text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
v_caller_id uuid := auth.uid();
v_target_current_role text;
BEGIN
IF v_caller_id IS NULL OR NOT public.is_owner() THEN
RAISE EXCEPTION 'Only the owner can manage user roles';
END IF;

IF p_target_user_id IS NULL THEN
RAISE EXCEPTION 'Target user_id is required';
END IF;

IF p_target_user_id = v_caller_id THEN
RAISE EXCEPTION 'Owner cannot modify or demote their own role';
END IF;

IF p_new_role IS NULL OR p_new_role NOT IN ('member', 'publisher') THEN
RAISE EXCEPTION 'Role must be either member or publisher';
END IF;

SELECT ur.role INTO v_target_current_role
FROM public.user_roles ur
WHERE ur.user_id = p_target_user_id
FOR UPDATE;

IF NOT FOUND THEN
RAISE EXCEPTION 'Target user role record not found';
END IF;

IF v_target_current_role = 'owner' THEN
RAISE EXCEPTION 'Owner role cannot be modified through client API requests';
END IF;

UPDATE public.user_roles
SET role = p_new_role,
assigned_by = v_caller_id,
updated_at = now()
WHERE user_id = p_target_user_id;
END;
$$;

REVOKE ALL ON FUNCTION public.set_user_role(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_user_role(uuid, text) TO authenticated;


-- 3. TRIGGER FUNCTIONS


-- 3.1 Auto-create profile + hardcoded 'member' role on signup.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
v_display_name text;
BEGIN
v_display_name := NULLIF(btrim(NEW.raw_user_meta_data ->> 'display_name'), '');
v_display_name := COALESCE(btrim(left(v_display_name, 80)), 'Reader');

INSERT INTO public.profiles (id, display_name)
VALUES (NEW.id, v_display_name)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.user_roles (user_id, role, assigned_by)
VALUES (NEW.id, 'member', NULL)
ON CONFLICT (user_id) DO NOTHING;

RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

-- 3.2 Normalize optional profile fields on insert.
CREATE OR REPLACE FUNCTION public.prepare_profile_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
NEW.display_name := btrim(NEW.display_name);
IF NEW.username IS NOT NULL THEN
NEW.username := NULLIF(lower(btrim(NEW.username)), '');
END IF;
IF NEW.avatar_url IS NOT NULL THEN
NEW.avatar_url := NULLIF(btrim(NEW.avatar_url), '');
END IF;
IF NEW.bio IS NOT NULL THEN
NEW.bio := NULLIF(btrim(NEW.bio), '');
END IF;
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.prepare_profile_insert() FROM PUBLIC, anon, authenticated;

-- 3.3 Lock immutable profile columns and normalize edits.
CREATE OR REPLACE FUNCTION public.protect_profile_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
IF NEW.id IS DISTINCT FROM OLD.id THEN
RAISE EXCEPTION 'Profile id cannot be changed';
END IF;
IF NEW.created_at IS DISTINCT FROM OLD.created_at THEN
RAISE EXCEPTION 'Profile created_at cannot be changed';
END IF;

NEW.display_name := btrim(NEW.display_name);
IF NEW.username IS NOT NULL THEN
NEW.username := NULLIF(lower(btrim(NEW.username)), '');
END IF;
IF NEW.avatar_url IS NOT NULL THEN
NEW.avatar_url := NULLIF(btrim(NEW.avatar_url), '');
END IF;
IF NEW.bio IS NOT NULL THEN
NEW.bio := NULLIF(btrim(NEW.bio), '');
END IF;

NEW.updated_at := now();
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.protect_profile_columns() FROM PUBLIC, anon, authenticated;

-- 3.4 Protect user_roles using PostgreSQL's real executing role (current_user).
-- MUST remain SECURITY INVOKER so direct anon/authenticated writes fail while
-- SECURITY DEFINER functions (handle_new_user, set_user_role) and SQL Editor work.
-- Client API sessions can never grant, modify, or delete an 'owner' row.
CREATE OR REPLACE FUNCTION public.protect_user_roles()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
v_api_role text := NULLIF(auth.role(), '');
BEGIN
IF current_user IN ('anon', 'authenticated') THEN
RAISE EXCEPTION 'Direct writes to user_roles are forbidden; use set_user_role()';
END IF;

IF TG_OP = 'DELETE' THEN
IF OLD.role = 'owner' AND v_api_role IN ('anon', 'authenticated') THEN
RAISE EXCEPTION 'Owner role cannot be deleted through client API requests';
END IF;
RETURN OLD;
END IF;

IF v_api_role IN ('anon', 'authenticated') THEN
IF NEW.role = 'owner' AND (TG_OP = 'INSERT' OR OLD.role IS DISTINCT FROM 'owner') THEN
RAISE EXCEPTION 'Owner role cannot be granted through client API requests';
END IF;
IF TG_OP = 'UPDATE' AND OLD.role = 'owner' AND NEW.role IS DISTINCT FROM 'owner' THEN
RAISE EXCEPTION 'Owner cannot be demoted through client API requests';
END IF;
END IF;

IF TG_OP = 'INSERT' THEN
NEW.created_at := now();
NEW.updated_at := now();
RETURN NEW;
END IF;

IF NEW.user_id IS DISTINCT FROM OLD.user_id THEN
RAISE EXCEPTION 'user_roles.user_id cannot be changed';
END IF;
IF NEW.created_at IS DISTINCT FROM OLD.created_at THEN
RAISE EXCEPTION 'user_roles.created_at cannot be changed';
END IF;

NEW.updated_at := now();
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.protect_user_roles() FROM PUBLIC, anon, authenticated;

-- 3.5 Keep essays.featured strictly mirrored from site_content.featured_essay_id.
-- MUST remain SECURITY INVOKER so direct anon/authenticated writes to
-- essays.featured fail while sync_featured_essay_flag() (postgres) succeeds.
CREATE OR REPLACE FUNCTION public.protect_essay_featured()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
IF current_user IN ('anon', 'authenticated') THEN
IF TG_OP = 'INSERT' AND NEW.featured = true THEN
RAISE EXCEPTION 'Featured essay must be set via site_content.featured_essay_id';
ELSIF TG_OP = 'UPDATE' AND NEW.featured IS DISTINCT FROM OLD.featured THEN
-- Allow clearing featured when reverting an essay from published to draft.
IF NOT (OLD.featured = true AND NEW.featured = false AND NEW.status = 'draft') THEN
RAISE EXCEPTION 'Featured essay must be changed via site_content.featured_essay_id';
END IF;
END IF;
END IF;
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.protect_essay_featured() FROM PUBLIC, anon, authenticated;

-- 3.6 Enforce essay authorship, server-derived Publisher bylines, and safe published_at.
CREATE OR REPLACE FUNCTION public.prepare_essay_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
v_api_role text := NULLIF(auth.role(), '');
v_caller_role text := public.current_user_role();
v_profile_name text;
BEGIN
NEW.slug := lower(btrim(NEW.slug));
NEW.title := btrim(NEW.title);
NEW.category_label := btrim(NEW.category_label);
NEW.read_time := btrim(NEW.read_time);
NEW.summary := btrim(NEW.summary);
IF NEW.cover_url IS NOT NULL THEN
NEW.cover_url := NULLIF(btrim(NEW.cover_url), '');
END IF;

IF TG_OP = 'INSERT' THEN
IF v_api_role IN ('anon', 'authenticated') THEN
IF auth.uid() IS NULL OR v_caller_role NOT IN ('publisher', 'owner') THEN
RAISE EXCEPTION 'Only publishers or the owner can create essays';
END IF;

IF v_caller_role = 'publisher' THEN
IF NEW.author_id IS NULL THEN
NEW.author_id := auth.uid();
ELSIF NEW.author_id IS DISTINCT FROM auth.uid() THEN
RAISE EXCEPTION 'Publishers can only create essays under their own author_id';
END IF;
NEW.featured := false;
ELSIF NEW.author_id IS NULL THEN
NEW.author_id := auth.uid();
END IF;
END IF;

-- Non-owner bylines are always derived from profiles; Owners may set editorial bylines.
IF (v_api_role IN ('anon', 'authenticated') AND v_caller_role IS DISTINCT FROM 'owner')
OR NULLIF(btrim(NEW.byline), '') IS NULL THEN
SELECT p.display_name INTO v_profile_name
FROM public.profiles p
WHERE p.id = NEW.author_id;

IF v_profile_name IS NULL THEN
RAISE EXCEPTION 'Author profile not found';
END IF;
NEW.byline := v_profile_name;
ELSE
NEW.byline := btrim(NEW.byline);
END IF;

-- published_at rules on INSERT
IF NEW.status = 'draft' THEN
NEW.published_at := NULL;
NEW.featured := false;
ELSIF v_api_role IN ('anon', 'authenticated') AND v_caller_role IS DISTINCT FROM 'owner' THEN
NEW.published_at := now();
ELSE
NEW.published_at := COALESCE(NEW.published_at, now());
END IF;

NEW.created_at := now();
NEW.updated_at := now();
RETURN NEW;
END IF;

-- UPDATE
IF NEW.id IS DISTINCT FROM OLD.id THEN
RAISE EXCEPTION 'Essay id cannot be changed';
END IF;
IF NEW.created_at IS DISTINCT FROM OLD.created_at THEN
RAISE EXCEPTION 'Essay created_at cannot be changed';
END IF;

IF v_api_role IN ('anon', 'authenticated') THEN
IF v_caller_role NOT IN ('publisher', 'owner') THEN
RAISE EXCEPTION 'Only publishers or the owner can update essays';
END IF;

IF v_caller_role = 'publisher' AND OLD.author_id IS DISTINCT FROM auth.uid() THEN
RAISE EXCEPTION 'Publishers can only edit their own essays';
END IF;

IF NEW.author_id IS DISTINCT FROM OLD.author_id THEN
RAISE EXCEPTION 'Essay author_id cannot be changed';
END IF;

IF v_caller_role IS DISTINCT FROM 'owner' THEN
SELECT p.display_name INTO v_profile_name
FROM public.profiles p
WHERE p.id = OLD.author_id;
IF v_profile_name IS NOT NULL THEN
NEW.byline := v_profile_name;
END IF;
ELSE
NEW.byline := COALESCE(NULLIF(btrim(NEW.byline), ''), OLD.byline);
END IF;
ELSE
NEW.byline := COALESCE(NULLIF(btrim(NEW.byline), ''), OLD.byline);
END IF;

-- published_at rules on UPDATE: prevent non-owners from rewriting published timestamps.
IF NEW.status = 'draft' THEN
NEW.featured := false;
IF v_api_role IN ('anon', 'authenticated') AND v_caller_role IS DISTINCT FROM 'owner' THEN
NEW.published_at := OLD.published_at;
END IF;
ELSIF OLD.status = 'draft' AND NEW.status = 'published' THEN
IF v_api_role IN ('anon', 'authenticated') AND v_caller_role IS DISTINCT FROM 'owner' THEN
NEW.published_at := COALESCE(OLD.published_at, now());
ELSE
NEW.published_at := COALESCE(NEW.published_at, OLD.published_at, now());
END IF;
ELSIF OLD.status = 'published' AND NEW.status = 'published' THEN
IF v_api_role IN ('anon', 'authenticated') AND v_caller_role IS DISTINCT FROM 'owner' THEN
IF NEW.published_at IS DISTINCT FROM OLD.published_at THEN
RAISE EXCEPTION 'Only the owner can change published_at on a published essay';
END IF;
ELSE
NEW.published_at := COALESCE(NEW.published_at, OLD.published_at, now());
END IF;
END IF;

-- Avoid bumping updated_at when only the mirrored featured flag changed.
IF NEW.featured IS DISTINCT FROM OLD.featured
AND NEW.slug IS NOT DISTINCT FROM OLD.slug
AND NEW.author_id IS NOT DISTINCT FROM OLD.author_id
AND NEW.byline IS NOT DISTINCT FROM OLD.byline
AND NEW.title IS NOT DISTINCT FROM OLD.title
AND NEW.category IS NOT DISTINCT FROM OLD.category
AND NEW.category_label IS NOT DISTINCT FROM OLD.category_label
AND NEW.read_time IS NOT DISTINCT FROM OLD.read_time
AND NEW.cover_url IS NOT DISTINCT FROM OLD.cover_url
AND NEW.summary IS NOT DISTINCT FROM OLD.summary
AND NEW.body IS NOT DISTINCT FROM OLD.body
AND NEW.status IS NOT DISTINCT FROM OLD.status
AND NEW.published_at IS NOT DISTINCT FROM OLD.published_at THEN
NEW.updated_at := OLD.updated_at;
ELSE
NEW.updated_at := now();
END IF;

RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.prepare_essay_write() FROM PUBLIC, anon, authenticated;

-- 3.7 Clear site_content.featured_essay_id if that essay reverts to draft or is deleted.
CREATE OR REPLACE FUNCTION public.sync_site_content_on_unpublish()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
IF TG_OP = 'DELETE' THEN
UPDATE public.site_content
SET featured_essay_id = NULL
WHERE id = 'main'
AND featured_essay_id = OLD.id;
RETURN OLD;
END IF;

IF OLD.status = 'published' AND NEW.status = 'draft' THEN
UPDATE public.site_content
SET featured_essay_id = NULL
WHERE id = 'main'
AND featured_essay_id = NEW.id;
END IF;

RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_site_content_on_unpublish() FROM PUBLIC, anon, authenticated;

-- 3.8 Auto-create zeroed essay_stats row on essay insert (runs as definer).
CREATE OR REPLACE FUNCTION public.init_essay_stats()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
INSERT INTO public.essay_stats (essay_id)
VALUES (NEW.id)
ON CONFLICT (essay_id) DO NOTHING;
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.init_essay_stats() FROM PUBLIC, anon, authenticated;

-- 3.9 Block direct API writes to essay_stats using PostgreSQL's real current_user.
-- MUST remain SECURITY INVOKER so direct anon/authenticated writes fail while
-- SECURITY DEFINER triggers and future server-side RPCs succeed.
CREATE OR REPLACE FUNCTION public.protect_essay_stats()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
IF current_user IN ('anon', 'authenticated') THEN
RAISE EXCEPTION 'Direct writes to essay_stats are forbidden';
END IF;

IF TG_OP = 'DELETE' THEN
RETURN OLD;
END IF;

IF TG_OP = 'UPDATE' THEN
IF NEW.essay_id IS DISTINCT FROM OLD.essay_id THEN
RAISE EXCEPTION 'essay_stats.essay_id cannot be changed';
END IF;
IF NEW.created_at IS DISTINCT FROM OLD.created_at THEN
RAISE EXCEPTION 'essay_stats.created_at cannot be changed';
END IF;
END IF;

NEW.updated_at := now();
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.protect_essay_stats() FROM PUBLIC, anon, authenticated;

-- 3.10 Maintain essay_stats counts from likes, saves, and visible comments (runs as definer).
CREATE OR REPLACE FUNCTION public.sync_essay_stats_counts()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
IF TG_TABLE_NAME = 'likes' THEN
IF TG_OP = 'INSERT' THEN
UPDATE public.essay_stats
SET likes_count = likes_count + 1
WHERE essay_id = NEW.essay_id;
ELSIF TG_OP = 'DELETE' THEN
UPDATE public.essay_stats
SET likes_count = GREATEST(0, likes_count - 1)
WHERE essay_id = OLD.essay_id;
END IF;
ELSIF TG_TABLE_NAME = 'saves' THEN
IF TG_OP = 'INSERT' THEN
UPDATE public.essay_stats
SET saves_count = saves_count + 1
WHERE essay_id = NEW.essay_id;
ELSIF TG_OP = 'DELETE' THEN
UPDATE public.essay_stats
SET saves_count = GREATEST(0, saves_count - 1)
WHERE essay_id = OLD.essay_id;
END IF;
ELSIF TG_TABLE_NAME = 'comments' THEN
IF TG_OP = 'INSERT' AND NEW.hidden_at IS NULL THEN
UPDATE public.essay_stats
SET comments_count = comments_count + 1
WHERE essay_id = NEW.essay_id;
ELSIF TG_OP = 'DELETE' AND OLD.hidden_at IS NULL THEN
UPDATE public.essay_stats
SET comments_count = GREATEST(0, comments_count - 1)
WHERE essay_id = OLD.essay_id;
ELSIF TG_OP = 'UPDATE' THEN
IF OLD.hidden_at IS NULL AND NEW.hidden_at IS NOT NULL THEN
UPDATE public.essay_stats
SET comments_count = GREATEST(0, comments_count - 1)
WHERE essay_id = NEW.essay_id;
ELSIF OLD.hidden_at IS NOT NULL AND NEW.hidden_at IS NULL THEN
UPDATE public.essay_stats
SET comments_count = comments_count + 1
WHERE essay_id = NEW.essay_id;
END IF;
END IF;
END IF;

IF TG_OP = 'DELETE' THEN
RETURN OLD;
END IF;
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_essay_stats_counts() FROM PUBLIC, anon, authenticated;

-- 3.11 Enforce Member-only commenting, published targets, server-derived author_name,
-- and Owner-only hidden_at moderation. Owner and Publisher cannot comment.
CREATE OR REPLACE FUNCTION public.guard_comments()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
v_api_role text := NULLIF(auth.role(), '');
v_caller_role text := public.current_user_role();
v_user_role text;
v_display_name text;
v_essay_status text;
BEGIN
IF TG_OP = 'INSERT' THEN
IF v_api_role IN ('anon', 'authenticated') AND (auth.uid() IS NULL OR NEW.user_id IS DISTINCT FROM auth.uid()) THEN
RAISE EXCEPTION 'Comments must be posted by the authenticated user';
END IF;

SELECT ur.role INTO v_user_role
FROM public.user_roles ur
WHERE ur.user_id = NEW.user_id;

IF v_user_role IS DISTINCT FROM 'member' THEN
RAISE EXCEPTION 'Only authenticated member accounts may comment';
END IF;

SELECT e.status INTO v_essay_status
FROM public.essays e
WHERE e.id = NEW.essay_id;

IF v_essay_status IS DISTINCT FROM 'published' THEN
RAISE EXCEPTION 'Comments are only allowed on published essays';
END IF;

SELECT p.display_name INTO v_display_name
FROM public.profiles p
WHERE p.id = NEW.user_id;

IF v_display_name IS NULL THEN
RAISE EXCEPTION 'Author profile not found';
END IF;

NEW.author_name := v_display_name;
NEW.body := btrim(NEW.body);
NEW.hidden_at := NULL;
NEW.hidden_by := NULL;
NEW.created_at := now();
NEW.updated_at := now();
RETURN NEW;
END IF;

-- UPDATE
IF NEW.id IS DISTINCT FROM OLD.id
OR NEW.essay_id IS DISTINCT FROM OLD.essay_id
OR NEW.user_id IS DISTINCT FROM OLD.user_id
OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
RAISE EXCEPTION 'Comment metadata cannot be changed';
END IF;

IF NEW.hidden_at IS DISTINCT FROM OLD.hidden_at THEN
  IF v_api_role IN ('anon', 'authenticated') AND v_caller_role IS DISTINCT FROM 'owner' THEN
    RAISE EXCEPTION 'Only the owner can hide or restore comments';
  END IF;
  -- Record the authenticated Owner who performed moderation; clear on restore.
  NEW.hidden_by := CASE WHEN NEW.hidden_at IS NULL THEN NULL ELSE auth.uid() END;
ELSE
  IF NEW.hidden_by IS DISTINCT FROM OLD.hidden_by THEN
    RAISE EXCEPTION 'hidden_by can only change when the Owner changes hidden_at';
  END IF;
  NEW.hidden_by := OLD.hidden_by;
END IF;

IF NEW.body IS DISTINCT FROM OLD.body THEN
IF v_api_role IN ('anon', 'authenticated') AND auth.uid() IS DISTINCT FROM OLD.user_id THEN
RAISE EXCEPTION 'Only the comment author can edit comment text';
END IF;

SELECT ur.role INTO v_user_role
FROM public.user_roles ur
WHERE ur.user_id = OLD.user_id;

IF v_user_role IS DISTINCT FROM 'member' THEN
RAISE EXCEPTION 'Only authenticated member accounts may edit comments';
END IF;
END IF;

SELECT p.display_name INTO v_display_name
FROM public.profiles p
WHERE p.id = OLD.user_id;

IF v_display_name IS NOT NULL THEN
NEW.author_name := v_display_name;
END IF;

NEW.body := btrim(NEW.body);
NEW.updated_at := now();
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_comments() FROM PUBLIC, anon, authenticated;

-- 3.12 Validate featured_essay_id points to a published essay.
CREATE OR REPLACE FUNCTION public.guard_site_content_featured()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
v_status text;
BEGIN
IF NEW.featured_essay_id IS NOT NULL THEN
SELECT e.status INTO v_status
FROM public.essays e
WHERE e.id = NEW.featured_essay_id;

IF v_status IS DISTINCT FROM 'published' THEN
RAISE EXCEPTION 'site_content.featured_essay_id must reference a published essay';
END IF;
END IF;
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_site_content_featured() FROM PUBLIC, anon, authenticated;

-- 3.13 Mirror site_content.featured_essay_id to essays.featured (single source of truth).
CREATE OR REPLACE FUNCTION public.sync_featured_essay_flag()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
UPDATE public.essays
SET featured = false
WHERE featured = true
AND id IS DISTINCT FROM NEW.featured_essay_id;

IF NEW.featured_essay_id IS NOT NULL THEN
UPDATE public.essays
SET featured = true
WHERE id = NEW.featured_essay_id
AND featured = false;
END IF;

RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_featured_essay_flag() FROM PUBLIC, anon, authenticated;

-- 3.14 Audit timestamp and updater for site_content.
CREATE OR REPLACE FUNCTION public.touch_site_content()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
IF NEW.id IS DISTINCT FROM OLD.id THEN
RAISE EXCEPTION 'site_content.id cannot be changed';
END IF;
IF NEW.created_at IS DISTINCT FROM OLD.created_at THEN
RAISE EXCEPTION 'site_content.created_at cannot be changed';
END IF;
NEW.updated_at := now();
IF auth.uid() IS NOT NULL THEN
NEW.updated_by := auth.uid();
END IF;
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.touch_site_content() FROM PUBLIC, anon, authenticated;

-- 3.15 Lowercase/trim newsletter emails and lock id/created_at.
CREATE OR REPLACE FUNCTION public.normalize_newsletter_email()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
NEW.email := lower(btrim(NEW.email));
IF TG_OP = 'UPDATE' THEN
IF NEW.id IS DISTINCT FROM OLD.id THEN
RAISE EXCEPTION 'newsletter_subscribers.id cannot be changed';
END IF;
IF NEW.created_at IS DISTINCT FROM OLD.created_at THEN
RAISE EXCEPTION 'newsletter_subscribers.created_at cannot be changed';
END IF;
NEW.updated_at := now();
END IF;
RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.normalize_newsletter_email() FROM PUBLIC, anon, authenticated;


-- 4. TRIGGERS (Alphabetical firing order enforced via numbered prefixes)


DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

DROP TRIGGER IF EXISTS trg_profiles_prepare_insert ON public.profiles;
CREATE TRIGGER trg_profiles_prepare_insert
BEFORE INSERT ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.prepare_profile_insert();

DROP TRIGGER IF EXISTS trg_profiles_protect_update ON public.profiles;
CREATE TRIGGER trg_profiles_protect_update
BEFORE UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.protect_profile_columns();

DROP TRIGGER IF EXISTS trg_user_roles_protect ON public.user_roles;
CREATE TRIGGER trg_user_roles_protect
BEFORE INSERT OR UPDATE OR DELETE ON public.user_roles
FOR EACH ROW EXECUTE FUNCTION public.protect_user_roles();

DROP TRIGGER IF EXISTS trg_essays_protect_featured ON public.essays;
DROP TRIGGER IF EXISTS trg_essays_01_protect_featured ON public.essays;
CREATE TRIGGER trg_essays_01_protect_featured
BEFORE INSERT OR UPDATE ON public.essays
FOR EACH ROW EXECUTE FUNCTION public.protect_essay_featured();

DROP TRIGGER IF EXISTS trg_essays_prepare_write ON public.essays;
DROP TRIGGER IF EXISTS trg_essays_02_prepare_write ON public.essays;
CREATE TRIGGER trg_essays_02_prepare_write
BEFORE INSERT OR UPDATE ON public.essays
FOR EACH ROW EXECUTE FUNCTION public.prepare_essay_write();

DROP TRIGGER IF EXISTS trg_essays_sync_site_on_unpublish ON public.essays;
CREATE TRIGGER trg_essays_sync_site_on_unpublish
AFTER UPDATE OR DELETE ON public.essays
FOR EACH ROW EXECUTE FUNCTION public.sync_site_content_on_unpublish();

DROP TRIGGER IF EXISTS trg_essays_init_stats ON public.essays;
CREATE TRIGGER trg_essays_init_stats
AFTER INSERT ON public.essays
FOR EACH ROW EXECUTE FUNCTION public.init_essay_stats();

DROP TRIGGER IF EXISTS trg_essay_stats_protect ON public.essay_stats;
CREATE TRIGGER trg_essay_stats_protect
BEFORE INSERT OR UPDATE OR DELETE ON public.essay_stats
FOR EACH ROW EXECUTE FUNCTION public.protect_essay_stats();

DROP TRIGGER IF EXISTS trg_likes_sync_stats ON public.likes;
CREATE TRIGGER trg_likes_sync_stats
AFTER INSERT OR DELETE ON public.likes
FOR EACH ROW EXECUTE FUNCTION public.sync_essay_stats_counts();

DROP TRIGGER IF EXISTS trg_saves_sync_stats ON public.saves;
CREATE TRIGGER trg_saves_sync_stats
AFTER INSERT OR DELETE ON public.saves
FOR EACH ROW EXECUTE FUNCTION public.sync_essay_stats_counts();

DROP TRIGGER IF EXISTS trg_comments_sync_stats ON public.comments;
CREATE TRIGGER trg_comments_sync_stats
AFTER INSERT OR UPDATE OR DELETE ON public.comments
FOR EACH ROW EXECUTE FUNCTION public.sync_essay_stats_counts();

DROP TRIGGER IF EXISTS trg_comments_guard ON public.comments;
CREATE TRIGGER trg_comments_guard
BEFORE INSERT OR UPDATE ON public.comments
FOR EACH ROW EXECUTE FUNCTION public.guard_comments();

DROP TRIGGER IF EXISTS trg_site_content_01_guard_featured ON public.site_content;
DROP TRIGGER IF EXISTS trg_site_content_guard_featured ON public.site_content;
CREATE TRIGGER trg_site_content_01_guard_featured
BEFORE INSERT OR UPDATE ON public.site_content
FOR EACH ROW EXECUTE FUNCTION public.guard_site_content_featured();

DROP TRIGGER IF EXISTS trg_site_content_02_touch ON public.site_content;
DROP TRIGGER IF EXISTS trg_site_content_touch ON public.site_content;
CREATE TRIGGER trg_site_content_02_touch
BEFORE UPDATE ON public.site_content
FOR EACH ROW EXECUTE FUNCTION public.touch_site_content();

DROP TRIGGER IF EXISTS trg_site_content_03_sync_featured ON public.site_content;
DROP TRIGGER IF EXISTS trg_site_content_sync_featured ON public.site_content;
CREATE TRIGGER trg_site_content_03_sync_featured
AFTER INSERT OR UPDATE ON public.site_content
FOR EACH ROW EXECUTE FUNCTION public.sync_featured_essay_flag();

DROP TRIGGER IF EXISTS trg_newsletter_normalize ON public.newsletter_subscribers;
CREATE TRIGGER trg_newsletter_normalize
BEFORE INSERT OR UPDATE ON public.newsletter_subscribers
FOR EACH ROW EXECUTE FUNCTION public.normalize_newsletter_email();


-- 5. FAIL-CLOSED SECURITY BASELINE
-- WARNING: Re-running this file AFTER 02_security.sql revokes all table
-- permissions granted by 02_security.sql. Re-run 02_security.sql afterward.


REVOKE ALL ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.user_roles FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.essays FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.essay_stats FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.likes FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.saves FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.comments FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.site_content FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.newsletter_subscribers FROM PUBLIC, anon, authenticated;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.essays ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.essay_stats ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.likes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.saves ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.comments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.site_content ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.newsletter_subscribers ENABLE ROW LEVEL SECURITY;

COMMIT;

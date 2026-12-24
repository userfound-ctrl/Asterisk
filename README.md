# Asterisk — Stage 1 (split and publish)

Static site: `index.html`, `css/`, `js/`. No build step, no Node.js.

## Upload to GitHub (browser only)
1. github.com → **New repository** → name it `asterisk`, keep it **Public or Private**, tick *Add a README* off (this one replaces it).
2. In the repository click **Add file → Upload files**.
3. Drag in **the contents of this folder**, keeping the folders (`css`, `js`) intact. Dragging the whole folder's contents preserves paths.
4. Click **Commit changes**.

Files to upload now: `index.html`, `404.html`, `favicon.svg`, `vercel.json`, `README.md`, `css/styles.css`, `js/config.js`, `js/supabase-client.js`, `js/app.js`, `js/auth.js`, `js/engagement.js`, `js/desk.js`.

## Publish on Vercel (browser only)
1. vercel.com → sign up with GitHub → **Add New… → Project** → import `asterisk`.
2. Framework preset: **Other**. Leave Build Command and Output Directory empty. Click **Deploy**.
3. Every later commit to GitHub redeploys automatically.

## Settings you can change in `js/config.js`
- `SAMPLE_ESSAYS: false` (default) — the site starts with **no essays**; the seven placeholder essays and "Dr. Maya Lin" are omitted.
- `SAMPLE_ESSAYS: true` — loads the sample essays so you can compare with the preview. Use for private testing only; set back to `false` before publishing.
- `SUPABASE_URL` / `SUPABASE_PUBLISHABLE_KEY` — empty until Stage 2. Never put a secret or service-role key in this file.

## Stage 1 notes
- Sign-in, likes, saves, comments and the desks are still **browser-only demos** (saved in each visitor's own browser). Real accounts arrive in Stage 4.
- The page is marked `noindex` so search engines skip it until launch. It is removed in Stage 8.
- Vercel Hobby is for non-commercial use only. Check the AI-training opt-out in your Vercel account settings before publishing real essays.

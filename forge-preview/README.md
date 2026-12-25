# forge-preview

Branch and pull-request previews built into the forge, beside each repo. `<forge>` below is the forge's own host name (setting `FP_GIT_HOST`).

- `https://<forge>/<owner>/<repo>/preview/<branch>/` is the site from that branch.
- `/preview/pull/<n>/` is a pull request; `/preview/<commit sha>/` is any commit.
- `https://<forge>/-/preview/` lists every site you can read, one link per branch (the **Previews** link in the top nav).
- Repo, branch and PR pages that have a site show a **Preview** button.

Everything a preview shows comes from the repo at that commit. A file missing from the repo is a 404; nothing is pulled from the live server.

## How it works

- `forge_preview.py` is a stdlib-only gateway on `127.0.0.1:3110`, run by `forge-preview.service` (DynamicUser, read-only bind of the bare repos at `/srv/forge-repos`).
- The site folder is unpacked straight from git (`git archive`) into a cache keyed by commit. Nothing is checked out or built.
- HTML gets a small banner (branch, short sha, repo link, all previews). Root-relative links (`/x`) are rewritten into the preview path.
- Caddy sends GET/HEAD for `/<owner>/<repo>/preview…` and `/-/preview*` to the gateway; everything else goes to Forgejo. The routes sit between `# forge-preview begin/end` markers that `install.sh` rewrites (source: `caddy-route.txt`).
- The forge templates `footer.tmpl` (Preview button) and `extra_links.tmpl` (nav link) live in `forgejo/templates/custom/`.

## Enabling a repo

Add `.forgejo/preview.json` on the branch:

```json
{"root": "site"}
```

`root` is the folder that holds the site. Without the file, the gateway tries `site`, `public`, `dist`, `build`, `docs` and `_site` in turn, then the repo root if it has an index.html.

## Security

- Access is the forge's own. A page load sends the visitor's Forgejo cookie to Forgejo's web routes `/user/settings` and `/repo/search` (Forgejo 15 refuses session cookies on `/api/v1`) and gets the repos that user can read. Anything else is a 404.
- Every preview response carries `Content-Security-Policy: sandbox allow-scripts allow-forms allow-popups`. The site's code runs in an opaque origin: it cannot read forge cookies or pages, and its requests do not carry the forge's SameSite=Lax session, so a branch cannot act as the visitor in the forge.
- A sandboxed page's own requests (CSS, images, scripts) carry the gateway cookie `fp_sid` (SameSite=None, Secure, HttpOnly), held in memory only. It is useless to Forgejo.
- Page loads re-check the forge login every 60 seconds; signing out of the forge (or switching user) ends the preview session. A session idle for an hour expires.
- Every response is `Cache-Control: private` so Cloudflare never stores one viewer's page, or a 404, for another viewer.

## Known limits

- The sandbox means a preview has no cookies or localStorage of its own, and Chrome will not show PDFs inline in it (open them from the repo instead).
- Root paths built by client-side JS (`fetch("/api")`) are not rewritten, and server-side routes (forms, APIs) do not run.
- The repo-home Preview button follows the repo's default branch, so that branch needs a site.

## Install / update

Put your own values in `/etc/forge-preview/install.env` first (or export them), one `NAME=value` per line. Two are required: `FP_GIT_HOST` (the forge's host name) and `FP_FORGE_DATA` (the forge's data folder). The rest are optional and listed at the top of `install.sh`: install folder, forge user, systemd slice, hidden paths, and the Caddy file, anchor line and reload command.

Copy this folder to the server and run `sudo bash install.sh`. Restart `forgejo.service` once after the templates change.
Tests: `python -m pytest tests` (19 tests).

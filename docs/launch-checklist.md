# Books launch checklist

The short version of `docs/launch-todo.md`: only what is still needed to move thegreatestbooks.org onto
this app, in the order to do it. Every status here was checked read-only against production on
2026-12-20 (last sync: 2026-12-10 19:57 UTC). `launch-todo.md` keeps the background for each step; the
section numbers in brackets point there.

**Where commands run.** Unless a step says otherwise, in a shell inside the web container:

```bash
ssh deploy@45.33.28.21
docker exec -it the-greatest-web bash      # then: bin/rails ...
```

`[laptop]` means your own machine, from the repo root. `[old server]` means `ssh ssherman@104.200.17.36`.

## A. The hostname-switch PR

Branch `worktree-books-hostname-switch`. **Merging it is cutover step C1**, because a merge deploys.
It carries:

- nginx: a server block for `thegreatestbooks.org`, and `www.` and `new.` redirecting to the same
  path on the apex. The nginx harness (`deployment/nginx/test/local-lockdown-test.sh`) covers all three.
- `deployment/scripts/generate-certs.sh`: the `thegreatestbooks.org` certificate, with `www`.
- `secrets/.env.production`: `BOOKS_DOMAIN=thegreatestbooks.org` and `BOOKS_PUBLIC_INDEXING=true`.
- Code: the book, author and review cache purges, the admin review link and the mailer's fallback
  host no longer build a URL from the whole string when `BOOKS_DOMAIN` is a comma-separated list.

Two choices differ from the old §5.2 of `launch-todo.md`, on purpose:

- **One host in `BOOKS_DOMAIN`, not a list.** `new.` redirects at nginx, so Rails never sees it.
- **Indexing goes on in the same deploy, before DNS moves.** Turning it on afterwards means Google
  fetches apex pages tagged `noindex` until a second deploy and a cache purge. Nobody can reach the
  app on the apex before DNS moves, so nothing is exposed early.

## B. Before cutover day (no downtime, any order unless noted)

1. **Save what the sync will delete. `[laptop]`** The sync makes old-site readers' lists match the old
   site, so anything they added on the new site is removed (on 2026-12-20: 254 list items from 9
   readers, one Goodreads import among them). This is read-only and keeps a copy:

   ```bash
   ssh deploy@45.33.28.21 'docker exec -i the-greatest-web bin/rails runner -' \
     < ~/launch-scripts/save_sync_deletions.rb | grep '^{' > ~/sync-deletions-$(date -u +%Y%m%dT%H%M).json
   ```

   A first copy was taken on 2026-12-21 00:08 UTC (`~/sync-deletions-20261221T0008.json`). Take
   another right before each sync; step D7 puts the rows back after the final one.

2. **Rehearsal sync.** Three commits to the sync have not run in production yet; a failure now costs
   nothing, a failure on cutover day costs downtime. A failed run changes no watermark and is safe to
   repeat. No merges to `main` and no book merges while it runs (about 10 minutes).

   ```bash
   bin/rails data_migration:sync_report     # no MISSING line; see "Expected" below
   bin/rails data_migration:sync
   bin/rails data_migration:sync_report     # every insert, update and delete is 0
   bin/rails books:goodreads_replay:apply
   bin/rails books:goodreads_replay:repair_ratings
   ```

   Expected on 2026-12-20: 15 books, 7 authors, 88 users, 362 lists, list items +3,520 / -698, reviews
   +180 / -47, 1 list deleted, `blanked_auth_uids: 1`. Held for the Goodreads re-import: 14,765 legacy
   rows, 28,742 rows here, 6,876 reviews.

3. **Review the hostname-switch PR (section A). Do not merge it.**
4. **Issue the apex certificate on the server**, before that PR merges. A merge deploys, and nginx
   crash-loops on a certificate that is not there, which takes music and games down too. The server's
   copy of `generate-certs.sh` does not know the apex until the PR deploys, so issue this one by hand.
   It is the script's own command for one certificate, and works before DNS moves. On the server (not
   in a container):

   ```bash
   sudo bash -c '
   umask 077; creds=$(mktemp)
   echo "dns_cloudflare_api_token = $(grep "^CLOUDFLARE_API_TOKEN=" /home/deploy/apps/the-greatest/.env | cut -d= -f2-)" > "$creds"
   docker run --rm -v /etc/letsencrypt:/etc/letsencrypt -v "$creds:/cloudflare.ini:ro" \
     certbot/dns-cloudflare certonly --dns-cloudflare --dns-cloudflare-credentials /cloudflare.ini \
     --dns-cloudflare-propagation-seconds 60 -d thegreatestbooks.org -d www.thegreatestbooks.org \
     --non-interactive --agree-tos --email admin@thegreatestbooks.org --cert-name thegreatestbooks.org
   rm -f "$creds"'
   sudo ls /etc/letsencrypt/live/thegreatestbooks.org/     # fullchain.pem and privkey.pem
   ```

   On 2026-12-20 the server held certificates for music, games, movies and `new.` only.
5. **Cloudflare (private repo `the-greatest-cloudflare`).** Rebase the switch-day draft PR (#21) and tick
   its "Before switch day" boxes. Do not apply it yet.
6. **Firebase CLI ready. `[laptop]`** `npx firebase-tools login`, then `npx firebase-tools projects:list`
   shows `the-greatest-books`.
7. **Five-minute checks.**
   - `https://www.goodreads.com/review/import` still has the export button.
   - A ranked book page on `new.` shows the Bookshop.org and Amazon buttons, and the Amazon link has a
     non-empty `tag=`.
   - Stripe: the legacy guard still holds (`docs/guides/stripe-account-setup.md`, section 7).
   - AdSense Privacy & messaging is published (§4 step 36).
8. **Optional tidy-up.** The 11 `reimport_author` proposals (Admin, Repair verdicts): approve or reject,
   then `bin/rails books:goodreads_reimport:apply`. Penalty 13's public description still has the old
   text (§4 step 12.2).

## C. Cutover (books is down from step 2 until step 8)

1. **Merge the hostname-switch PR.** Wait for the deploy. On the server, `docker compose ps` shows nginx
   up, and music and games load. From now `new.` redirects to the old site, so the admin is out of reach
   until DNS moves (step 6).
2. **Stop the old site. `[old server]`** First mark its ranking for the archive (step E3); the legacy
   database is read-only from this app, so this has to happen there:

   ```bash
   docker exec the-greatest-books-worker-1 bin/rails runner \
     'p RankingConfiguration.where(global: true, primary: true).pluck(:id, :name); p RankingConfiguration.where(global: true, primary: true).update_all(archived: true)'
   docker stop the-greatest-books-web-1 the-greatest-books-worker-1 the-greatest-books-cable-1
   ```

   Expect id 68, "May 2026", then `1`. The legacy database stays up: it is on the Postgres server.
3. **Save what the final sync will delete. `[laptop]`** Step B1 again, with `-e FINAL=1` after
   `docker exec -i`.
4. **The final sync.**

   ```bash
   FINAL=1 bin/rails data_migration:sync_report
   FINAL=1 bin/rails data_migration:sync
   FINAL=1 bin/rails data_migration:sync_report   # all zeros
   bin/rails books:goodreads_replay:apply
   bin/rails books:goodreads_replay:repair_ratings
   ```

5. **Old-site password accounts (V1), once.** Import before backfill. Expect 30,357 accounts.

   ```bash
   # web container
   bin/rails "firebase:export_v1_passwords[/tmp/v1-firebase-import.json]"
   # [laptop]
   ssh deploy@45.33.28.21 'docker exec the-greatest-web cat /tmp/v1-firebase-import.json' > ~/v1-firebase-import.json
   chmod 600 ~/v1-firebase-import.json
   npx firebase-tools auth:import ~/v1-firebase-import.json --hash-algo=BCRYPT --project the-greatest-books
   # web container
   DRY_RUN=1 bin/rails firebase:backfill_v1_uids
   bin/rails firebase:backfill_v1_uids
   rm /tmp/v1-firebase-import.json
   # [laptop]
   shred -u ~/v1-firebase-import.json
   ```

   Never run the import again after today: it replaces whole accounts, changed passwords included.
6. **DNS.** In Cloudflare, point the apex and `www` records at the same origin as `new` (proxied).
7. **Purge the edge cache** for the whole books zone (the old site's pages are cached under the same
   URLs). Open the apex in a private window: it is the new site.
8. **Cloudflare switch-day change (private repo).** Merge PR #21, `bin/cfrules apply thegreatestbooks.org`,
   every guard passes. If one fails, follow that PR's table; do not roll back.
9. **Smoke test.**
   - Signed out: front page, a ranked book page (page source says `index, follow`), `/ads.txt`,
     `/sitemap.xml`, `www` and `new.` both land on the apex.
   - Sign in with Google, and with an old-site email and password. Your lists are there.
   - Add a book to a list, post a review with quotes in it, apply a two-genre filter.
   - Admin: open a book, save an edit.

**Rollback.** Clean up to the end of step 4: revert the hostname-switch PR, `docker start` the three
old-site containers and set `archived` back to false. After step 5 the old-site password accounts exist
in Firebase, and how the old site's own sign-in treats them is untested, so from step 5 on fix forward.

## D. Same day, once the site is live

1. **Stripe, in this order** (`docs/guides/stripe-account-setup.md`, section 11).
   1. Delete the old site's webhook endpoint by hand in the Stripe Dashboard. Never
      `rake stripe:delete_webhooks`: it would now delete this app's endpoint.
   2. `bin/rails billing:backfill_email_stamps`
   3. Only then set `MEMBERSHIP_EMAIL_SCOPE=all` (the settings PR in step 6). The other order emails
      every old-site member a welcome at 05:00 UTC.
2. **Tidy what the final sync brought.**

   ```bash
   bin/rails books:authors:merge_unknown                      # dry run; APPLY=1 if it lists any
   DRY_RUN=1 bin/rails books:titles:repair_notes              # then without DRY_RUN
   bin/rails books:titles:clear_duplicate_subtitles           # dry run; then APPLY=1
   bin/rails "books:buy_links:import_legacy_bookshop[apply]"  # the last time
   bin/rails books:countries:cleanup                          # expect 0 actions
   bin/rails books:countries:labels                           # expect Label changes (0)
   bin/rails books:origin:codex_prompt OUT=/dev/null          # expect 0 books in the prompt
   ```

   The new books include duplicates of books already here (on 2026-12-20: *100 Anos De Solidão*, two
   copies of *The Stranger*, *Growth Of The Soil*, *Black Bag*). Merge them in the admin, then
   **Refresh Rankings** on the books primary ranking configuration.
3. **Archive the old site's final ranking** (§5.1 step 9). `bin/rails data_migration:ranking_archives`:
   expect `count: 1`, `unknown: 0`. In Admin, Ranking Archives: rename the new "May 2026" archive, and
   hide "December 2026" (and any later monthly archive; hide, do not delete).
4. **Search and analytics.** Submit `https://thegreatestbooks.org/sitemap.xml` in Search Console. GA
   Realtime: one `page_view` per page change. Ads: the anchor shows signed out, and a member's page
   makes no request to `googlesyndication.com`.
5. **News post 32 is already published** (`published_at` 2026-12-10), though `launch-todo.md` calls it a
   draft. Re-check its figures and links on the apex, add the share image and the front-page callout.
   Tell MCP users to re-add the connector at `https://thegreatestbooks.org/api/mcp`, and re-add your own
   admin connectors (Claude Code, Codex) at the apex: `new.` only redirects now, and a redirect drops the
   sign-in header.
6. **One settings PR, after the jobs from step 2 have drained:** `MEMBERSHIP_EMAIL_SCOPE=all` and
   `SIDEKIQ_CONCURRENCY=10`. It must merge after `billing:backfill_email_stamps` (step 1). Then
   `bin/rails billing:reconcile_all` and `bin/rails billing:verify_migration` (no active unattached
   memberships), and Admin, Webhook Events shows no `ignored` rows. `GOODREADS_REIMPORT_ENABLED` stays on
   until the 11 `reimport_author` proposals are decided; it does nothing while no pass runs.
7. **Put back what readers added on the new site. `[laptop]`** Only after the final sync. A dry run
   first; it prints how many rows it would restore and for which readers:

   ```bash
   { echo "SAVED_JSON = <<'SYNC_JSON'"; cat ~/sync-deletions-*.json; echo "SYNC_JSON"; \
     cat ~/launch-scripts/restore_sync_deletions.rb; } \
     | ssh deploy@45.33.28.21 'docker exec -i the-greatest-web bin/rails runner -'
   ```

   Then the same with `docker exec -i -e APPLY=1`. It restores only rows added on the new site (by
   hand, or by a Goodreads import made there), through the site's own add-to-list code, and leaves
   alone what a reader removed on the old site. Then `bin/rails user_favorites_lists:rebuild`.

## E. First week

- Finish the old site's failed Goodreads imports: `DRY_RUN=1 bin/rails books:goodreads_replay:finish_legacy`,
  then `bin/rails "books:goodreads_replay:finish_legacy[1]"` one at a time (§5.1 step 4).
- The one reader on the wrong Grabiński book (§5.1 step 8).
- Daily: `docker stats --no-stream` and `uptime` on the web server. Size down after two quiet weeks (§5.3).
- Remove the `LEGACY_R2_*` credentials, take the old server's IP out of `OPENSEARCH_ALLOWED_IPS`, shut
  the old server down, and work the after-launch list in the Cloudflare repo.

## F. Left out on purpose

None of these block the launch. Each stays in `launch-todo.md` under the number shown.

| Item | Where | State on 2026-12-20 |
|---|---|---|
| Verification of post-import books, recheck | §4 step 8 | not run |
| WorldCat genre backfill | §4 step 9 | not run (0 links) |
| Origins and categories paced backfill, fact check queue | §4 step 10 | not started |
| Macmillan publisher intake | §4 step 11 | not enabled |
| Re-audits of lists 794 and 32, `location_specific` audit | §4 steps 12.3, 37 | open |
| Unapproved lists | list wizard | 50 waiting |
| Duplicate queue, match decisions queue | §4 steps 13, 39 | 4 pending, ongoing |
| User-added books checks | §4 step 14 | 139 waiting for details |
| Recommendations shelf cap | §4 step 17 | code work |
| Amazon enrichment, identifier repair, buy-link backfill | §4 steps 19, 24, 26 | not recorded |
| Book and author AI enrichment beyond ranked | §4 steps 20, 22 | decide later |
| Adaptations, first-pass duplicate entries, empty import-made books | §4 steps 21, 23; §5.1 step 6 | no design |
| Cover junk removal, promotion, agent queue | §4 steps 30-32, 34 | sweep is on |

**Already done, no action:** switch-over and weekly syncs, both re-import passes, the web server resize
and five Puma processes, year rankings (57 year configurations), the primary ranking's rename
("Primary Rankings"), book origins, cover sweep on, author duplicate checks on, ads on with the grid
slot set, `/ads.txt` answering on `new.`, GA Enhanced measurement.

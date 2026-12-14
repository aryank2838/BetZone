# BetZone

BetZone is a Vite + React + TypeScript frontend backed by Supabase Auth, Postgres, and private Storage.

## Local setup

1. Install Node.js and npm.
2. Install dependencies with `npm install`.
3. Create a local `.env` from `.env.example` and set `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`, and `VITE_SITE_URL`. These are public frontend configuration values; never put a service-role key in the frontend.
4. Start the frontend with `npm run dev`.

Useful checks:

```sh
npm run lint
npm run typecheck
npm test
npm run build
```

`npm run build` is a production build and fails on purpose when:

- `VITE_SUPABASE_URL` or `VITE_SITE_URL` is empty, invalid, or a placeholder (`example.supabase.co`, `localhost`, `127.0.0.1`, `*.example`, `your-*`);
- a legal page still contains `[OWNER/LAWYER TO REPLACE]`. For a staging build only, set `ALLOW_PLACEHOLDER_LEGAL=1`; the build then prints a warning. Never deploy such a build to production.

For a local check without real values, use clearly named dummy values, for example `ALLOW_PLACEHOLDER_LEGAL=1 VITE_SUPABASE_URL=https://dummy-project-ref.supabase.co VITE_SUPABASE_ANON_KEY=dummy-anon-key VITE_SITE_URL=https://staging.betzone-dummy.test npm run build`, then rebuild with the real values before deploying. A build missing `VITE_SUPABASE_URL` or `VITE_SUPABASE_ANON_KEY` at runtime shows a plain "App is not configured" page instead of crashing.

Database regression tests are in `supabase/tests/`. Start a disposable local Supabase stack, reset it to apply migrations, then run the SQL scripts with `psql` as the `postgres` role:

```sh
supabase start
supabase db reset
DB=postgresql://postgres:postgres@127.0.0.1:54322/postgres
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/database_regressions.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/signup_protection.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/email_verification.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/funnel_and_reminders.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/referrals.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/first_deposit_bonus.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/sports_pools.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/admin_bets_board.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/lottery_sales.sql
psql "$DB" -v ON_ERROR_STOP=1 -f supabase/tests/function_privilege_audit.sql
DATABASE_URL="$DB" bash supabase/tests/concurrency.sh
```

The database regression test is transactional and rolls back its fixture data; its user flows (bet, deposit request, withdrawal request, `get_my_bets`, storage uploads) also run under `SET LOCAL ROLE authenticated`. The function privilege audit must run as `postgres` (`information_schema.routines.routine_definition` is NULL for functions you do not own, so it checks catalog privileges). It fails if `anon` or `authenticated` can execute any public function missing from its explicit allowlist, if a default ACL still grants `EXECUTE` on new functions, or if a probe function created during the audit is client-executable; both of its result queries must return zero rows. `concurrency.sh` runs parallel sessions against the disposable database; see `supabase/tests/CONCURRENCY.md`.

## Betting history

The selection screen shows a confirmation slip before submitting. Per-pick and per-submit limits are enforced by the database; the interface reads the same values from `get_public_rules` (one internal `internal_rule_constants()` function feeds `submit_selection`, `request_withdrawal`, `request_add_funds` and `get_public_rules`, so they cannot drift). Game cutoffs use timestamps from the database, so countdowns do not depend on the device clock. Each bet window shows "Open · closes in H:MM:SS" while `open_bets_open`/`close_bets_open` is true and "Closed · opens at HH:MM IST" otherwise (the server's next cutoff already points at tomorrow once today's has passed).

Bets and settlement take locks in one order: round lock (shared for bets, exclusive for settlement) → bet-type lock (bets only) → profile row. The bet-type lock serializes the per-number liability check, so parallel bets on one number cannot exceed `max_number_liability`. A bet that straddles IST midnight between taking the round lock and resolving its round is rejected with "Please try again."

Signed-in users can open **My bets** from the dashboard, balance, or wallet pages to review their own submitted picks and outcomes. History pages by round, so each page contains every bet type of each round, with server-computed staked, won and pending-stake totals. "Net" counts only settled stakes; pending stakes are shown separately and are not counted as losses. Results remain pending until the relevant payout phase is processed. Past results are available under each game card and are shown without statistics or predictions.

## Deposits, requests, and statements

The add-funds form provides a UPI QR code and payment steps, then validates the payment reference before submitting. Deposit and withdrawal requests show their review status and rejection reasons; pending requests refresh periodically. Admins can configure an optional expected-approval note. The wallet page can download a CSV statement containing only the user's ledger date, transaction type, delta, game, bet type, and round date. Ledger lists and the CSV page with a keyset on `(created_at, id)`, so payouts that share a settlement timestamp are neither skipped nor duplicated. CSV number cells stay numeric (a delta of `-10` is written as `-10`); string cells that start with `=`, `+`, `-`, `@`, tab or carriage return (after leading whitespace) are prefixed with `'`.

## Responsible play, terms, and support

Signed-in users can set daily deposit and net-loss limits; reductions take effect immediately, while increases and removals are scheduled 24 hours later. Cooldowns and self-exclusions are database-enforced. Self-exclusion cannot be lifted by administrators in the normal UI; after the period expires, contact support for help. Betting and deposit requests are checked against active restrictions on the server.

Signup and existing accounts require age confirmation and acceptance of the Terms and Privacy Policy (current version: `TERMS_VERSION` in `src/lib/terms.ts`). When `TERMS_VERSION` changes, the app shows the terms screen again to every user whose `profiles.terms_version` differs, until they accept the new version; the server keeps accepting any earlier acceptance for betting and deposits, so a deploy never locks users out. `get_public_rules()` reports the version as `current_terms_version` (from `internal_rule_constants()`); keep the two in sync. Accepted terms are required for betting and deposits but **not** for withdrawing your own balance (ban, turnover and withdrawal limits still apply); the terms screen offers withdrawal, Log out and Help. Counsel should confirm this policy. The Terms, Privacy Policy and Contact pages (`src/components/LegalPage.tsx`) contain owner-supplied text (support email in `SUPPORT_EMAIL`); counsel should still review them before real-money launch. If any `[OWNER/LAWYER TO REPLACE]` placeholder is reintroduced, production builds fail (`vite/legalGuard.ts`).

The inactivity timeout is 30 minutes, with a warning during the final 60 seconds. Activity is handled at most once per second and shared across tabs through `localStorage`, so an idle tab does not sign out a session that is active in another tab. Profile refreshes (after a bet, a request status change, or supabase-js re-emitting `SIGNED_IN` when a tab regains focus) update data in the background and never unmount the current screen or clear half-filled forms.

English, Hindi, and Marathi are included. Every player screen is translated; the Terms and Privacy Policy and the admin panel stay in English. Hindi and Marathi use everyday wording with the English words players already use (बेट, बैलेंस/बॅलन्स, UPI, UTR); each file starts with its glossary, so new text should follow it. The language choice is stored in `localStorage` when available (the app still works if storage is blocked) and sets `<html lang>`. Numbers and dates re-render in the selected locale.

Users can contact configured support channels or create a problem report through Help. Admins review and close support tickets from the Support tab.

## Backups and restore drill

Enable the daily database backups offered by the Supabase plan in the project's **Database → Backups** settings and verify the retention window for that plan. Restrict backup access to the project owners and keep a separate record of the project reference and the latest successful backup time; never store database credentials in this repository.

Restore procedure:

1. Choose a recent backup in the Supabase Dashboard and restore it to a new, isolated recovery project (do not overwrite production during a drill).
2. Wait for the restore to finish, then verify the restored schema and migration history, sign-in, a read-only balance/profile query, and the database regression and privilege-audit scripts in `supabase/tests/`.
3. Confirm that Storage objects needed by the app are present or recover them from the separately managed Storage backup.
4. Record the backup timestamp, restore duration, test results, and any missing data. Only switch production traffic after an owner approves the recovery.

**Restore drill status:** this procedure has not yet been executed in this environment. Complete and record a drill in an isolated Supabase project before relying on it for production recovery. Database restore requires Supabase project-owner access and is not something the frontend build can test.

## Admin reports and reconciliation

The admin result form provides a read-only payout preview and requires typing the patti before posting. Posting pays winners immediately and cannot be undone. Round exposure shows the ten highest potential payouts per bet type, full stake totals, and reporting-only combined worst-case payouts for each settlement phase (open: `single_open` + `patti_open`; close: `single_close` + `patti_close` + `jodi`); these are not enforced. Game lists in the admin UI come from the configured schedule, and the Results round date defaults from the selected game's schedule. Request and user lists filter and paginate through admin RPCs. User details show readable rows (ledger, bets, deposits, withdrawals, tickets), omit email, hide internal ledger metadata such as UPI IDs, and cap each history section.

High-risk admin actions ask for confirmation first: **Approve & credit** (shows user, amount, UTR, and whether the screenshot was opened), **withdrawal Approve** (shows user, amount and UPI ID with "Only approve after you have sent this payment. Approving marks it as paid."), **Ban/Unban**, **Make/Remove admin** (granting requires typing `ADMIN`), **balance adjustments** (target, change, resulting balance and reason), and **merchant UPI ID changes** (old → new; requires typing `CHANGE UPI`). The Settings tab shows "Last changed {time} by {name}" for each setting.

The Reports tab exports an injection-safe CSV. For each game it reports `total_staked`, `total_paid_out` and `gaming_revenue` (= staked − paid out). The `ALL` row also reports `approved_deposits`, `approved_withdrawals` and `net_cash` (= deposits − withdrawals) as separate fields; deposits are never added to gaming revenue. All report dates are interpreted in IST.

Ledger reconciliation compares each balance with its ledger. When it was introduced, any pre-existing difference per user was stored as a legacy opening balance (`user_ledger_opening_balances`). These rows are **not** evidence that balances were correct: they may hide historical errors and should be investigated. The Reports tab always shows "Legacy opening balances: N users, total X" and the per-user rows, separately from current mismatches; balances are never adjusted automatically. Users created after that migration never receive an opening-balance row (checked by the regression suite).

## Database migrations

The canonical schema changes are the ordered SQL files in `supabase/migrations/`. For a fresh local database, start Supabase locally and run `supabase db reset`. To apply pending migrations to a linked project, first verify the Supabase CLI is linked to the intended project and review its migration status, then run `supabase db push`. Applying migrations changes the target database; do not do so until the target is confirmed.

Do not edit migrations that may already have been applied. Add a new timestamped migration for future schema changes. `supabase/baseline/README.md` describes the intended current schema; a squashed baseline dump is intentionally deferred until the migration chain is stable.

Every client-callable function is `SECURITY DEFINER` with `SET search_path = public, pg_temp`, checks `auth.uid() IS NULL` first, revokes `EXECUTE` from `PUBLIC` and `anon`, and grants it to `authenticated` explicitly (admin functions also check `is_current_user_admin()`). Default privileges no longer grant `EXECUTE` on new functions to `PUBLIC`, `anon` or `authenticated`, so a function added later is not callable until a migration grants it. Note that the global `REVOKE ... FROM PUBLIC` default (migration `20261111090000`) also applies to functions the `postgres` role creates in other schemas, including extensions it installs later; grant `EXECUTE` explicitly where clients need one. No public function name is overloaded.

## First admin

Create every account, including admins, by signing up in the app. Users created in the Supabase Dashboard (**Authentication → Add user**) have no terms-acceptance metadata, so the signup trigger rejects them with "Database error saving new user". After the user has signed up and confirmed their email, get their Auth user UUID and run this once in the intended project's Supabase SQL Editor:

```sql
UPDATE public.profiles
SET is_admin = true
WHERE id = '<uuid>';
```

Only a trusted project owner should grant the first admin role. Use the user's verified Auth UUID, keep the SQL Editor session private, and confirm the expected profile before executing the statement.

## Deleting users and account deletion requests

Users are never deleted to close an account: **admins ban instead** (Users tab → Ban). The `user_id` foreign keys of `point_ledger`, `withdrawals`, `add_funds_requests` and `selections` are `ON DELETE RESTRICT` (migration `20261111120000`), so deleting an Auth user who has any money or bet history fails, and that history is kept for audits, disputes and reconciliation. Users without such history (for example, never-confirmed signups) can still be deleted; `profiles`, `user_limits`, `support_tickets` and `user_ledger_opening_balances` still cascade.

Account deletion requests (for example under privacy law) need a **manual process** run by the project owner: verify the requester, settle or refund any remaining balance, ban the account, and decide with counsel which personal data can be erased or anonymised and which financial records must be retained. There is no in-app deletion.

## Support-only self-exclusion unlock

Self-exclusion must not be lifted through normal user or admin controls. It expires automatically at its stored end timestamp. If an early unlock is ever required for a documented legal/support exception, route it through the project owner and a restricted support-only operational process with identity verification and an audit record; do not expose an unlock action or direct table write in the application admin UI.

## Application settings

The admin settings allowlist includes `merchant_upi_id`, `merchant_name`, `approval_time_note`, `support_whatsapp`, `support_email`, `max_user_round_points`, and `max_number_liability`; `admin_get_settings()` returns each with its last change time and the changing admin. Fixed rule values (minimum withdrawal 100, maximum withdrawal 100000, approved-deposit minimum 100, maximum add-funds 100000, turnover multiplier 1×, maximum 5000 per pick and 20000 per submit) live in the internal `internal_rule_constants()` function and are exposed read-only through `get_public_rules`; the frontend reads its bet limits from there and only keeps the quick-stake buttons locally. User responsible-play values are stored per-user as `daily_deposit_limit` and `daily_loss_limit`.

## Sports pools (football and cricket)

Players bet Yes or No on "Will <team> win?". Yes bets and No bets go into two pools; the house never adds money. After the match the fee (`fee_percent` of the losing pool, fixed on each match when it is imported) is kept and the rest is shared among winners by stake, on top of their stake back. Betting closes at the scheduled start. Refunds go back to the exact balances the stake came from when only one side has bets, the match is postponed or cancelled, the start moves earlier than bets already placed, or no result arrives within 3 days. Admin accounts cannot bet. Bets and payouts use the `selection_submit` and `winning_payout` ledger reasons (metadata `game` = the sport), so loss limits and reports include sports; refunds use `bet_refund`.

Everything runs automatically through the `sports-sync` Edge Function, which pg_cron calls every 10 minutes (`20261117090100_sports_sync_cron.sql`). It imports matches for the selected football-data.org competitions and passes them to `sports_sync_upsert()`, which closes betting, refunds and pays out. A result is paid only after the same result has been seen for 30 minutes. Setup:

1. Deploy the function: `supabase functions deploy sports-sync --no-verify-jwt` (it checks its own `x-cron-secret` header instead of a user JWT).
2. Function secrets: `supabase secrets set SPORTS_CRON_SECRET=<random> FOOTBALL_DATA_API_KEY=<key>`.
3. Vault secrets used by the cron job: `select vault.create_secret('https://<project-ref>.supabase.co/functions/v1/sports-sync', 'sports_sync_url');` and `select vault.create_secret('<same random>', 'sports_cron_secret');`.
4. Cricket (cricketdata.org, 100 calls a day free): store the key in Vault with `select vault.create_secret('<key>', 'cricket_api_key');`. cricketdata.org resets connections from the Edge Function network, so the function asks the database to send cricket requests through pg_net (`cricket_http_get`) and reads the replies on its next run (`cricket_http_result`, which strips the echoed key and deletes the reply). The admin picks the cricket leagues in Admin → More → Sports (`sport_settings.cricket_leagues`: India senior matches, IPL, WBBL, BBL, WPL; India, IPL and WBBL start on). India series offer only India's matches; leagues offer every match, asking about the home team. The sync searches for those series twice a day (again straight after the leagues change). After each fetch it sets the series' `next_check_at` from its matches' formats and start times (`nextCricketCheck`): every 6 hours when nothing is close, hourly in the 2 hours before a start, every 2 hours during a match until it could be finishing (T20 2¾ h, ODI 6½ h, Test day 3), then every 15 minutes (Tests 30), and 15 minutes after a result until it is paid. It stops at 90 calls a day. Replies usually arrive in about 20 seconds, so the function waits for them in the same run. A cricket result is paid after it has been seen for 15 minutes (football 30). The winner is read from the result text ("India won by 22 runs"); ties and draws count as No, a Super Over winner counts as the winner, no result or abandoned is refunded, and unrecognised text is left for the admin to settle by hand. Betting closes at the earlier of `dateTimeGMT` and the start time in the status text, because the two sometimes differ. A match with no result is refunded after 7 days (Tests last up to 5).
5. Turn football and cricket on in Admin → More → Sports. That screen shows the last sync, the pools per match, and buttons to refund a match or settle it by hand if the automatic result gets stuck.

## Automatic Matka results

Kalyan, Main Bazaar, Milan Day and Milan Night results can be posted and paid automatically by the `matka-results` Edge Function, which reads dpbossss.com and sattamatkajodi.com. Neither site puts a date on its results, so a result is posted only when both sites **change** from what they showed before the result time to the same new value, keep it for at least 90 seconds, the patti and digit are valid, and betting for that phase has closed. If the sites disagree, the watch started too late to see the old value, or posting fails, the admin gets a push notification (`admin_result_check`) and posts it by hand as before; an automatic post sends `admin_result_auto`. Results posted automatically are logged in `admin_action_log` with no actor.

pg_cron calls the function every 2 minutes, only while a result is due (`auto_results_due()`, from 45 minutes before a result time). It reuses the sports-sync secrets: `SPORTS_CRON_SECRET` and the Vault secrets `sports_sync_url` (with `sports-sync` replaced by `matka-results`) and `sports_cron_secret`. Deploy with `supabase functions deploy matka-results --no-verify-jwt`.

The on/off switch and the state of the open and close result for the selected game and round are in Admin → Results (`admin_auto_results_status`). The `auto_results` setting is on unless set to `off`.

## Push notifications

Players can turn on notifications per device in Account → Notifications (or from the prompt shown after an add-money or withdrawal request). They are told when an add-money request is approved or rejected, when a withdrawal is sent or rejected, and when winnings are paid (Matka and sports; several payouts from one result become one "You won ₹X"). Text is in the language the app was set to on that device. Tapping a notification opens Money or My bets (`/?open=money`, `/?open=bets`). Logging out turns notifications off for that device. On iPhone, Web Push only works after BetZone is added to the home screen (iOS 16.4+).

How it works (`20261117200000_push_notifications.sql`): the device subscription is saved with `save_push_subscription` into `push_subscriptions`. Triggers on `add_funds_requests`, `withdrawals` and `point_ledger` (`winning_payout`) add rows to `push_outbox`, only for players with a subscription. pg_cron calls the `send-push` Edge Function every minute, but only while unsent rows exist. The function claims rows (`push_claim_outbox`), sends Web Push with VAPID (`supabase/functions/_shared/webpush.ts`, WebCrypto only), and removes expired subscriptions (`push_record_results`). Unsent rows older than 6 hours are dropped. Sending is free: browser push services do not charge.

Setup:

1. VAPID keys: the public key is `VAPID_PUBLIC_KEY` in `src/lib/push.ts`. Keep the private key out of git.
2. Deploy the function: `supabase functions deploy send-push --no-verify-jwt` (it checks its own `x-cron-secret` header).
3. Function secrets: `supabase secrets set VAPID_PUBLIC_KEY=<public> VAPID_PRIVATE_KEY=<private> VAPID_SUBJECT=https://<your-site> PUSH_CRON_SECRET=<random>`.
4. Vault secrets used by the cron job: `select vault.create_secret('https://<project-ref>.supabase.co/functions/v1/send-push', 'push_send_url');` and `select vault.create_secret('<same random>', 'push_cron_secret');`.

To replace the VAPID keys, update the function secrets and `VAPID_PUBLIC_KEY` together; devices subscribe again with the new key the next time they open the app.

## Deployment

Set the `VITE_` variables in the build environment. `VITE_SITE_URL` must be the canonical public site origin; it is used for absolute social preview image URLs. `VITE_SENTRY_DSN` is optional; error reporting remains disabled when it is empty. Events omit default PII and user identity; emails, UPI IDs, UTRs and image file names are redacted from the message, extra data, breadcrumbs and request data, while exception stack frames are kept intact. Deploy the contents of `dist/` to a static host. Configure any additional HTTP security headers at the host; CSP `frame-ancestors` is not supported in a CSP meta tag.

The Content-Security-Policy meta tag is generated at build time (`vite/securityCsp.ts`). Production builds allow `connect-src` only to the app itself, the Supabase origin and, when `VITE_SENTRY_DSN` is set, the Sentry ingest origin parsed from it; development builds additionally allow the Vite dev-server websocket on localhost.

The app includes an install manifest with PNG icons (192, 512, maskable 512), a 180 px Apple touch icon and a 1200×630 `og-image.png` for link previews; `favicon.svg` is the only SVG used by the page (the other SVGs in `public/` are the source artwork). It intentionally does not register a service worker or cache API or betting data for offline use.

## Sign-up and email verification

Players get into the app straight after signing up: in **Authentication → Providers → Email**, **Confirm email** is turned **off**. Their email is verified once, with a code, before their first withdrawal (Money → Withdraw). `request_withdrawal` refuses with `EMAIL_NOT_VERIFIED` until `profiles.email_verified_at` is set.

- The app sends the code with `supabase.auth.signInWithOtp` and checks it with `verifyOtp`, then calls `mark_email_verified()`. That function only accepts a session started from an email (JWT `amr` method `otp`, `magiclink` or `recovery`), so a password login cannot mark itself verified.
- The code arrives with the **Magic Link** email template. In **Authentication → Email Templates → Magic Link**, the template must show `{{ .Token }}` (the code). Keep **Email OTP length** at 6.
- Admins can verify a player by hand on the admin user page (**Mark email verified**); this is logged as `verify_email`.
- Changing an account's email clears the verification.
- The daily clean-up (`delete_stale_unconfirmed_users`) deletes accounts that never verified, are over 30 days old, have not logged in for 30 days and have no money or bet history.

Deploy order: push migration `20261119090000_verify_email_before_withdrawal.sql` **before** the frontend that reads `email_verified_at`, then turn off **Confirm email**.

## Refer a friend

Every player has a 6-character invite code and a link `<VITE_SITE_URL>/?ref=CODE` (home screen: copy link, share on WhatsApp). The app keeps `?ref=` from the link and fills in the optional invite-code field on sign-up; the code goes in the sign-up metadata (`referral_code`) and sets `profiles.referred_by` once. Unknown codes are ignored and never block a sign-up.

When the friend's **first** deposit is approved, the inviter gets 10% of it as play balance (`referral_bonus` ledger row; bet only, winnings withdrawable as usual): only for a first deposit of at least 100, at most 200 per friend, at most 20 rewarded friends per inviter per 30 days, and nothing for banned or admin inviters. Every outcome is recorded in `referral_rewards` (one row per friend). The rules live in `referral_rules()`. The admin user page shows who invited the player and the friends they invited.

## Signup protection

Signup protection uses normalized-email uniqueness, a disposable-domain blocklist, and Supabase Auth rate limits. There is no signup bonus: new accounts start at 0. Instead, when an admin approves a user's first deposit, the user gets 5% of it as bonus play points (at least 10, no cap; first deposits under 50 get none), recorded as a `first_deposit_bonus` ledger row. The blocklist includes about 10,000 domains from the public disposable-email-domains list. The email-normalization migration emits a database `NOTICE` listing any pre-existing normalized duplicates and creates a post-migration partial unique index instead of failing; review that notice and resolve any existing duplicates before replacing the partial index with a full unique index.

In the Supabase Dashboard, open **Authentication → Rate Limits** and set:

- **Rate limit for sending emails:** 2 per hour. This is the built-in email provider's limit; use a configured SMTP provider for production delivery.
- **Rate limit for sign-ups and sign-ins:** 10–20 requests per 5 minutes per IP. Many mobile users in India share carrier IP addresses (CGNAT), so a lower value such as 5 locks out legitimate users; start at 15 and adjust from the Auth logs.
- **Rate limit for sending SMS/OTP:** 1 message per hour. SMS is unused by BetZone.
- **Email confirmation/OTP resend interval:** 60 seconds. The frontend also waits 60 seconds between verification codes.

In **Authentication → URL Configuration**, verify the production site URL and allowed confirmation redirect URLs. In **Authentication → Providers → Email**, keep signups enabled, turn **Confirm email** off (see above), configure production SMTP, and review the confirmation email template before opening registration.

To block another domain, run as a signed-in admin through the `admin_add_blocked_domain` RPC, for example `supabase.rpc('admin_add_blocked_domain', { p_domain: 'example.test' })`. The helper lowercases and validates the domain; matching also blocks its subdomains. Do not grant clients direct access to the blocklist table.

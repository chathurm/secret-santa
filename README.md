# Version 2 — participant management update

For a new Supabase project, execute `supabase/migrations/001.sql` and then `002.sql` in that order. For an existing installation, back up the database and execute only `002.sql` once before deploying the updated frontend. The migration preserves existing assignments and converts legacy `Name (Age years - Gender)` values to structured fields. The existing private import text remains supported. Do not commit real participant data or PIN exports.

Organizer: use Manage participants to search, rename families, add families with their first recipient, add/edit/remove recipients, remove families and regenerate PINs. PIN regeneration revokes existing family sessions. Participant counts and budgets may only change in draft; corrections to names and demographics are allowed in all states. Pause blocks confirmation; resume retains numbers and assignments. Close is final unless the organizer explicitly resets the draw (which erases assignments). Refresh the family board after a status change. Age and gender are optional. Budget is a display string per recipient; multiply by quota for total. 

Validation before real use: run `npm install`, `npm test`, `npm run build`; apply migrations in a test Supabase project; verify admin-only access, add/edit/delete, legacy import, pause/resume, PIN revocation, two simultaneous confirmations, and result reveal. SQL and full browser integration were not executed in the generation environment.

---

# Christmas 2026 – Secret Santa
GitHub Pages frontend, Supabase PostgreSQL RPC backend. Default gift budget CAD $20. No real participant data is included.

## Deploy
1. Create a Supabase project. In SQL Editor run `supabase/migrations/001.sql` once on a fresh project. Do not expose the `santa` schema in API settings.
2. In Authentication > Users create an organizer with email and strong password. Disable public signups in Auth settings. Copy the organizer UUID and execute `insert into santa.admins(id) values ('YOUR-USER-UUID');` in SQL Editor.
3. Create repository `chathurm/secret-santa` and upload the contents of this folder (including hidden `.github`). For free GitHub Pages use a public repository containing code only. Never commit participant data, exported CSVs, PINs, or service-role keys.
4. In repository Settings > Secrets and variables > Actions > Variables create `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` using the project URL and public anon key (not service-role key). Settings > Pages > Source: GitHub Actions. Run Test and deploy from Actions, or push to main.
5. Open https://chathurm.github.io/secret-santa/#admin and sign in. Select the draft event, enter one family per line using `Family A, Alex, Jamie` format. Import, download PINs immediately and share each PIN privately with the responsible adult. Open draw. Share https://chathurm.github.io/secret-santa/ with families.

## Local development
Node 22. Copy `.env.example` to `.env.local`, fill in public credentials, then `npm install`, `npm test`, `npm run dev`, `npm run build`. Vite serves under `/secret-santa/`. Use a separate test Supabase project. No lockfile is included because dependency installation was unavailable during generation; generate and commit package-lock.json after first successful install and change CI to npm ci.

## Sample registration (fictional)
```
Family A, Alex, Jamie
Family B, Sam, Taylor
Family C, Casey
Family D, Morgan, Riley
Family E, Jordan
Family F, Avery, Quinn
Family G, Robin
Family H, Drew, Sky
Family I, Cameron
Family J, Charlie, Jesse
```

## Correctness and security
Number mappings and names stay in a non-exposed database schema. PINs are randomly generated, bcrypt hashed and rate limited per family. Session tokens expire after 12 hours. Confirmation locks the event row and checks eligibility and remaining feasibility before committing all picks. No partial assignments. With same-family edges excluded, Hall's condition reduces to remaining demand plus remaining supply for each family not exceeding total remaining. The algorithm does not promise uniformly distributed final matchings. Refresh clears unconfirmed picks; confirmation handles concurrent conflicts. Organizer can remove/reimport a family in draft, close, reset or delete an event. Reset is destructive; no audit log or PIN recovery feature is included. If a PIN is lost after opening, use the SQL Editor to rotate its hash and revoke sessions, or reset the draw if appropriate. Use non-identifying family labels and first names only with guardian permission. Family labels are visible before login. Delete event and private exports after the party; provider backups may retain data according to provider policy.

## Acceptance tests before sharing
The included Node tests check the mathematical invariant against brute-force matching; they do not execute SQL. Run the following on a disposable Supabase project: import sample, open, log in with two families on separate devices, verify quota and own-family exclusions, confirm same number concurrently (only one succeeds), reload and verify saved results, complete all families and export to verify every child appears exactly once and no self-family assignment. Test invalid PIN, rate limit, expired token, anonymous admin RPC denial, draft removal, impossible family sizes, closed draw, reset, deletion. Inspect browser network responses before confirmation for absence of names. Run npm build and check mobile layout. Do not use real data until these checks pass.

## Known limitations
Frontend and SQL integration were not executed in the generation environment; npm dependencies were unavailable and no Supabase project was connected. The application is source-ready, not a verified live deployment. Organizer actions use a basic UI; no live push updates, audit log, or full quoted CSV parser. Use refresh for current availability. Header is branded for Christmas 2026 even when another event is selected.

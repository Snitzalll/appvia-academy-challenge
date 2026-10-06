# Write-up: MD Abdul Bahar

## 1. Getting started

The first error you hit, copied exactly as it appeared:

```
npm error code EJSONPARSE
npm error JSON.parse Invalid package.json: JSONParseError: Expected double-quoted property name in JSON at position 297 (line 14 column 3) while parsing near "...rgan\": \"^1.10.0\",\n }\n}\n"
npm error JSON.parse Failed to parse JSON data.
npm error JSON.parse Note: package.json must be actual JSON, not just JavaScript.
```

What you did about it:

The error was at line 14 of `package.json` and said the file must be
"actual JSON, not just JavaScript". The `dependencies` block had a trailing
comma after the last entry (`"morgan": "^1.10.0",`). JSON doesn't allow a
trailing comma after the final item, so npm couldn't parse the file and the
install never started. I removed that comma and `npm install` then worked.

## 2. What was broken

| # | Where (file) | Symptom | How I found it | Root cause | My fix |
|---|--------------|---------|----------------|------------|--------|
| 1 | app/package.json | `npm install` failed with EJSONPARSE | Ran `npm install`, read the error | Trailing comma after the last dependency makes it invalid JSON | Removed the trailing comma |
| 2 | app/server.js | App crashed on start: `Cannot find module './config.json'` | Ran `npm start` | Code did a mandatory `require('./config.json')`, but that file is optional (git-ignored; spec says it must run with no local config) | Wrapped the require in try/catch, falling back to `{}` so the env/default values apply |
| 3 | app/server.js (PUT) | "Done" crossed a task out but couldn't un-cross it | Clicked Done twice on a task in the UI | Typo: `todo.completed = !todo.complete` — `todo.complete` is undefined, so `!undefined` is always `true` | Changed to `!todo.completed` so it toggles both ways |
| 4 | app/server.js (/api/settings) | Admin token exposed on a public endpoint | Read the code and viewed `/api/settings` | The public `settings` object included `adminToken`; it only looked empty locally because no token was set | Removed `adminToken` from the settings object; the token stays a separate variable used only by the reset route |
| 5 | app/public/app.js | Task text rendered as raw HTML (stored XSS) | Read app.js, saw `text.innerHTML = format(todo.text)` with no escaping | User text was injected as HTML to support bold, so a task like `<img onerror=...>` would execute | Escape `<`, `>`, `&` first, then apply the `**bold**` replacement |
| 6 | app/server.js (DELETE) | Deleting a non-existent id removed the LAST task and still returned 204 | `curl -X DELETE .../api/todos/99999` | `findIndex` returns -1 when not found, and `splice(-1, 1)` removes the last element; no 404 was returned | Added `if (index === -1) return 404` before splicing |
| 7 | app/server.js (listen) | `PORT` environment variable was ignored | Ran `PORT=4000 npm start` and checked which port answered | `app.listen(3000, ...)` hard-coded the port even though `PORT` was computed correctly above | Changed to `app.listen(PORT, ...)` |
| 8 | app/server.js (POST) | Non-string text returned a 500 crash; whitespace-only text created a blank task | `curl` with `{"text":123}` and `{"text":"   "}` | Only `!req.body.text` was checked; `.trim()` on a non-string throws (500), and a whitespace string passed validation | Check `typeof text === 'string'` and non-empty after trim; otherwise return 400 |

## 3. What I didn't fix

- `npm install` reports "1 high severity vulnerability". It comes from the
  pinned, now-deprecated `moment` dependency. I did **not** run
  `npm audit fix --force` because that can make breaking major-version
  changes I couldn't verify in the time, and it felt wrong to push a change
  I couldn't fully test in the time. The right fix is to replace `moment` with a
  maintained date library (or native `Intl`), which I'd do deliberately with
  testing rather than via a forced auto-fix.
- One external IP in the log (`192.0.2.77`) appeared but didn't touch the
  settings or reset endpoints. I focused on the two IPs that caused the data
  loss and didn't fully investigate that one.

## 4. Security

- **Admin token exposed via `/api/settings` (fault #4).** `/api/settings` is
  public, and it returned the admin token. Anyone who could reach the app
  could read the token and then call `POST /api/admin/reset` to delete every
  task. This was the direct cause of the Friday incident.
- **Stored XSS via task text (fault #5).** Because task text was rendered as
  raw HTML, any user could save a task containing a script that then ran in
  every other user's browser. That could be used to steal sessions, act on
  behalf of other users, or deface the page.
- **Related weakness:** the destructive reset endpoint was protected only by
  a single shared static token, so once that token leaked there was nothing
  else stopping a full wipe.

## 5. One decision

The config loading (fault #2). I considered three options:

1. Create a `config.json` so the require succeeds.
2. Check if the file exists first with `fs.existsSync` and only require it then.
3. Wrap the require in a try/catch and fall back to defaults.

I ruled out option 1 because `config.json` is git-ignored, so it would work
on my machine but the file would never reach the repo, and a clean clone
would crash again, breaking the spec's "runs with no local config" rule. I
chose option 3 over option 2 because it's the simplest, is a well-understood
pattern for an optional file, and handles both "missing" and "unreadable"
cases in one place. The existing `||` fallbacks (`process.env.PORT ||
config.port || 3000`) already assume config is optional, so this matched the
original intent.

## 6. What happened on Friday

**Timeline (times from logs/access.log, 14 Aug 2026):**

- 13:02:11–13:02:31 — external IP `203.0.113.47` (curl) browses the app and
  calls `GET /api/settings` (200), which exposed the admin token.
- 13:03:02 — `POST /api/admin/reset` → 403 (first attempt refused).
- 13:03:40 — `POST /api/admin/reset` → 200: the board is wiped. Confirmed by
  `GET /api/todos` at 13:03:52 returning 2 bytes (`[]`).
- 15:47:05 — `203.0.113.47` resets again → 200 (second wipe).
- 16:05:40–41 — a different external IP `198.51.100.23` (python-requests)
  reads `/api/settings` then immediately resets → 200 (third wipe).

**How it was possible:** two faults chained. `/api/settings` leaked the admin
token to anyone, and `/api/admin/reset` (delete everything) was guarded only
by that token. The 403-then-200 sequence shows the attacker failing before
reading settings and succeeding straight after, which points to the token
being taken from `/api/settings`.

**Did everything have the same cause?** No. The mass disappearances were the
reset attack. The earlier "odd behaviour for a while" is more likely the
other bugs, the Done toggle not reversing and, especially, the Delete bug
where deleting a missing id silently removes the last task. So there were
probably two separate stories: everyday glitches, and the catastrophic wipes.

**What should happen now, beyond deploying the fixed code:**

- Rotate the admin token immediately (it was exposed, so it's compromised).
- Restore the tasks from backup, and confirm backups exist.
- Lock down `/api/admin/reset`: real auth, keep it off the public internet,
  and alert whenever it's used.
- Review logs for other suspicious external access and block those IPs.
- Add rate-limiting and monitoring on the mutating endpoints.

**Summary for Taskboard's owner (non-technical):**

A page in the app that anyone could open was accidentally showing the secret
admin password. Someone on the internet found it, used it to press the
"delete everything" button, and wiped all the tasks, more than once, across
that Friday afternoon. Separately, some smaller glitches people noticed that
week came from unrelated bugs in how tasks were ticked off and deleted. I've
fixed the leak so the password is no longer shown, and fixed the glitches.
Before fully trusting the app again we should change that admin password
(since it got out), restrict who can use the delete-all function, and restore
the lost tasks from a backup if we have one.

## 7. My top three improvements

1. **Durable storage (with backups).** Tasks currently live in an in-memory
   array, so all data is lost on every restart or deploy, no attack needed.
   Moving to a real datastore with backups is the most basic requirement for
   a tool people rely on, and backups would have made Friday recoverable.

2. **Authentication, and locking down the admin/reset endpoint.** The app has
   no real user auth, and the destructive reset was protected only by a
   single shared static token, the exact thing that leaked and was exploited.
   Adding proper auth and keeping destructive actions off the public internet
   closes the hole that actually caused the incident.

3. **Observability and guardrails (monitoring, alerting, rate-limiting).**
   Friday's attack ran for about three hours across multiple wipes with
   nothing flagging it. Monitoring, alerting on destructive actions, and
   rate-limiting would catch or slow this kind of thing instead of letting it
   run unnoticed.

Order: storage first, because without it data loss is guaranteed; auth second,
because it closes the actual breach path; monitoring third, as the safety net
for when the first two still fail. Foundation, then lock the door, then watch
the door.

## 8. Optional: what I built

I built improvement #1, durable storage, because the in-memory array meant
every task was lost on each restart.

What I built: the app now stores tasks in a JSON file (app/data.json). On
startup it loads tasks from that file, and if the file doesn't exist yet
(a fresh clone) it falls back to the original seed list. After every change
(add, toggle, delete, reset) it writes the file, so the current state always
survives a restart. The data file is git-ignored, so `npm install && npm
start` still works from a clean clone with no setup, I verified this by
cloning the repo into a fresh folder and running it.

How far I got: it's complete and working for this single-process app. I
tested it by adding a task, restarting the server, and confirming the task
was still there.

What I'd do next: writing the whole file on every change is fine for one
process but wouldn't scale to multiple instances or handle concurrent writes
safely. The next step would be a proper database (SQLite for a small internal
tool, or a managed datastore) plus backups, which also covers the recovery
gap from the Friday incident.

## 9. How to run my submission

- App: `cd app && npm install && npm start`. It runs with no environment
  variables and no local config file, and listens on port 3000 by default.
  `PORT=<n> npm start` overrides the port.
- Report script: `./report.sh <path-prefix> <path-to-log-file>` from the repo
  root. Written in Bash (uses awk and sort). Example:
  `./report.sh /style.css logs/access.log`.
- Nothing else is required to run or test the work.

## 10. How I worked

I'm newer to Node and Express, so I used the MDN Express guide and
JavaScript.info to get up to speed, and an AI assistant as a tutor to explain
parts I wasn't sure about, for example how the optional config loading should
work and the awk/sort logic in report.sh. I also used it to tidy up the wording and structure of this write-up. I made a point of learning and testing every change myself, which is part of why it took me longer, rather than pasting things in blind: I checked each fix with curl, a JavaScript console and the app in the browser, confirmed report.sh against the README's /style.css example, and worked out the Friday timeline from the access log myself. I'm still getting comfortable with the less familiar parts, but I understand what each change does and why, and can talk through them.

## 11. Reflections

- The hardest part of this exercise was: the faults that didn't show up in
  normal use, like the admin-token leak (which looked fine locally) and the
  delete-the-last-item bug, which I only caught by reading the code and
  testing the API directly rather than just clicking around.

- One thing I learned doing it: how much you find by combining black-box
  testing with actually reading the code, and how a small security leak
  (an exposed token) can chain into a serious incident.

- If I had another day, I would: move storage from the flat JSON file to a
  proper database with backups, and add a small automated test suite so the
  bugs I fixed can't silently come back.

 - Honestly, a lot of this was new to me: I wasn't familiar with Express or the tooling when I started, so a lot of it was learning as I went.

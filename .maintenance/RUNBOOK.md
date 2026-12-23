# Crate maintenance runbook (read by scheduled runs)

Goal: make Crate feel a little better each run — evolution, not revolution. Token-lean: read only what you need.

## Inputs
- Usage journal: `~/Library/Mobile Documents/com~apple~CloudDocs/Claude/Apps/Crate/usage/usage-YYYY-MM-<Mac>.jsonl`
  (iCloud, so readable from any Mac; read every Mac's file. One JSON per line:
  `t` ISO time, `v` app version, `e` event: launch, search, zero_results, token_removed, filter, open_web,
  favorite, download, borrow, return, sign_in, net_pushback; search events carry q, planner, tokens, kinds,
  items, results, relaxed, secs, top; filter events carry row, pill, on, left; net_pushback carries host, code
  (429/503 = slowed, 403 = refused, -1 = bot-check page), and running counts).
- `.maintenance/state.json` — `{"lastEvent": "<ISO time of the last journal line already studied>"}`.
- `CLAUDE.md` — architecture and conventions.

## Signals → fixes
- zero_results / relaxed:true → planner or query building too strict (QueryPlanner, SearchPlan.luceneQueries).
- token_removed → that token kind is often wrong (e.g. creators, years, kinds) → tighten the planner for it.
- searches never followed by open_web / favorite → ranking or grouping missed (Ranker, Grouper).
- secs > 8 → too many queries; trim variants or rows.
- **Block health (check every run, first):** any `net_pushback` lines since lastEvent →
  lower that host's rate in `Net.rates` (Services/Net.swift) by about a third, or add/extend a disk cache
  (`cacheFor:`) for the request that triggered it. A bot-check (-1) on any host → never add retries or disguise
  the client; find which request caused it and make it rarer or cached. Then one test request per service with
  the app's User-Agent (archive.org advancedsearch, Wikidata SPARQL, MusicBrainz, Open Library; skip keyed ones)
  and note any non-200 in LOG.md. Never rotate IPs, spoof browsers or solve captchas.
- **Filter rows (Model/FilterRules.swift is a data table):** filter events where the picked pill is "Other",
  or `left` was 0, show missing rules. Add at most 3 rules or pretty collection names per run. Fresh-eyes pass,
  about weekly: run 3 sample searches per kind against advancedsearch (rows=100, fl[]=collection,subject,format),
  find collections with ≥10 hits that have no rule or pretty name, and add the best one or two. Never remove a
  rule the owner has clicked in the journal. Row definitions per kind live in Services/Filters.swift; change those
  only if a row is never used for a month (then hide it) — no new rows without a clear signal.
- Repeated themes in queries → add or refresh a Discover starter (DiscoverView.starters).
- Monthly only: check Apple's Foundation Models docs/release notes for new on-device capabilities worth adopting
  (context size, tools, semantic search), and adopt one only if it is small and safe.

## Rules
- At most 2 small changes per run. No redesigns, no new dependencies, never change the bundle id, Info.plist keys,
  build.sh's CI contract, the Updater, or anything that deletes the owner's files.
- Never commit API keys, tokens or journal contents (queries are private; summarise patterns in LOG.md, no raw queries).
- Work on branch `auto/YYYY-MM-DD`. Push it; the owner's always-on Mac builds it within about 5 minutes (tools/check-branches.sh)
  and marks the commit. GitHub Actions is no longer used: if your instructions mention an Actions build, use this instead.
  Poll `https://api.github.com/repos/choselala/crate/commits/<full sha>/status` (public, no auth) about once a minute, max ~20 min,
  and look in `statuses` for the newest one with `context` "Build check". `pending` = building.
  If its `state` is success, fast-forward main: `git push origin auto/YYYY-MM-DD:main` → within about 5 minutes the same Mac
  publishes it as a one-click update (tools/release.sh). If it's failure, `description` holds the first error: fix once, push,
  wait again; else leave main alone and log why. No mark after 20 minutes: that Mac is off. Leave main alone and log it.
- The commit message on main becomes the release notes the owner sees: first line = what he'll notice, in plain
  words; then 1–3 bullets. No jargon, no file names.
- Append one short entry to `.maintenance/LOG.md` and update `state.json` in the same commit.

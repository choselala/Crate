# Crate maintenance runbook (read by scheduled runs)

Goal: make Crate feel a little better each run — evolution, not revolution. Token-lean: read only what you need.

## Inputs
- Usage journal on the owner's MacBook: `~/Downloads/Crate/usage/usage-YYYY-MM.jsonl` (one JSON per line:
  `t` ISO time, `v` app version, `e` event: launch, search, zero_results, token_removed, facet, open_web,
  favorite, download; search events carry q, planner, tokens, kinds, items, results, relaxed, secs, top).
- `.maintenance/state.json` — `{"lastEvent": "<ISO time of the last journal line already studied>"}`.
- `CLAUDE.md` — architecture and conventions.

## Signals → fixes
- zero_results / relaxed:true → planner or query building too strict (QueryPlanner, SearchPlan.luceneQueries).
- token_removed → that token kind is often wrong (e.g. creators, years, kinds) → tighten the planner for it.
- searches never followed by open_web / favorite → ranking or grouping missed (Ranker, Grouper).
- secs > 8 → too many queries; trim variants or rows.
- Repeated themes in queries → add or refresh a Discover starter (DiscoverView.starters).
- Monthly only: check Apple's Foundation Models docs/release notes for new on-device capabilities worth adopting
  (context size, tools, semantic search), and adopt one only if it is small and safe.

## Rules
- At most 2 small changes per run. No redesigns, no new dependencies, never change the bundle id, Info.plist keys,
  build.sh's CI contract, the Updater, or anything that deletes the owner's files.
- Never commit API keys, tokens or journal contents (queries are private; summarise patterns in LOG.md, no raw queries).
- Work on branch `auto/YYYY-MM-DD`. Push it; GitHub Actions builds it on macOS. Poll
  `https://api.github.com/repos/choselala/crate/actions/runs?branch=auto/YYYY-MM-DD&per_page=1` (public, no auth)
  until completed (max ~20 min). If `conclusion` is success, fast-forward main:
  `git push origin auto/YYYY-MM-DD:main` → that publishes a release the app offers as a one-click update.
  If it fails, fix once from the job log (`/actions/runs/<id>/jobs`), else leave main alone and log why.
- The commit message on main becomes the release notes the owner sees: first line = what he'll notice, in plain
  words; then 1–3 bullets. No jargon, no file names.
- Append one short entry to `.maintenance/LOG.md` and update `state.json` in the same commit.

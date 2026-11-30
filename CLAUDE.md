# Crate — handoff notes

Personal macOS app (Swift package, SwiftUI, macOS 26+) for searching archive.org better than its own site.
Owner builds with full Xcode installed: `./build.sh` → `build/Crate.app` (ad-hoc signed, opens automatically).

## How a search runs
1. `QueryPlanner` turns plain words into a `SearchPlan` (kinds, keywords, creators, years, soundboard, full-text).
   Uses Apple Foundation Models (`@Generable Draft`) on device; falls back to `rulePlan` (regex rules).
2. `SearchPlan.luceneQueries(for:)` → strict (AND) + loose (OR) Lucene per media kind.
3. `SearchEngine.execute` fans them out in a TaskGroup to `advancedsearch.php` (+ full-text API for texts),
   publishes provisional groups after each answer, then ranks off the main thread.
4. `Grouper` collapses duplicate uploads (film = title+year, show = band+date, magazine run = title minus issue numbers),
   best copy first (`quality`). `Ranker` mixes NLEmbedding similarity, term hits, downloads, year fit.
5. `StatusLog` = the chyron; progress is steps done / steps known.

## APIs (no key)
- Search: `https://archive.org/advancedsearch.php` (fl[], rows, page, output=json; ≤10k per query)
- Bulk: `https://archive.org/services/search/v1/scrape` (cursor; not used yet)
- Full text: POST `https://be-api.us.archive.org/ia-pub-fts-api` {q:"!L …", size, from, scroll:false}.
  Hit shape undocumented: parser looks for identifier in fields/_source/_id. Settings → Debug shows the last raw response.
- Item: `https://archive.org/metadata/{id}` (files[].name/format/size/source/private)
- Thumbs: `https://archive.org/services/img/{id}` · Pages: `/details/{id}` · Files: `/download/{id}/{file}`

## State
- v0.1 scaffold: Discover starters, plan tokens (click × to drop and re-run), refine chips (instant, client-side),
  grouped result grid, detail with copies/files/why, one-click favorite, downloads to ~/Downloads/Crate/<id>/,
  history, chyron with log popover, Settings (AI toggle, rows per query, download folder picker).
- UI is a neutral native shell. Visual direction to be chosen from the design canvas
  (A Forecast · B Lens · C Marquee · D Reading Room) and then applied.
- Builds clean on the MacBook Pro (Xcode, Swift 6.4, macOS 27 SDK). A + C look applied (Theme.swift: dark-first,
  dusk-grey light mode, amber accent, artwork-tinted Ambient background, hero + per-kind shelves, glass detail cards).
- Search fixes learned from real use: `year` is often empty on video → year filter is `(year OR date)`, plus an
  automatic relaxed pass (any word, no dates) when < 20 matches; model keywords are de-duplicated and stripped of
  media words ("footage"); creators must appear in the request and not duplicate a keyword; exact-phrase bonus in Ranker.

## Build loop (for Claude)
- Write in the container, `device_commit_files` with force:true, then **verify md5sum on the device** — commits
  sometimes land stale (happened 3× on 2026-11-29). Never commit and build in the same parallel batch.
- Build: Finder window → select `build.command` → `computer_app_menu` File ▸ Open. Read `build.log` via device_bash
  (`grep error:`; tail shows EXIT code). build.sh quits the running app and relaunches the new one.
- Test in Crate with computer_app_* tools; the status-line popover (click the chyron) shows every query and count.

## Releases and updates (live since 2026-11-29)
- Repo: github.com/choselala/crate (public; no secrets in it). Every push to `main` (code, not *.md/.maintenance)
  → `.github/workflows/build.yml` on macos-latest → `CI=true CRATE_BUILD=<run#> ./build.sh` → release `v0.1.<run#>`
  with `Crate.zip`. `auto/**` branches and PRs build only (the check before merging).
- `Updater.swift` checks `releases/latest` at launch and every 6 h; toolbar dot (green = current, amber "Update");
  Update Now downloads with progress + live status, verifies codesign, swaps into /Applications/Crate.app via a
  detached script, relaunches and re-runs the last search (`resumeQuery`). Local builds are build 0 / "0.1-dev",
  so a release always counts as newer. Tested end to end: dev build → 0.1.1 → /Applications.
- `UsageJournal.swift` writes ~/Downloads/Crate/usage/usage-YYYY-MM.jsonl (toggle in Settings).
- Scheduled tasks (bound to the MacBook): "Crate daily tune-up (first 3 weeks)" 04:13 Toronto, stops itself after
  2026-12-20; "Crate monthly tune-up" 04:13 on the 1st from 2026-12-21. Both follow `.maintenance/RUNBOOK.md`.
- The ~/Downloads/Crate folder is the owner's local build copy; the repo is the source of truth.

## In-app experiences (2026-11-29, v0.1.4 → 0.1.11)
- `Experience` (UI/OpenHelpers.swift) maps each kind to its window: Play/Listen → `PlayerView` (AVPlayerView, PiP,
  resume per item, filmstrip from `.thumbs/`, channel surf = queue + autoplay; audio = AVQueuePlayer setlist with
  SBD/AUD source switch keeping track+time), Read → `ReaderView` (IIIF manifest pages, spreads, page-turn, strip;
  magazine runs show a cover wall by year in Detail), Play now → `SoftwareView` (archive.org/embed in WKWebView on
  click, screenshots, manual lookup), View → `LightTableView` (+ `ZoomView`) for the Photos & maps kind (mediatype:image).
- Discover has an "On this day" shelf (etree shows recorded on today's date, one per band).
- TMDB (posters/titles for top films) and Tavily (web search of archive.org) run when keys exist; keys live in
  Application Support/Crate/keys.json (not the keychain: re-signed updates would re-prompt). On first launch Crate
  tries a one-time import from the login keychain (Retitle saved both) — macOS asks the owner once.
- Device sync gotcha: the first `device_commit_files` after a pause often lands stale — commit twice, verify md5.
- Faster loop when the Mac isn't needed: push to `auto/<date>-session`, wait for the Actions build, then
  `git push origin auto/…:main` to release, and install via the app's Update button.

## Added 2026-11-29 evening (v0.1.14+)
- **Exact search:** `"quoted phrases"` and `-exclusions` are parsed before the model (QueryPlanner.extractExact);
  `SearchPlan.phrases` are required in every Lucene variant (also the widened pass), `excludes` become `NOT (…)`.
- **Net (Services/Net.swift):** every request (archive, TMDB, OMDb, Tavily, Wikidata, MusicBrainz, Open Library,
  setlist.fm) goes through `Net.shared`: honest User-Agent, per-host rates (`Net.rates`), 429/503 back-off with
  Retry-After, host pause after repeated refusals, bot-check detection (HTML challenge where JSON expected → pause
  30 min, never retry), disk cache (`cacheFor:`) in ~/Library/Caches/Crate/net, in-flight de-dupe. Pushback is
  journaled as `net_pushback`. Settings → Debug → Network health. Images still use URLSession.shared.
- **Account + lending (Services/Account.swift, UI/AccountViews.swift):** sign-in = archive.org's real login page
  in a WKWebView on `WKWebsiteDataStore.default()` (persistent, survives updates); signed in when cookies
  `logged-in-user` + `logged-in-sig` exist. Loans via `https://archive.org/services/loans/loan/` (POST
  action=browse_book | borrow_book | return_loan, GET action=availability) with those cookies; local loans.json.
  `Doc.lending` (.free/.borrowable/.restricted from collections inlibrary/lendinglibrary/browserlending/printdisabled).
  Lending books open `LendingReaderView` (borrow → archive.org's own BookReader in a WebPage, Return in toolbar).
  Google sign-in is blocked by Google inside embedded webviews; "Email me a code" works. Sign-in is a Window ("signin").
- **Films:** `enrichFilms()` — Wikidata P724→P345 (one batched SPARQL), TMDB find/search + details (runtime,
  imdb_id), OMDb rating; upload length from `runtime` field or file lengths; `FilmRole.judge` (±max(8 min,12%) =
  full film). Trailers/newsreels/clips get their own shelf. IMDbBadge on cards/hero/detail.
- **Filter rows:** rows per kind in Services/Filters.swift (fixed), pill rules in Model/FilterRules.swift (data the
  tune-ups extend), one pick per row (`engine.picks`), counts exclude their own row, fetch-more via `Filters.lucene`
  when < 12 left. "Themes" row from ThemeMaker (Foundation Models, subjects → 3–6 themes).
- **Cross-checks** (detail panel, on open only): Open Library page count vs imagecount, MusicBrainz track count,
  setlist.fm (needs key), Wikidata P724 label/platform/date.
- **Keys:** keys.json in Application Support (tmdb, tavily, omdb, setlistfm). Hand-off file
  `~/Downloads/Crate/keys.local.json` (gitignored) is imported at launch and deleted. Keychain import is tried once per key name.

## Next (agreed with owner)
- Extra sources: TMDB (key in Retitle's Keychain), Wikidata P724, Open Library, setlist.fm, MusicBrainz, Tavily.
- Still to do: TV News Archive caption search with jump-to-moment; panel-by-panel comics; Wikidata P724 /
  Open Library / MusicBrainz / setlist.fm cross-referencing; 78s jukebox polish (label art). Wayback paused.

<!-- repo-workflow -->
## Repo workflow (GitHub is the source of truth)
- Canonical copy: `~/Developer/Crate` on both Macs (M4 Pro and MacBook Pro M5), remote `github.com/choselala/Crate` (private). Old Downloads copies are archived; never work from them.
- Start of every session: `git pull --ff-only`. If it fails, stop and tell the user.
- End of every session (or after any working milestone): commit with a clear message and `git push`, then update "Status / Next steps" below.
- Never commit API keys, personal data (.sqlite, downloads) or build output; keep .gitignore current.
- If scripts hard-code a `~/Downloads/...` path for this project, switch them to `~/Developer/Crate`.

# Crate — handoff notes

Personal macOS app (Swift package, SwiftUI, macOS 26+) for searching archive.org better than its own site.
Owner builds with full Xcode installed: `./build.sh` → `build/Crate.app` (signed with Apple Development; only GitHub's release builds are ad-hoc; opens automatically).

## Codebase
- **Build/run:** `./build.sh > build.log 2>&1; tail -3 build.log` (quits running Crate, `swift build -c release`,
  assembles + signs `build/Crate.app`, opens it). Errors: `grep error: build.log`. CI form:
  `CI=true CRATE_BUILD=<n> ./build.sh` (no open). `build.command` = double-click wrapper. No test target.
- **Layout:** `Package.swift` (the `Crate` executable plus the `AdonisKit` target, Swift 5 language mode, links FoundationModels + NaturalLanguage);
  `Support/Info.plist` (version base; build.sh stamps `<base>.<n>` or `<base>-dev`); `Sources/Crate/`:
  - `Model/` — `Doc`, `MediaKind`, `SearchPlan` (Lucene builder), `FilterRules` (data table).
  - `Services/` — `QueryPlanner`, `SearchEngine`, `Grouping` (Grouper + Ranker), `IAClient`, `Net` (all HTTP),
    `Filters`, `CrossRef`, `Sources` (TMDB/OMDb/Tavily…), `Keys`, `Account`, `Library`, `Downloader`,
    `IIIF`, `PlayerModel`, `ThemeMaker`, `StatusLog`, `Updater`, `UsageJournal`.
  - `Vendor/AdonisKit/` — code shared with the owner's other apps (JSONValue, KeysFile, PoliteNet, SettingsKit, AppLog…).
    **A copy, never edited here:** the package is private and CI can't fetch it. Change the package, then run
    `tools/sync-adoniskit.sh <tag>`; `--check` shows drift. `SOURCE.txt` says which version it is. It's public once pushed.
  - `UI/` — `ContentView`, `ResultsView`, `DetailView`, `Theme`, `OpenHelpers` (`Experience`), `PlayerView`,
    `ReaderView`, `ViewerViews`, `AccountViews`, `UpdateViews`, `OtherViews`.
- **Gotchas:** pushes of only `*.md`/`.maintenance/**` don't trigger CI; any other push to `main` ships a release to
  the owner. Never touch bundle id / Info.plist keys / build.sh CI contract / Updater lightly (see RUNBOOK).
  Downloads now go to `~/Downloads/Crate Downloads/<id>/` (Downloader.swift), not the project folder.
  Keys never in git (`keys.local.json`, `Secrets*.json`, `usage/` are gitignored).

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
  grouped result grid, detail with copies/files/why, one-click favorite, downloads to ~/Downloads/Crate Downloads/<id>/,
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
- Repo: github.com/choselala/crate (public; no secrets in it). **The M1 publishes releases (since 2026-12-23):** LaunchAgent
  `local.crate.releaser` looks at `main` every 5 minutes and, when code (not *.md, .maintenance, tools or .github) changed since the last release tag,
  runs `tools/release.sh` in its own clone → release `v0.4.<commit count>` with `Crate.zip`, then runs `after-release.sh` beside the clone (a copy of ping-all-macs.sh: launchd jobs may not read iCloud Drive).
  Release now: `ssh m1 'launchctl kickstart gui/$(id -u)/local.crate.releaser'`. Log: `~/Library/Logs/crate-releaser.log` on the M1;
  a build that fails 3 times stops until the next commit and shows a red mark on the commit. Set up or remove: `tools/install-releaser.sh [remove]`.
  Releases stay ad-hoc signed: the Apple Development certificate contains the owner's email address and releases are public.
- **No GitHub-hosted Mac runners (Adam, 2026-12-23; the `no-github-mac-runners` skill).** The M1 also builds new `auto/**` branches (`tools/check-branches.sh`)
  and marks the commit "Build check". Before merging a PR: build it on your own Mac. Backup when the M1 is down: `tools/install-releaser.sh` on the M4 or M5,
  then `tools/install-releaser.sh remove` when the M1 is back.
- `Updater.swift` checks `releases/latest` shortly after launch and every 5 min (If-None-Match/ETag, 304 = nothing new);
  the toolbar shows nothing until a newer release exists, then "Restart to Update" (the `app-self-update` skill), which
  downloads with progress + live status, verifies codesign, swaps into /Applications/Crate.app via a
  detached script, relaunches and re-runs the last search (`resumeQuery`). Local builds are build 0 / "0.1-dev",
  so a release always counts as newer. Tested end to end: dev build → 0.1.1 → /Applications.
- `UsageJournal.swift` writes iCloud Drive/Claude/Apps/Crate/usage/usage-YYYY-MM-<Mac>.jsonl (toggle in Settings).
- Scheduled tasks (bound to the MacBook): "Crate daily tune-up (first 3 weeks)" 04:13 Toronto, stops itself after
  2026-12-20; "Crate monthly tune-up" 04:13 on the 1st from 2026-12-21. Both follow `.maintenance/RUNBOOK.md`.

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
- Faster loop when the Mac isn't needed: push to `auto/<date>-session`, wait for the M1's green "Build check" on the commit, then
  `git push origin auto/…:main` to release, and install via the app's Update button.

## Added 2026-11-29 evening (v0.1.14+)
- **Exact search:** `"quoted phrases"` and `-exclusions` are parsed before the model (QueryPlanner.extractExact);
  `SearchPlan.phrases` are required in every Lucene variant (also the widened pass), `excludes` become `NOT (…)`.
- **Net (Services/Net.swift; the client itself is AdonisKit's `PoliteNet`):** every request (archive, TMDB, OMDb, Tavily, Wikidata, MusicBrainz, Open Library,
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
  `keys.local.json` in iCloud Drive/Claude/Apps/Crate is imported at launch and deleted. Keychain import is tried once per key name.

## Next (agreed with owner)
- Extra sources: TMDB (key in Retitle's Keychain), Wikidata P724, Open Library, setlist.fm, MusicBrainz, Tavily.
- Still to do: TV News Archive caption search with jump-to-moment; panel-by-panel comics; Wikidata P724 /
  Open Library / MusicBrainz / setlist.fm cross-referencing; 78s jukebox polish (label art). Wayback paused.


<!-- context-from-claude-chat -->
## Context from Claude chat (requirements the user stated)
Personal macOS Swift app that searches archive.org better than its site (archive.org API + on-device Apple Intelligence). GitHub: choselala/Crate.
- Core: find items and open their archive.org pages in the default browser; downloads (to ~/Downloads) and one-click favorites are secondary.
- Media focus: movies, books/magazines, audio & live recordings, video, software. Not Wayback (paused).
- Design: click-centric, modern, fun, not busy/database-y; blend of Apple Weather style + UHF IPTV style; powerful advanced search underneath; snappy with an accurate live status chyron. Follows system dark/light; light mode not too light.
- Approved: per-media experiences (page-turning reader, "lights down" movie player, live-show player, jukebox, software emulator, etc.); cross-referencing TMDB, Wikidata, Open Library, setlist.fm, MusicBrainz, Tavily; IMDb ratings via OMDb key; archive.org sign-in + lending borrow/return; anti-blocking (never a captcha); RARBG Browser-style filter rows; "exact phrase" quotes.
- In-app updates like Chrome (one click, progress bar, no DMG/pkg).
- Keep RAM use lean (MBP M5 16 GB, M4 Pro 24 GB).
- Work style: minimal check-ins; find API keys/deps in the project yourself; keep build logs; verify the UI with screenshots.

## Environment & work style
- Apple Silicon Macs only (Mac mini M4 Pro, MacBook Pro M5, headless Mac mini M1 server). Swift/SwiftUI with full Xcode.
- Personal-use apps; should feel like normal self-reliant macOS apps. Dark mode preferred; support system appearance.
- Work autonomously: build, run, check the UI yourself (`screencapture -x /tmp/shot.png`, then read the image), fix, repeat. Only stop for real decisions, destructive actions, or `git push`.
- Keep a short "Status / Next steps" section at the bottom of this file up to date at the end of each session, so the next session (or the Claude chat) can pick up where you left off.

## Status / Next steps
- **2026-12-23: shared code is v0.3.2.** `AppLog.start` looked the Mac's name up on the network at launch and could hold the window back 30 s or more (seen in Plaza); it now asks the kernel. Builds clean; not opened.
- **2026-12-23: arrow keys turn pages in borrowed books.** `ArrowKeyWebView` (UI/AccountViews.swift) gives the page the keyboard focus when
  left or right is pressed in its window; archive.org's reader does the turning. Tested with a free book, not yet in a real loan.
  Testing web views: the window must be visible, macOS pauses hidden pages and nothing turns.
- **2026-12-23: Crate's own files left ~/Downloads.** `CrateFiles.shared` (Services/CrateFiles.swift) = iCloud Drive/Claude/Apps/Crate.
  The usage journal is one file per Mac per month there, written off the main
  thread and append-only (it used to replace the whole file when it couldn't be opened). The first launch moves the old files over,
  never replacing one. The key hand-off file is read from the same place. Real downloads stay in ~/Downloads/Crate Downloads.
  After a Mac updates, remove what is left of ~/Downloads/Crate by hand (on the MacBook it is a symlink to the repo: remove only the link).
- **2026-12-23: shared code comes from AdonisKit (phase K3).** Crate's own `KeysFile`, `SettingsKit`, `JSONValue` and
  `AppLog` are gone; `Net` is now only Crate's rates, name and journal hook around `PoliteNet`. Read archive.org fields with
  `text` (Services/JSONText.swift), not `string`, which is nil for a list. Keys stay in keys.json (ad-hoc CI builds would make
  the Keychain ask again). One change in behaviour: "Save to Keys File" now refuses when keys.env exists but can't be read,
  where it used to replace the file with only Crate's keys. Not converted, on purpose: `UsageJournal`, the Settings window,
  `Updater`, the TMDB/OMDb/Tavily calls.
  Checked: 51,555 live archive.org values read the same by the old and new JSON code; a clean clone builds as CI does; search,
  Accounts (Save, Import, fill at launch) and Advanced seen on screen in a test copy with separate data. Not checked: archive.org
  sign-in and lending, the reader and player windows, the runner itself.
  Seen in passing: Tavily answers 432 (that key's plan limit), so web results are missing for now.
- **2026-12-14: app icon** (columned archive building, dark brown on beige; an original drawing). `Support/AppIcon.icon` (Icon Composer master) and `Support/AppIcon.icns` are copies of the masters kept with the other app icons; change the icon there, then copy both again. `build.sh` compiles the `.icon` with `actool` into `Assets.car` (glass look, dark/tinted/clear modes; needs Xcode 26+ and full paths) and adds `CFBundleIconName` and `CFBundleIconFile` to the built Info.plist; if actool fails (older Xcode on the CI runner, say) the `.icns` alone is used. Checked locally: `build/Crate.app` builds, is signed and shows the new icon through macOS's icon service. Not checked: the Dock, and whether the CI runner's Xcode compiled the `.icon` or fell back to the `.icns`.
- **Status (2026-11-30):** code @ 47ecb49 (later commits are CLAUDE.md only), latest release v0.1.31. Local build
  EXIT 0, no errors or warnings; app opens normally to Discover (Watching shelf, On this day, starters). On a Mac whose
  xcode-select points at CommandLineTools, build with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`
  (not needed where xcode-select already points at Xcode). Recent: downloads folder moved to
  `~/Downloads/Crate Downloads`, history clearing, sign-in pop-up window, clearer network diagnostics.
  Daily tune-ups run until 2026-12-20 (`.maintenance/LOG.md`), then monthly.
- **Next:**
  1. TV News Archive caption search (jump-to-moment); panel-by-panel comics; 78s jukebox label art;
  keep `Net.rates` honest if `net_pushback` shows up. Wayback stays paused.
- **2026-11-30 signing:** builds are signed with the Apple Development identity (Team ID WM293Z6C4D) via `SIGN_ID` in the build script, so Keychain "Always Allow" and Little Snitch rules survive rebuilds. The proof test (the `stable-app-signing` skill) passed: no prompts after real rebuilds. Added File ▸ Show Downloads Folder (⌥⌘L). The commits are local-only until the user OKs a push (a push ships a release); CI releases stay ad-hoc signed.

<!-- repo-workflow -->
- **2026-12-02 shared keys file (v0.2):** AdonisKit's `KeysFile`, through `Keys` (Services/Keys.swift), reads/writes iCloud Drive/Claude/keys.env
  (spec: keys-format.md beside it; names TMDB_API_KEY, OMDB_API_KEY, TAVILY_API_KEY, SETLISTFM_API_KEY → `Keys.Name`).
  Launch (and Settings opening) fills only keys Crate lacks, before the one-time keychain import; Settings → "Shared keys
  file" has Import (overwrite), Save (writes Crate's keys, keeps other lines) and Show in Finder. `CRATE_KEYS_FILE=<path>`
  (env, e.g. `open --env`) points it at a scratch file for testing. Version base bumped to 0.2 (releases v0.2.<run#>;
  Updater compares build numbers, so 0.1.x → 0.2.x updates normally). The real keys.env had no values yet on 2026-12-02,
  so Crate's "Save to keys file" is the quick way to seed it.

- **2026-12-03 download retries:** `Downloader` keeps its own queue (3 at a time; the rest show "Waiting for a free
  slot…") — the old "The request timed out." failures came from ~30 files sitting in URLSession's per-host queue.
  Transient failures (timeouts, network loss, 408/429/5xx) retry automatically up to 4 tries (waits 5/20/60 s), resuming
  from the bytes already fetched when possible; 403/404 fail at once. Failed rows get a Retry icon, the header a
  "Retry Failed (n)" button. Request timeout is 120 s; `CRATE_DL_TIMEOUT=<s>` (env) forces timeouts to test retries.
  Journal: `download` events carry `attempts` (and `error` when ok:false).

- **2026-12-03 favorites/history open in the side panel:** clicking a favorite (or an Opened history row) shows it in
  the detail panel (`ContentView.open`: reuses the group if it's in the current results, else fetches the doc with
  `IAClient.docs(for:)` and builds a one-copy `pinned` WorkGroup, id `item:<identifier>`). History has two tabs
  (Searches | Opened); `Library.opened` (opened.json, 200 max) records every item clicked open, except while browsing
  History itself so rows don't jump. Right-click keeps "Open on archive.org".

- **2026-12-03 Settings reorganized (v0.3):** `SettingsView` (UI/OtherViews.swift) now follows the `mac-settings-layout`
  skill: tabs General (Apple Intelligence) · Search (results per query) · Downloads (folder: Choose…, reveal, Use Default)
  · Accounts (archive.org sign-in, TMDB, OMDb, Tavily + "Also search the web", setlist.fm, Shared Keys File last) ·
  Advanced (usage journal, Debug) · Updates (`CrateUpdatesSection`: version, Check Now / Update Now). 620×560, last tab
  remembered (`settingsTab`). Nothing removed. Version base bumped to 0.3 (releases v0.3.<run#>).

- **2026-12-03 Settings status at a glance (v0.4):** `SettingsKit` (now in `Vendor/AdonisKit`) is the shared file
  (Health, StatusDot, ServiceIcon/ServiceRow, KeyLightsRow, HealthLegend, accountsTabSymbol); never edit it here. Accounts starts with Keys at a Glance (TMDB, OMDb, Tavily; setlist.fm optional); archive.org and each
  key are ServiceRows with logo + dot; `CrateKeyEntry` hides saved keys behind "Change Key…" (with Cancel and Remove Key,
  which replaces the old "empty the field to clear" path). Footers are one line, longer text is in `.help`.

- **2026-12-03 self-update standard (v0.4.38, on the M4):** follows the `app-self-update` skill. `Updater` checks GitHub
  Releases 3 s after launch and every 5 minutes, sending `If-None-Match` with the last ETag (in memory only, so each
  launch's first check is a full answer); 304 keeps the last known result (304s don't count against the 60/hour per-IP
  limit the three Macs share). Check-now signal: every 60 s it reads the mtime of
  `~/Library/Application Support/AppUpdates/check-now`; newer → check now; text containing "install" → installs by itself
  once a release is available and Crate is idle (no search, no downloads; `updater.isIdle` set in ContentView).
  Toolbar: `UpdateToolbarItem` (UI/UpdateViews.swift) in its own `.primaryAction` item before the account button —
  nothing when current/checking, "Restart to Update" (borderedProminent, small; help = release notes) when available,
  mini spinner + "Updating…" while downloading/installing, orange triangle on failure. The old dot `UpdateBadge` and its
  `UpdatePanel` popover were removed (Settings → Updates shows the progress line). App menu: "Check for Updates…" after
  About (`CheckForUpdatesButton`, `openSettings` + `settingsTab` = updates). Settings → Updates: "Restart to Update",
  "Up to date · checked just now" (<1 min), footer "Checks GitHub every 5 minutes…". Seen on screen: dev build 0 shows
  "Restart to Update" in the toolbar and "Crate 0.4.37 is available" in Settings → Updates (opened by the menu item).
  Not watched: a real click-to-install of this version, the check-now file, a 304 inside the app (curl confirmed
  GitHub answers 304 to the ETag). Note: Crate has no "quit installs it" (the release zip is only fetched on click).

- **2026-12-04 check-now in real time (on the M4):** `Updater.watchTrigger()` watches
  `~/Library/Application Support/AppUpdates/check-now` itself with a DispatchSource (.write/.extend/.attrib/.delete/.rename,
  re-armed when the file is replaced, created with "check" if missing); `triggerChanged()` checks when the mtime is newer,
  and handles "install" (auto-install once idle). The 60 s timer stays as fallback. Tested: `echo check > check-now` →
  GitHub request 0.5 s later, answered 304 (ETag); after an atomic replace (mv) the new file is watched and still
  checks within a second. Toolbar help texts now match the `app-self-update` skill ("What's new:\n• …", busy =
  "A new version is being prepared in the background"); button placement was already right (own .primaryAction, first).

## Repo workflow (GitHub is the source of truth)
- Canonical copy: `~/Developer/Crate` on both Macs (M4 Pro and MacBook Pro M5), remote `github.com/choselala/Crate` (public on purpose; no secrets). Old Downloads copies are archived; never work from them.
- Start of every session: `git pull --ff-only`. If it fails, stop and tell the user.
- End of every session (or after any working milestone): commit with a clear message and `git push`, then update "Status / Next steps" below.
- Never commit API keys, personal data (.sqlite, downloads) or build output; keep .gitignore current.
- If scripts hard-code a `~/Downloads/...` path for this project, switch them to `~/Developer/Crate`.

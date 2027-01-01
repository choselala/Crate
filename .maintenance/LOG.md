# Maintenance log

- 2026-11-29 — setup: CI releases, one-click updater, usage journal. Scheduled runs start tomorrow.
- 2027-01-01 — monthly (first run; journal 2026-11-30 → 2026-12-31, 4 Macs, 73 searches, 42 followed by an open/favorite/download).
  - Block health: MusicBrainz 503s (incl. 3 on 0.4.52) → rate 1 → 0.67/s; Wikidata SPARQL 429 ×2 → 2 → 1.3/s.
    Tavily answered 432 (plan limit) then 401 (key refused) since 12-23: a key problem, not a rate one — owner should renew the key.
  - "Inside the text" was removed by hand 4×; it turned on for any quoted phrase with no kind chosen (one such search got 0 results).
    Full text now needs Books as the kind or a cue word (inside, mentions, passage, quote…).
  - Noted, not changed: search `secs` median ~15 s, but it is logged after film enrichment and themes, so it overstates
    the search itself; next run, consider logging search time before enrichment. "Photos & maps" and "Live audio"
    chips removed 2× each — watch.
  - Apple check: no Foundation Models changes since the June 2026 release (PCC model, OCR/Barcode tools, Spotlight search tool,
    Dynamic Profiles). Nothing small enough to adopt this month.
  - Journal still lives in iCloud Drive/Claude/Apps/Crate/usage (the task prompt's ~/Downloads path is outdated).

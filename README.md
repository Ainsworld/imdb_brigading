# IMDb rating-shape bake-off

Characterising the shape of IMDb's 1-10 vote histograms with a small,
parsimonious, explainable functional form, applied at scale across hundreds
(eventually thousands) of titles. Framed as **polarisation characterisation**,
not fraud/"de-brigading" detection -- see `DECISIONS.md` for why that pivot
happened and what it rules out.

## Status (last updated after the first real run of script 01)

- Scripts 01-04 exist and their statistical core has been logic-verified
  (formulas re-derived and numerically checked in Python: every model's pmf
  sums to 1, the M0 ⊂ M2 ⊂ M3 nesting collapses exactly as intended). None of
  it has been run end-to-end against real IMDb data by the tool that wrote
  it -- this environment has no R interpreter and no network route to
  `imdb.com` / `datasets.imdbws.com`.
- First real run (by Mark) surfaced two bugs, now fixed (originally in
  `01_get_title_list.R`; that download/integrity-check logic now lives in
  `01_build_universe.R` after the sample-selection refactor below):
  1. Base R's `download.file()` times out at 60s by default; `title.basics.tsv.gz`
     (~220MB) didn't finish, and the truncated file was silently treated as
     "already cached" on the next run, with `read_tsv()` reading a truncated
     gzip stream *without erroring* -- 1.5M rows returned when the real file
     has ~8x that. Fixed: httr2-based download with an explicit 600s timeout,
     plus an integrity check (test-decompress + size floor) run on *every*
     file, cached or fresh, before it's trusted.
  2. `slice_max(n = first(quota))` failed with `object 'quota' not found` --
     dplyr's `slice_max()`/`slice_min()` don't data-mask their `n` argument
     per group, so a per-group column can't be used there even via `first()`.
     Fixed: rank with `arrange() + row_number()` and `filter(row_number() <= quota)`,
     which *is* fully data-masked.
  3. `data/raw/title.basics.tsv.gz` currently on disk (28MB, fails `gzip -t`)
     is the truncated file from the failed run. No action needed -- the
     fixed script's integrity check will detect and silently re-download it
     next run.
- Scripts 05 (per-title visualisation + Shiny app) and 06 (aggregate
  scatterplot) are new, unrun for the same reason as above.
- Script 02 was rewritten a second time. The httr2 version first failed with
  an empty response body (fixed with fuller browser-shaped headers), then
  failed again with "no `__NEXT_DATA__` script found" -- but Mark confirmed
  by viewing the real page in his own browser that the script tag and real
  histogram data genuinely are there. Root cause: AWS WAF Bot Control gates
  the page behind a JS proof-of-work challenge (visible in his browser's
  request as an `aws-waf-token` cookie and `x-amzn-waf-frontier-*` headers)
  that a plain HTTP client can never pass. Script 02 now drives a real
  headless Chrome session via `chromote` instead of httr2/rvest, so the
  challenge JS actually executes. The JSON schema itself hasn't changed --
  only the fetch mechanism needed to.
- The chromote attempt hit an escalating block (two hung requests, then a
  bare unbranded 403) and was shelved rather than pushed further with
  automation evasion.
- **Script 02 was rewritten a third time, and no longer scrapes the HTML
  page at all.** Mark captured (via Chrome DevTools) the actual GraphQL
  request IMDb's own site makes for the ratings breakdown: a GET to
  `https://caching.graphql.imdb.com/` (a separate host from the WAF-gated
  `www.imdb.com` page delivery), using an Apollo persisted query
  (`operationName=TitleFilteredHistogramData` + a sha256 query hash) plus
  his own browser's already-valid session cookie. Script 02 now hits this
  endpoint directly via httr2 -- no browser, no chromote. This is a
  materially different thing from the automation-evasion path that was
  paused before: it reuses a token Mark's own session already legitimately
  earned, rather than trying to trick the WAF into granting a fresh one to
  a fake client. See the header comment in `R/02_scrape_histograms.R` and
  `DECISIONS.md` for the full reasoning and caveats (cookie expiry,
  possible TLS-fingerprint binding that hasn't been ruled out yet).
  **Confirmed working** by Mark's smoke test, and by ~250+ clean fetches at
  the conservative 3-6s pacing during wave 1 -- see `DECISIONS.md` for why
  that pacing was chosen initially and why wave 2 (below) reasonably speeds
  it up now that there's real evidence behind it.
- **Sample selection refactored around three explicit reasons for
  inclusion** (`R/00_sampling.R`, new): rather than a separate hand-rolled
  script per new sampling need (which had become duplicated,
  copy-pasted logic), every draw now goes through one shared
  `draw_sample(pool, strategy, sample_source, ...)` driver with a small,
  swappable strategy function:
  - **notable-per-era** (`sample_stratified_by_era()`, used by
    `01a_sample_core.R` for the `core` and `tv_topup` cohorts) --
    equal quota per decade, most-voted within each, so the bake-off isn't
    dominated by recent franchise titles.
  - **representative-of-everything** (`sample_pps()`, used by
    `01b_sample_representative.R`) -- probability of selection
    proportional to votes across the whole eligible pool, pre-shuffled
    into fetch order. This one script is now reusable indefinitely for
    "fetch another batch" -- just bump `target_n` and re-source it; every
    run automatically excludes everything drawn by any previous run.
  - **deliberately curated** (`sample_explicit()`, used by
    `01c_sample_curated.R`) -- an explicit, named tconst list. Right now
    that's the known-brigaded reference titles: previously excluded from
    the sample entirely, they're now *also* fetched into their own
    `curated_brigaded`-tagged cohort, so their actual histograms can be
    inspected and compared rather than just being kept out of the "clean"
    training data.
  Each strategy is a pure function (pool in, selected rows out);
  `draw_sample()` is the only place that excludes already-sampled titles,
  tags `sample_source`, and writes the output CSV -- so adding a genuinely
  new reason for inclusion later is one small function, not a new
  copy of the whole draw-and-write flow. See `DECISIONS.md` for the
  duplication this replaced and why the earlier "just bump wave2's target
  and re-run it" instinct would quietly have overwritten the previous
  batch's manifest.
- **Fixed a real bug: failed histogram fetches were silently treated as
  permanently resolved.** Every cached fetch used to be a bare 10-row (ok)
  or 0-row (any failure) tibble, with no record of *why* a failure
  happened -- so a genuine block or transient error would be cached
  identically to IMDb legitimately having nothing to show, and never
  retried, forever. An audit of the real cache (3,750 attempted fetches)
  found 2,152 (57%) were 0-row, ALL of them a confirmed, well-formed empty
  response (`"histogram": {}`) that correlates strongly with vote count
  (90% empty under 2,000 votes, 14% empty above 500k) -- not with time,
  so this wasn't "IMDb went quiet partway through," it's a stable,
  vote-count-dependent feature of the endpoint. `fetch_histogram()` now
  returns a structured status (`ok`/`no_data`/`http_error`/`parse_error`)
  so only genuinely final outcomes stop being retried;
  `R/migrate_histogram_cache_schema_once.R` (one-time) reclassifies the
  existing cache accordingly. See `DECISIONS.md` for the full audit,
  including a separate, still-open finding (NOT fixed, flagged for
  verification): even successful fetches return only ~3-5% of a title's
  true `numVotes`, consistently since the very first smoke test -- worth
  checking against a live browser view before trusting the fitted models
  as characterising the whole vote history.
- **Operational files and the DuckDB warehouse are now deliberately
  separate** (Mark's "Schroders standard": operational store and data
  warehouse are two thoroughly distinct steps, never one system doing
  both jobs). Concretely:
  - Title selection (01, 01b) and scraping (02) touch **only plain
    files** -- `data/processed/*sample_titles*.csv` (any file matching
    that naming convention, no registration needed) and one
    `data/raw/histograms/{tconst}.rds` per attempted fetch. Neither script
    imports or calls anything in `R/00_db.R`; `R/00_files.R` is their
    entire shared vocabulary (`read_all_sample_titles()`,
    `histogram_is_cached()`, `titles_missing_histograms_from_files()`).
  - `data/imdb_polarisation.duckdb` (`R/00_db.R`) is a disposable,
    rebuildable-from-files **copy for analysis to query** -- joins,
    aggregates, dbplyr. `rehydrate_db()` drops and recreates both tables
    from whatever's currently on disk; nothing incrementally upserts
    into it. You can delete the `.duckdb` file at any point and get it
    back exactly by calling `rehydrate_db()` again.
  - This is what makes "add another couple of thousand titles later"
    smooth: write a new `*sample_titles*.csv` (excluding
    `read_all_sample_titles()`), call `fetch_missing()` (script 02) to
    top up the `.rds` cache, then call `rehydrate_db()` once, explicitly,
    when you're ready for analysis to see it. No wave-tracking, no
    upsert logic, no shared-connection concurrency to worry about on the
    scraping side at all.
  - This supersedes an earlier, short-lived design (scraping upserting
    straight into DuckDB) that turned out to still be too tightly
    coupled -- see `DECISIONS.md` for both the earlier version and why
    it was replaced.
- **Known-brigaded titles** (`reference/known_brigaded_titles.csv`,
  hand-curated and citation-checked) are excluded from the `candidates`
  pool that `core`/`tv_topup`/`representative` all draw from, and the
  `core` cohort has a decade-stratified ~250-title tvEpisode-only top-up
  on top of the original ~500 (which in practice was almost all movies),
  so TV ends up a deliberate ~1/3 of that combined sample. See
  `DECISIONS.md` for the verification pass on the brigading claims
  (several from the initial research were dropped or flagged as unverified
  rather than trusted as-is).
- **Found an alternative pilot data source**: CRAN's `ggplot2movies`
  package ships a `movies` dataset with `r1`-`r10` columns -- an actual
  per-decile vote-share histogram, no scraping required, for ~58,800
  titles. Caveats: movies only (no TV episodes), a frozen ~2009-2010
  snapshot, and the package's own docs describe the `r1`-`r10` scaling
  ambiguously ("multiplying by ten gives percentile to nearest 10%") --
  verify by checking `rowSums(r1:r10)` against `votes` before trusting it
  as exact counts. Good for testing the M0-M3 bake-off immediately while
  the live scraper is paused; not wired into this pipeline yet (no
  `tconst` to join against the rest of the sample).
- **The "only ~3-5% of numVotes" finding above turned out to have a
  concrete explanation, and script 02 has been rewritten a fourth time to
  fix it.** The GraphQL persisted-query hash used since day one turned out
  to be Turkey's country-filtered view of the ratings breakdown, not the
  global one -- IMDb's ratings widget has per-country filter buttons, each
  firing a different persisted-query hash with identical variables, and
  this project had unknowingly captured Turkey's. The genuine global
  histogram is server-rendered directly into the ratings page's own HTML
  (`__NEXT_DATA__`), which is WAF-gated the same way the very first
  scraping attempt was. Fix: a real, visible (non-headless) Chrome window,
  remote-debugged via `chromote` and driven from R -- not the fresh
  headless instance that got blocked at the start of this project. Chrome
  136+ requires a non-default `--user-data-dir` alongside
  `--remote-debugging-port` (a real Google security fix against exactly
  the cookie-theft technique this project was hoping to reuse
  legitimately), so this uses a throwaway profile rather than Mark's real
  one -- fine here, since the ratings page needs no login, only a genuine
  browser solving WAF's own JS challenge. Validated against Shawshank
  (3,214,944 votes recovered vs a View Source capture of 3,214,727 taken
  hours earlier -- the small gap is organic vote growth, not an error).
  **Every previously-cached histogram has been deleted and needs
  re-fetching under this engine** -- see `DECISIONS.md` for the full
  saga, the exact Chrome relaunch command, and why one-`.rds`-per-title
  (not a SQLite operational store) is still the right call at this scale.
- **Movies, shows, and episodes are now three parallel entity kinds, not
  two.** Before running the re-fetch, checked how TV shows-as-a-whole
  (distinct from their individual episodes) were being handled -- badly:
  `candidates` never included a show's own tconst at all, and the
  known-brigaded resolver's TV branch only ever resolved to episode
  tconsts, never the show's. She-Hulk: Attorney at Law hit a second,
  compounding bug on top of that -- IMDb classifies it `tvMiniSeries`, not
  `tvSeries`, so the reference CSV's `title_type == "tvSeries"` match found
  zero rows, silently resolving that entire entry to nothing (not the
  show, not one episode). The show's own tconst (`tt10857160`) actually
  carries 210,694 votes at 5.2/10 -- 8-13x any single episode -- which is
  where the documented 44.1%/44.4% bimodal contamination actually lives.
  Fixed: `01_build_universe.R` now has one shared `classify_entity_kind()`
  vocabulary (movie / show [tvSeries + tvMiniSeries] / episode), `candidates`
  includes shows, the resolver returns a show's own tconst alongside its
  episodes (not instead of), and `01a_sample_core.R` gained a third draw,
  `show_topup`, alongside `core`/`tv_topup`. See `DECISIONS.md` for the
  full writeup and the real numbers checked against the bulk data.

## Folder structure

```
R/
  00_files.R              -- OPERATIONAL layer: read_all_sample_titles(),
                             histogram_cache_path()/histogram_is_cached(),
                             titles_missing_histograms_from_files(). No
                             database dependency at all -- plain files only.
  00_db.R                 -- WAREHOUSE layer: rehydrate_db() rebuilds
                             data/imdb_polarisation.duckdb from scratch from
                             00_files.R's files; db_read_titles()/
                             db_read_histograms() for analysis to query.
  00_sampling.R           -- shared selection logic: sample_stratified_by_era()/
                             sample_pps()/sample_explicit() (pure strategies) +
                             draw_sample() (the one function that excludes
                             already-sampled titles, tags sample_source, and
                             writes the CSV -- every script below just calls
                             this with a different pool/strategy/tag)
  01_build_universe.R     -- official bulk datasets -> `candidates` pool +
                             known-brigaded resolution. No draw here --
                             01a/01b/01c all source this, so it must be a
                             no-op with respect to the sample itself.
  01a_sample_core.R       -- draws the "core" (~500) and "tv_topup" (~250)
                             notable-per-era cohorts via draw_sample() --
                             a one-time, named draw, unlike 01b
  01b_sample_representative.R -- the "representative of everything" cohort:
                             votes-weighted random draw, repeatable
                             indefinitely -- bump target_n and re-source for
                             another batch, draw_sample() handles the rest
  01c_sample_curated.R    -- the "deliberately curated" cohort: the
                             known-brigaded reference titles, fetched (not
                             just excluded) under their own sample_source tag
  02_scrape_histograms.R -- per-title vote histogram via IMDb's internal GraphQL
                             endpoint; caches one .rds per tconst (a structured
                             status -- ok/no_data/http_error/parse_error, not a
                             bare tibble, see DECISIONS.md); fetch_missing()
                             fetches whatever's still unresolved across every
                             sample CSV on disk -- purely file-vs-file, no DB
  migrate_histogram_cache_schema_once.R -- ONE-TIME migration for cache files
                             written before the status field existed; safe to
                             re-run, no-ops on anything already migrated
  03_fit_models.R         -- M0-M3 model definitions + MLE fitting harness;
                             reads from the warehouse (db_read_histograms())
  04_compare_models.R     -- AIC/BIC win tables, nested LRTs, example overlay plot
  05_visualise.R          -- plot_title_fit(), title_param_table(), data loader
  06_aggregate_plots.R    -- smooth-mean vs. raw-mean scatterplot across the sample
app.R                     -- Shiny browser: pick a title, see all 4 fits + params
report.qmd                -- Quarto write-up, sources the above
reference/
  known_brigaded_titles.csv -- hand-curated, citation-checked reference list
                                (tracked in git -- this is curated reference
                                content, not regenerable derived data)
data/
  imdb_polarisation.duckdb -- disposable warehouse copy, gitignored, rebuilt
                               from scratch on every rehydrate_db() call --
                               never itself a source of truth
  raw/histograms/*.rds     -- the actual per-title histogram cache (operational
                               source of truth -- one file per attempted fetch)
  processed/*sample_titles*.csv -- the actual title-sample records (operational
                               source of truth, one CSV per cohort/draw --
                               core_sample_titles.csv, tv_topup_sample_titles.csv,
                               representative_sample_titles.csv,
                               curated_brigaded_sample_titles.csv, and any
                               timestamp-suffixed re-draws -- matched by
                               naming convention, not registered anywhere)
  processed/               -- also holds fitted results, plots (derived, not
                               committed -- see .gitignore)
```

## How to run

**If you have cache files from before the fetch-status fix** (i.e. any
`.rds` in `data/raw/histograms/` written before `fetch_result()`/`status`
existed -- see DECISIONS.md), run the one-time migration FIRST, once,
before anything below:

```r
source("R/migrate_histogram_cache_schema_once.R")  # safe to re-run --
                                     # no-ops on anything already migrated
```

In order, from the project root, in a fresh R session:

```r
source("R/01a_sample_core.R")       # sources 01_build_universe.R first --
                                     # ~1-2 min, downloads ~250MB total,
                                     # including title.episode.tsv.gz. Watch
                                     # the console for any "no match"/
                                     # "ambiguous match" warnings from the
                                     # known-brigaded resolution step -- an
                                     # unresolved entry silently excludes
                                     # nothing rather than erroring. Draws
                                     # "core" and "tv_topup" (see
                                     # data/processed/core_sample_titles.csv,
                                     # tv_topup_sample_titles.csv) -- no
                                     # database touched here at all.
source("R/02_scrape_histograms.R")  # then manually: run_smoke_test() first!
                                     # inspect the printed histograms before
                                     # trusting the parser at scale, then
                                     # run_full_batch(sample_csv =
                                     #   "data/processed/core_sample_titles.csv")
                                     # -- each result lands as its own .rds
                                     # file in data/raw/histograms/, no DB,
                                     # no compile step
source("R/01b_sample_representative.R")  # optional: a votes-weighted random
                                     # draw across everything, excluding
                                     # every tconst already in any
                                     # *sample_titles*.csv on disk, written
                                     # already in its final shuffled fetch
                                     # order; re-run any time later (bump
                                     # target_n) for another batch -- then
                                     # run_full_batch(sample_csv =
                                     #   attr(representative_sample, "path"),
                                     #   min_delay = 0.25, max_delay = 0.75)
                                     # -- faster pacing than the core batch's
                                     # default, reasonable given every batch
                                     # so far has run clean; see DECISIONS.md
source("R/01c_sample_curated.R")    # optional: fetches the known-brigaded
                                     # reference titles themselves (tagged
                                     # sample_source = "curated_brigaded"),
                                     # so they can be compared against the
                                     # rest of the sample instead of only
                                     # ever being excluded from it
# fetch_missing()                   # the general "I added more titles, go
                                     # fetch whatever's pending" entry point
                                     # for anything above, or an ad-hoc
                                     # top-up later -- write a new
                                     # *sample_titles*.csv (excluding
                                     # read_all_sample_titles()) and call
                                     # this; purely file-vs-file, no DB
rehydrate_db()                      # R/00_db.R -- the ONE explicit step that
                                     # builds/refreshes the DuckDB warehouse
                                     # from every sample CSV + cached
                                     # histogram currently on disk. Nothing
                                     # above does this automatically -- run
                                     # it yourself, whenever you want
                                     # analysis to see the latest fetches.
source("R/03_fit_models.R")         # then: fits <- run_all_titles() --
                                     # reads from the warehouse as of the
                                     # last rehydrate_db() call
source("R/04_compare_models.R")     # win tables, LRTs, example overlay
source("R/06_aggregate_plots.R")    # the smooth-mean vs raw-mean scatter
```

Then either open `report.qmd` in RStudio and render, or run the interactive
browser:

```r
shiny::runApp()   # from the project root, needs data/processed/* to exist
```

## Dependencies

`tidyverse`, `httr2`, `jsonlite`, `DBI`, `duckdb`, `extraDistr`
(Beta-Binomial pmf), `shiny`, `ggrepel`, `chromote`. `chromote` was tried
and shelved once already (headless mode got escalating-blocked -- see
`DECISIONS.md`) but is back as an active dependency: script 02's current
fetch engine drives a real, non-headless Chrome tab via `chromote`'s
attach-to-existing-browser mode, not a fresh headless instance. No
Stan/brms/CUB package dependency -- all four models are hand-written
likelihoods (see `DECISIONS.md` for why).

### One-time setup for script 02

Script 02's current engine needs a real Chrome window running with a
remote debugging port open, pointed at a non-default profile (required
since Chrome 136 -- see `DECISIONS.md`):

```
Start-Process "C:\Program Files\Google\Chrome\Application\chrome.exe" `
  -ArgumentList "--remote-debugging-port=9222", "--user-data-dir=C:\temp\imdb_chrome_debug"
```

Confirm `http://localhost:9222/json/version` returns JSON before running
anything in script 02 -- `get_browser_session()` checks this itself and
fails with this same instruction if it can't connect. No IMDb login or
cookie needed for this engine (the ratings page itself needs none); the
one-time `data/raw/imdb_cookie.txt` cookie setup below is now only needed
if you specifically want to call the historical
`fetch_histogram_graphql_turkey_only()` for a Turkey-vs-global comparison.

<details>
<summary>Historical: cookie setup for the old GraphQL (Turkey-only) engine</summary>

Open any imdb.com page, DevTools (F12) > Network > filter "graphql", reload,
click a request to `caching.graphql.imdb.com`, copy the `cookie` request
header's value, and save it as the only line in `data/raw/imdb_cookie.txt`
(gitignored -- never commit this, it contains live auth tokens).

</details>

## Known gaps / not yet built

- No hierarchical/pooled model (M4) yet -- that's the stage that makes
  "how unusual is this title's boundary mass" actually identifiable, per
  the discussion in `DECISIONS.md`. Solo-title M2/M3 fits should not be
  over-interpreted as contamination estimates in isolation.
- M1 (CUB) is the plain feeling+uncertainty form, no shelter effect --
  a genuine two-sided shelter extension wasn't implemented (see
  `DECISIONS.md`).
- Scraper (script 02) is confirmed working end-to-end against a live
  response for the current (browser-driven) engine -- see `DECISIONS.md`.
  The full re-fetch of the whole sample under this engine hasn't been run
  yet: every previously-cached histogram was deleted (it reflected
  Turkey's country filter, not global sentiment -- see `DECISIONS.md`),
  so this is the actual next step, not a nice-to-have. Expect it to take
  hours over thousands of titles, each involving a real page load.
- The old GraphQL engine's "no_data" classification (empty-histogram JSON
  shape) was verified against real cached responses before being trusted.
  The new browser engine's "no_data" heuristic (a string match against the
  raw page source, since `__NEXT_DATA__`'s exact key path wasn't fully
  mapped) has NOT had the same verification pass yet -- worth spot-
  checking the first several real "no_data" results during the re-fetch.
- The known-brigaded exclusion list (`reference/known_brigaded_titles.csv`)
  is deliberately conservative: several claims from the initial research
  pass were dropped entirely (unverifiable / likely folklore) or kept but
  marked `contested` and NOT auto-excluded (weak/small evidence) -- see
  `DECISIONS.md` for the full verification writeup, including one claim
  (Taskmaster series 18 / Rosie Jones being covered by a specific academic
  paper) that turned out to be a fabricated attribution once the actual
  paper was checked. Worth revisiting/expanding this list over time rather
  than treating it as final.
- `rehydrate_db()` does a full drop-and-recreate of both DuckDB tables from
  every file on disk, every time it's called -- fine at this project's
  scale (thousands of rows) but a full re-read+rewrite, not an incremental
  update. If that stops being cheap enough, the fix is filtering to files
  newer than the database's own mtime rather than rebuilding wholesale --
  not built pre-emptively since it's only worth the complexity once the
  simple version actually becomes slow. Scraping itself no longer touches
  DuckDB at all, so the earlier concern about per-title connection
  overhead during fetching is moot.

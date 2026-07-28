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
- First real run (by Mark) surfaced two bugs, now fixed in `01_get_title_list.R`:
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
- **Wave 2 added**: `R/01b_wave2_sample.R` draws a further votes-weighted
  random sample (probability of selection proportional to `numVotes`,
  sampled without replacement from the full eligible pool minus whatever's
  already been drawn) as a complement to wave 1's deliberately-balanced
  decade stratification. The output CSV is written already shuffled into
  its final fetch order, so an interrupted fetch run leaves an unbiased
  random subsample rather than one skewed toward whatever order the file
  happened to be sorted in.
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
- **Sample redesigned**: `01_get_title_list.R` now also (a) excludes a
  hand-curated, citation-checked list of known-brigaded titles
  (`reference/known_brigaded_titles.csv`) from the sample entirely, and
  (b) adds a decade-stratified ~250-title tvEpisode-only top-up on top of
  the original ~500 (which in practice was almost all movies), so TV ends
  up a deliberate ~1/3 of the combined ~750-title sample. See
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
  01_get_title_list.R    -- official bulk datasets -> ~750-title stratified sample
                             (~500 core + ~250 tvEpisode top-up), known-brigaded
                             titles excluded; writes a *sample_titles*.csv,
                             nothing else (no DB touch)
  01b_wave2_sample.R      -- a second, votes-weighted random sample (complements
                             wave 1's deliberately-balanced design); writes a
                             *sample_titles*.csv, nothing else
  02_scrape_histograms.R -- per-title vote histogram via IMDb's internal GraphQL
                             endpoint; caches one .rds per tconst;
                             fetch_missing() fetches whatever's pending across
                             every sample CSV on disk, regardless of which wave
                             added it -- purely file-vs-file, no DB involved
  03_fit_models.R         -- M0-M3 model definitions + MLE fitting harness;
                             reads from the warehouse (db_read_histograms())
  04_compare_models.R     -- AIC/BIC win tables, nested LRTs, example overlay plot
  05_visualise.R          -- plot_title_fit(), title_param_table(), data loader
  06_aggregate_plots.R    -- smooth-mean vs. raw-mean scatterplot across the sample
app.R                     -- Shiny browser: pick a title, see all 4 fits + params
report.qmd                -- Quarto write-up, sources the above
reference/
  known_brigaded_titles.csv -- hand-curated, citation-checked exclusion list
                                (tracked in git -- this is curated reference
                                content, not regenerable derived data)
data/
  imdb_polarisation.duckdb -- disposable warehouse copy, gitignored, rebuilt
                               from scratch on every rehydrate_db() call --
                               never itself a source of truth
  raw/histograms/*.rds     -- the actual per-title histogram cache (operational
                               source of truth -- one file per attempted fetch)
  processed/*sample_titles*.csv -- the actual title-sample records (operational
                               source of truth, one CSV per wave, matched by
                               naming convention, not registered anywhere)
  processed/               -- also holds fitted results, plots (derived, not
                               committed -- see .gitignore)
```

## How to run

In order, from the project root, in a fresh R session:

```r
source("R/01_get_title_list.R")     # ~1-2 min, downloads ~250MB total; also
                                     # downloads title.episode.tsv.gz now.
                                     # Watch the console for any "no match"/
                                     # "ambiguous match" warnings from the
                                     # known-brigaded exclusion step -- an
                                     # unresolved entry silently excludes
                                     # nothing rather than erroring. Writes
                                     # data/processed/bakeoff_sample_titles.csv
                                     # -- no database touched here at all.
source("R/02_scrape_histograms.R")  # then manually: run_smoke_test() first!
                                     # inspect the printed histograms before
                                     # trusting the parser at scale, then
                                     # run_full_batch() (each result lands as
                                     # its own .rds file in
                                     # data/raw/histograms/ -- no DB, no
                                     # compile step)
source("R/01b_wave2_sample.R")      # optional second wave: a votes-weighted
                                     # random draw, excluding every tconst in
                                     # every *sample_titles*.csv already on
                                     # disk, written already in its final
                                     # shuffled fetch order; then
                                     # run_full_batch(sample_csv =
                                     #   "data/processed/wave2_sample_titles.csv",
                                     #   min_delay = 0.75, max_delay = 1.5)
                                     # -- faster pacing than wave 1's default,
                                     # reasonable given wave 1 ran clean; see
                                     # DECISIONS.md
# fetch_missing()                   # the general "I added more titles, go
                                     # fetch whatever's pending" entry point
                                     # for wave 3+ / ad-hoc top-ups later --
                                     # write a new *sample_titles*.csv
                                     # (excluding read_all_sample_titles())
                                     # and call this; purely file-vs-file,
                                     # no database involved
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
(Beta-Binomial pmf), `shiny`, `ggrepel`. `chromote` was tried and shelved
(see `DECISIONS.md`) -- no longer a dependency. No Stan/brms/CUB package
dependency -- all four models are hand-written likelihoods (see
`DECISIONS.md` for why).

### One-time setup for script 02

Script 02 needs your own IMDb session cookie (it reuses a token your
browser already legitimately earned, rather than scraping the page). Open
any imdb.com page, DevTools (F12) > Network > filter "graphql", reload,
click a request to `caching.graphql.imdb.com`, copy the `cookie` request
header's value, and save it as the only line in `data/raw/imdb_cookie.txt`
(gitignored -- never commit this, it contains live auth tokens). Refresh it
the same way if the scraper starts failing again later.

## Known gaps / not yet built

- No hierarchical/pooled model (M4) yet -- that's the stage that makes
  "how unusual is this title's boundary mass" actually identifiable, per
  the discussion in `DECISIONS.md`. Solo-title M2/M3 fits should not be
  over-interpreted as contamination estimates in isolation.
- M1 (CUB) is the plain feeling+uncertainty form, no shelter effect --
  a genuine two-sided shelter extension wasn't implemented (see
  `DECISIONS.md`).
- Scraper (script 02) is confirmed working against a live response (Mark's
  smoke test). Whether AWS WAF binds the session token to the TLS
  fingerprint of the client that requested it was a real open question
  before that test but is now moot in practice -- it clearly isn't blocking
  this. Still worth remembering the cookie will expire eventually (see
  "One-time setup" above).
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

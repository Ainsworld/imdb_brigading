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
- **Wave 2 added**: `R/01b_wave2_sample.R` draws a further ~1000-title
  votes-weighted random sample (probability of selection proportional to
  `numVotes`, sampled without replacement from the full eligible pool minus
  wave 1's picks) as a complement to wave 1's deliberately-balanced decade
  stratification. The output CSV is written already shuffled into its
  final fetch order, so an interrupted fetch run leaves an unbiased random
  subsample rather than one skewed toward whatever order the file happened
  to be sorted in. `run_full_batch()` and a new `compile_histograms()`
  (script 02) were adjusted to support fetching/compiling multiple sample
  waves without one wave's output silently overwriting another's.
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
  01_get_title_list.R    -- official bulk datasets -> ~750-title stratified sample
                             (~500 core + ~250 tvEpisode top-up), known-brigaded
                             titles excluded
  01b_wave2_sample.R      -- a second, ~1000-title votes-weighted random sample
                             (complements wave 1's deliberately-balanced design)
  02_scrape_histograms.R -- per-title vote histogram via IMDb's internal GraphQL endpoint
  03_fit_models.R         -- M0-M3 model definitions + MLE fitting harness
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
  raw/        -- downloaded IMDb bulk datasets + cached per-title histograms
  processed/  -- sample list, fitted results, plots, csvs (all derived, not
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
                                     # nothing rather than erroring.
source("R/02_scrape_histograms.R")  # then manually: run_smoke_test() first!
                                     # inspect the printed histograms before
                                     # trusting the parser on all ~750 titles,
                                     # then run_full_batch()
source("R/01b_wave2_sample.R")      # optional second wave: writes
                                     # wave2_sample_titles.csv (~1000 titles,
                                     # votes-weighted random draw, already in
                                     # its final shuffled fetch order)
                                     # then: run_full_batch(sample_csv =
                                     #   "data/processed/wave2_sample_titles.csv",
                                     #   min_delay = 0.75, max_delay = 1.5)
                                     # -- faster pacing than wave 1's default,
                                     # reasonable given wave 1 ran clean; see
                                     # DECISIONS.md
compile_histograms(c(               # once whichever waves you've run are
  "data/processed/bakeoff_sample_titles.csv",   # fetched: assembles the
  "data/processed/wave2_sample_titles.csv"      # combined analysis-ready
))                                   # histograms_raw.csv from cache (rerun
                                     # this any time; it doesn't append, it
                                     # rebuilds from whatever's cached)
source("R/03_fit_models.R")         # then: fits <- run_all_titles()
source("R/04_compare_models.R")     # win tables, LRTs, example overlay
source("R/06_aggregate_plots.R")    # the smooth-mean vs raw-mean scatter
```

Then either open `report.qmd` in RStudio and render, or run the interactive
browser:

```r
shiny::runApp()   # from the project root, needs data/processed/* to exist
```

## Dependencies

`tidyverse`, `httr2`, `jsonlite`, `extraDistr` (Beta-Binomial pmf), `shiny`,
`ggrepel`. `chromote` was tried and shelved (see `DECISIONS.md`) -- no
longer a dependency. No Stan/brms/CUB package dependency -- all four models
are hand-written likelihoods (see `DECISIONS.md` for why).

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

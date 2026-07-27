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

## Folder structure

```
R/
  01_get_title_list.R    -- official bulk datasets -> ~500-title stratified sample
  02_scrape_histograms.R -- per-title vote histogram via /ratings/ subpage
  03_fit_models.R         -- M0-M3 model definitions + MLE fitting harness
  04_compare_models.R     -- AIC/BIC win tables, nested LRTs, example overlay plot
  05_visualise.R          -- plot_title_fit(), title_param_table(), data loader
  06_aggregate_plots.R    -- smooth-mean vs. raw-mean scatterplot across the sample
app.R                     -- Shiny browser: pick a title, see all 4 fits + params
report.qmd                -- Quarto write-up, sources the above
data/
  raw/        -- downloaded IMDb bulk datasets + cached per-title histograms
  processed/  -- sample list, fitted results, plots, csvs (all derived, not
                 committed -- see .gitignore)
```

## How to run

In order, from the project root, in a fresh R session:

```r
source("R/01_get_title_list.R")     # ~1-2 min, downloads ~250MB total
source("R/02_scrape_histograms.R")  # then manually: run_smoke_test() first!
                                     # inspect the printed histograms before
                                     # trusting the parser on all 500 titles,
                                     # then run_full_batch()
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

`tidyverse`, `httr2`, `rvest`, `jsonlite`, `extraDistr` (Beta-Binomial pmf),
`shiny`, `ggrepel`. No Stan/brms/CUB package dependency -- all four models
are hand-written likelihoods (see `DECISIONS.md` for why).

## Known gaps / not yet built

- No hierarchical/pooled model (M4) yet -- that's the stage that makes
  "how unusual is this title's boundary mass" actually identifiable, per
  the discussion in `DECISIONS.md`. Solo-title M2/M3 fits should not be
  over-interpreted as contamination estimates in isolation.
- M1 (CUB) is the plain feeling+uncertainty form, no shelter effect --
  a genuine two-sided shelter extension wasn't implemented (see
  `DECISIONS.md`).
- Scraper (script 02) has not been smoke-tested against a live IMDb page --
  do this before running the full 500-title batch.

## 01c_sample_curated.R
##
## The "deliberately curated for being an interesting/flagged case" cohort
## (see 00_sampling.R for the three-reasons-for-inclusion framing). Right
## now that's exactly the known-brigaded reference list
## (reference/known_brigaded_titles.csv) -- titles excluded from every
## statistically-drawn cohort (01, 01b) so the "clean" bake-off sample
## isn't seeded with already-contaminated vote histories, but that's a
## reason to exclude them from *that* sample, not a reason never to fetch
## their histograms at all.
##
## Being flagged as known-brigaded is genuinely one of the reasons a title
## is *interesting*, in exactly the same sense that being highly-voted in
## its era (01) or representative of the whole population (01b) are -- it
## just calls for its own tag rather than either of those two. Tagged here
## as sample_source = "curated_brigaded" so downstream analysis can filter
## it in or out explicitly (e.g. `filter(sample_source != "curated_brigaded")`
## for the bake-off itself, or the opposite to specifically compare
## known-brigaded titles' actual fitted shapes against the rest of the
## sample -- see DECISIONS.md's open question re: Taskmaster UK Series 18,
## which this makes directly answerable instead of a research question).
##
## Sources 01_build_universe.R (NOT 01a_sample_core.R) to reuse `basics`,
## `ratings`, `known_brigaded` (the resolved reference-list tconsts) --
## title selection here still touches only plain files, no database,
## matching 01a/01b/02. Sourcing 01a instead would silently trigger an
## unwanted extra core/tv_topup redraw every time this script runs -- see
## 01a's header comment for why that split exists.

source("R/01_build_universe.R")

library(tidyverse)

# ---- pool -----------------------------------------------------------------
# Built directly from basics+ratings, deliberately NOT filtered through
# `candidates` -- `candidates` already excludes known-brigaded titles (and
# applies min_votes/isAdult filters meant for the statistical draws), which
# is exactly the pool this script needs to bypass in order to fetch them at
# all. isAdult is still excluded on general principle; min_votes is not --
# a curated case is worth fetching regardless of vote count.
curated_pool <- basics |>
  filter(isAdult == "0") |>
  inner_join(ratings, by = "tconst") |>
  filter(!is.na(startYear)) |>
  mutate(
    year_bin = if_else(
      startYear < year_floor,
      paste0("pre-", year_floor),
      as.character(year_floor + (startYear - year_floor) %/% year_bin_width * year_bin_width)
    )
  )

# ---- draw ---------------------------------------------------------------
# sample_explicit() just selects the named tconsts (no statistical draw) --
# draw_sample() still handles the shared bits: excluding anything already
# recorded (so re-running this after the reference list grows only adds
# the new entries), tagging sample_source, writing the CSV.
curated_sample <- draw_sample(curated_pool, sample_explicit, "curated_brigaded", tconsts = known_brigaded$tconst)

message(
  "Curated (known-brigaded) sample: drew ", nrow(curated_sample), " of ",
  n_distinct(known_brigaded$tconst), " resolved reference-list tconsts ",
  "(the rest were already fetched by an earlier run of this script)."
)

# ---- fetching -------------------------------------------------------------
# Small, fixed-size list -- no need for the faster pacing used on the big
# statistical draws; keep the conservative default.
#
# source("R/02_scrape_histograms.R")
# histograms_curated <- run_full_batch(sample_csv = attr(curated_sample, "path"))

## 01b_wave2_sample.R
##
## A second, complementary sample: rather than wave 1's decade-stratified
## design (deliberately balanced across eras, so the functional-form
## bake-off isn't dominated by 2010s-2020s titles), wave 2 is a straight
## probability-proportional-to-votes random draw across the *entire*
## eligible pool -- i.e. a title's chance of being picked is proportional
## to how many people actually voted on it. This gives a sample that looks
## like IMDb's real, naturally vote-weighted population, complementing
## wave 1's deliberately-balanced one -- useful once the bake-off has
## picked a winning functional form and the goal shifts to "mass insights"
## at scale (per the original brief: apply it to thousands of titles).
##
## ORDER MATTERS: the draw is written out already shuffled into its final
## fetch order (fetch_order column), not sorted by votes or anything else.
## If the fetch gets interrupted partway through, whatever's been fetched
## so far is still an unbiased random subsample of the full wave-2 draw --
## sorting by votes (as wave 1's CSV happens to be) would mean an
## interrupted run only ever has the highest-vote titles, which is exactly
## the bias this is designed to avoid.
##
## Sources 01_get_title_list.R to reuse `candidates` (the full eligible
## pool -- movie+tvEpisode, non-adult, min_votes floor, known-brigaded
## titles already excluded). Which titles are already spoken for is checked
## purely against files on disk -- read_all_sample_titles() (00_files.R)
## reads every *sample_titles*.csv there is, wave 1's included -- not a
## database. This script has no database dependency at all, matching
## 01/02: title selection and scraping only ever touch plain files;
## rehydrate_db() (00_db.R) is the separate step that makes any of this
## visible to analysis. Re-running 01_get_title_list.R is deterministic
## (no randomness in its own stratified selection), so sourcing it here is
## safe to repeat.

source("R/01_get_title_list.R")

library(tidyverse)

# ---- config -----------------------------------------------------------

wave2_target_n <- 3000  # adjust freely -- this is just a number, not a design constraint

## Fixed seed so this script produces the SAME draw (and the same fetch
## order) every time it's re-run, rather than a fresh random sample each
## time -- makes "wave 2" a well-defined, reproducible set rather than a
## moving target if the script gets re-sourced after an interruption.
## Change the seed if you deliberately want a different draw.
set.seed(20260728)

# ---- draw ---------------------------------------------------------------

## Excludes against every *sample_titles*.csv already on disk (via
## read_all_sample_titles(), 00_files.R) -- so this correctly excludes
## wave 1 and any other wave already written, and stays correct for a
## hypothetical wave 3 without needing to know wave 2 ever existed, all
## without a database in the loop.
wave2_pool <- candidates |>
  anti_join(read_all_sample_titles(), by = "tconst")

wave2_sample <- wave2_pool |>
  slice_sample(n = min(wave2_target_n, nrow(wave2_pool)), weight_by = numVotes) |>
  ## Belt-and-braces re-shuffle: slice_sample() with weight_by already draws
  ## in a random order, but the fetch-order guarantee here is important
  ## enough (see header) to not quietly depend on that being true of every
  ## dplyr version -- this line makes the final row order's randomness
  ## explicit and independently verifiable rather than incidental.
  slice(sample(n())) |>
  mutate(sample_source = "wave2_pps", fetch_order = row_number()) |>
  select(fetch_order, tconst, titleType, primaryTitle, startYear, year_bin,
         genres, averageRating, numVotes, sample_source)

message(
  "Wave 2: drew ", nrow(wave2_sample), " titles (of ", nrow(wave2_pool),
  " eligible after excluding wave 1) via votes-weighted sampling without ",
  "replacement.\n",
  "  ", sum(wave2_sample$titleType == "movie"), " movies, ",
  sum(wave2_sample$titleType == "tvEpisode"), " tv episodes (",
  round(100 * mean(wave2_sample$titleType == "tvEpisode")), "% tv).\n",
  "  Vote counts range from ", scales::comma(min(wave2_sample$numVotes)),
  " to ", scales::comma(max(wave2_sample$numVotes)),
  " (median ", scales::comma(round(median(wave2_sample$numVotes))), ")."
)

## This CSV -- named to match *sample_titles*.csv (00_files.R) -- is the
## entire operational output of this script. No database write of any
## kind. rehydrate_db() will pick this file up along with every other
## sample CSV once someone runs it.
write_csv(wave2_sample, file.path(data_proc_dir, "wave2_sample_titles.csv"))

# ---- fetching -------------------------------------------------------------
# Wave 1 (~250+ fetches at the conservative 3-6s default) ran clean with no
# blocks -- real evidence the GraphQL approach is stable, not just a
# hopeful guess. On that basis, wave 2 explicitly asks for faster pacing
# here rather than inheriting run_full_batch()'s conservative default --
# still not zero delay (the automation "tell" a bot-management system
# would key off is the request *pattern* -- thousands of sequential
# single-title lookups -- not really the speed, so a small delay costs
# little and still avoids a pure, unthrottled burst). Tune further if you
# want it faster still; there's nothing sacred about these specific
# numbers, only about not going all the way to zero for no real time saving.
#
# source("R/02_scrape_histograms.R")
# histograms_wave2 <- run_full_batch(
#   sample_csv = "data/processed/wave2_sample_titles.csv",
#   min_delay = 0.75, max_delay = 1.5
# )
#
# Each title's histogram lands as its own file in data/raw/histograms/ as
# it's fetched, exactly as wave 1's did -- no database involved here either.
# For a THIRD wave later (or just "a couple more thousand titles"), no new
# numbered script is required: draw more rows (excluding
# read_all_sample_titles(), same pattern as wave2_pool above), write them
# to a CSV matching *sample_titles*.csv, then call fetch_missing() from
# 02_scrape_histograms.R -- it fetches whatever's in any sample CSV but
# doesn't have a cached histogram file yet, regardless of which script or
# wave added it. Once you're ready to analyse, rehydrate_db() (00_db.R)
# loads everything -- every wave's CSV, every cached histogram -- into the
# DuckDB warehouse in one step.

## 01b_sample_representative.R
##
## The "representative of everything" cohort (see 00_sampling.R for the
## three-reasons-for-inclusion framing: notable-per-era / representative /
## deliberately-curated). Probability of selection is proportional to
## votes, across the entire eligible pool -- i.e. this mirrors IMDb's real,
## naturally vote-weighted population, complementing 01's deliberately
## era-balanced design. Useful once the bake-off has picked a winning
## functional form and the goal shifts to "mass insights at scale" (per the
## original brief: apply it to thousands of titles).
##
## Deliberately generalised, not a one-off "wave 2" script: this used to be
## two separate files (01b_wave2_sample.R, a fixed-size named draw, and
## 01c_topup_sample.R, a copy-pasted variant for "fetch more, faster"
## later). Re-running the fixed version with a bigger target_n didn't do
## what it looked like it would do -- see DECISIONS.md's "round 2 of round
## 2" writeup -- and having two near-identical PPS scripts was exactly the
## un-DRY duplication Mark called out. There's only one PPS script now:
## bump `target_n` and re-source this file whenever you want another batch.
## `draw_sample()` (00_sampling.R) already handles excluding everything
## previously drawn (by any script, any run) and writing to a filename that
## won't collide with a prior run, so this really is just "how many more,
## this time" -- nothing else needs to change between runs.

## Sources 01_build_universe.R (NOT 01a_sample_core.R) -- this only needs
## `candidates`, not the one-time core/tv_topup draw. Sourcing 01a instead
## would silently trigger an unwanted extra core/tv_topup redraw every time
## this script runs -- see 01a's header comment for why that split exists.
source("R/01_build_universe.R")

library(tidyverse)

# ---- config -----------------------------------------------------------

target_n <- 3000  # how many NEW titles to draw THIS run (not a running
                   # total -- draw_sample() already excludes everything
                   # drawn by every previous run of this script, so raising
                   # this number adds that many more on top of what's
                   # already there, it doesn't cap the grand total at it)

# ---- draw ---------------------------------------------------------------

representative_sample <- draw_sample(candidates, sample_pps, "representative", n_target = target_n)

message(
  "Representative sample: drew ", nrow(representative_sample), " titles (",
  sum(representative_sample$titleType == "movie"), " movies, ",
  sum(representative_sample$titleType == "tvEpisode"), " tv episodes, ",
  round(100 * mean(representative_sample$titleType == "tvEpisode")), "% tv). ",
  "Vote counts range from ", scales::comma(min(representative_sample$numVotes)),
  " to ", scales::comma(max(representative_sample$numVotes)),
  " (median ", scales::comma(round(median(representative_sample$numVotes))), ")."
)

# ---- fetching -------------------------------------------------------------
# Every earlier batch fetched clean, each faster than the last (wave 1:
# 3-6s: wave 2: 0.75-1.5s) -- real evidence, not just optimism, so this asks
# for faster pacing again. Still not zero: the automation "tell" is the
# request *pattern* (many sequential single-title lookups), not really the
# speed, so a small delay costs little and still avoids a pure, unthrottled
# burst. See DECISIONS.md for the full reasoning each time this got faster.
#
# source("R/02_scrape_histograms.R")
# histograms <- run_full_batch(
#   sample_csv = attr(representative_sample, "path"),  # see note below
#   min_delay = 0.25, max_delay = 0.75
# )
#
# `draw_sample()` returns the drawn tibble but not the path it wrote to
# directly on the object -- read the message() above (or re-derive it with
# unique_sample_path()) for the exact filename if you want run_full_batch()
# to preserve this run's shuffled fetch_order. Equivalently, just call
# fetch_missing() (02) instead -- it picks up these same titles (and
# anything else pending across every sample CSV) with its own shuffle, no
# path-tracking required either way.

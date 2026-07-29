## 01a_sample_core.R
##
## Draws the "notable-per-era" cohort (see 00_sampling.R for the
## three-reasons-for-inclusion framing): stratify by year bin, take the
## most-voted titles within each bin, so the bake-off isn't dominated by
## recent franchise titles (which vote-count alone would over-select). Run
## twice via draw_sample() -- once against the combined movie+tvEpisode
## pool (sample_source "core" -- in practice this ends up almost all
## movies, since individual episodes rarely out-vote movies within a bin),
## then again against a tvEpisode-only pool (sample_source "tv_topup"), so
## TV ends up a deliberate ~1/3 of the combined sample rather than whatever
## the vote-count competition happens to leave for it.
##
## This is a ONE-TIME, named draw, unlike 01b (repeatable indefinitely) --
## re-sourcing this script won't redraw "core"/"tv_topup" once they already
## exist on disk (draw_sample()'s exclusion logic means there's nothing
## left in the target size to draw a second time at this same n_target),
## but if you deliberately raise target_n/tv_target_n and re-source, it
## will draw the difference as a fresh, separately-timestamped file rather
## than silently redrawing everything -- same safety property as every
## other draw_sample() call.
##
## Deliberately split from universe-building (01_build_universe.R, source()'d
## below): 01b/01c only need the universe (candidates/basics/ratings/
## known_brigaded), not this draw, and having them source THIS file instead
## would silently trigger an unwanted extra core/tv_topup draw every time --
## that's a real bug an earlier version of this project had, not a
## hypothetical one. Source 01_build_universe.R directly if you just want
## `candidates` and friends without drawing "core"/"tv_topup".

source("R/01_build_universe.R")

# ---- config ------------------------------------------------------------

target_n    <- 500   # movie-dominated core sample
tv_target_n <- 250   # additional tvEpisode-only top-up

# ---- draws -----------------------------------------------------------------

core_sample <- draw_sample(candidates, sample_stratified_by_era, "core", n_target = target_n)

# tvEpisode-only top-up: same strategy, restricted to tvEpisode candidates.
# draw_sample() automatically excludes core_sample (just written to disk
# above) since it re-reads read_all_sample_titles() fresh on every call.
tv_topup <- draw_sample(
  candidates |> filter(titleType == "tvEpisode"),
  sample_stratified_by_era, "tv_topup", n_target = tv_target_n
)

message(
  "Combined notable-per-era sample: ", nrow(core_sample) + nrow(tv_topup), " titles ",
  "(", sum(core_sample$titleType == "movie"), " core movies, ",
  sum(core_sample$titleType == "tvEpisode"), " core tv episodes, ",
  nrow(tv_topup), " tv top-up episodes)."
)

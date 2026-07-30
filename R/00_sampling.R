## 00_sampling.R
##
## Shared selection logic for every title-sample script (01/01b/01c). This
## exists because the same three pieces were getting copy-pasted with small
## variations every time a new sampling need came up (core, tv top-up,
## wave 2, an ad-hoc "fetch more, faster" top-up) -- not a good sign, and
## Mark called it out directly: "this whole thing is crying out to be
## refactored... the code is feeling very un-DRY."
##
## The actual design problem underneath the duplication: there isn't one
## reason a title deserves to be in the sample, there are (at least) three,
## and each script was really just "reason X, implemented inline":
##
##   1. REPRESENTATIVE of the population -- probability of selection
##      proportional to votes, across the whole eligible pool. Mirrors
##      IMDb's real, naturally vote-weighted distribution of attention.
##      (`sample_pps()`)
##   2. NOTABLE for its era -- the most-voted-on titles within each decade,
##      so the functional-form bake-off sees the full range of "ordinary"
##      rating-shape variation rather than being dominated by recent
##      franchise titles that a pure votes-weighted draw would over-select.
##      (`sample_stratified_by_era()`)
##   3. DELIBERATELY CURATED for being an interesting/flagged case -- e.g.
##      known-brigaded titles. These are excluded from the pool used by (1)
##      and (2) (so the "clean" bake-off sample isn't seeded with
##      already-contaminated histories) but that doesn't mean they're not
##      worth fetching at all -- comparing a known-brigaded title's actual
##      histogram against the rest of the sample is itself a real analysis
##      (see DECISIONS.md open question re: Taskmaster UK Series 18).
##      (`sample_explicit()`)
##
## Every one of these is "select some rows from a pool, excluding whatever's
## already been selected before, tag *why*, write it out" -- that shared
## shape is `draw_sample()` below. The strategies themselves
## (sample_pps/sample_stratified_by_era/sample_explicit) are plain,
## side-effect-free functions: pool in, selected rows out. `draw_sample()`
## is the only place that touches disk (via 00_files.R) or does the
## exclusion/tagging/writing that must never be duplicated again.
##
## Every script that wants to add to the sample -- 01 (core + tv top-up),
## 01b (representative top-ups, repeatable indefinitely), 01c (curated
## cases) -- is now a short, declarative call into this file: which pool,
## which strategy, which sample_source tag. That's the whole point: adding
## a genuinely new *reason* for inclusion later means writing one new small
## strategy function here, not a new copy of the whole draw-and-write dance.

library(tidyverse)
source("R/00_files.R")

# ---- strategies (pure: pool in, selected rows out) -------------------------

#' Equal quota per year bin (leftover from thin bins redistributed to the
#' rest), then top-numVotes within each bin up to its quota -- "the most
#' notable/talked-about titles from each era."
#'
#' `pool` must already have a `year_bin` column.
#'
#' NOTE: slice_max()'s `n` argument is not data-masked in current dplyr --
#' it's evaluated once, outside the per-group data context, so a per-group
#' column like `quota` (via first(quota)) raises "object 'quota' not found"
#' even though `quota` is a perfectly good column. Rank-then-filter with
#' row_number(), which *is* fully data-masked per group, does the same job.
sample_stratified_by_era <- function(pool, n_target, ...) {
  n_bins <- n_distinct(pool$year_bin)
  base_quota <- floor(n_target / n_bins)

  bin_counts <- pool |> count(year_bin, name = "available")

  first_pass <- bin_counts |>
    mutate(quota = pmin(available, base_quota))

  leftover <- n_target - sum(first_pass$quota)

  quotas <- first_pass |> select(year_bin, available, quota)
  while (leftover > 0 && any(quotas$quota < quotas$available)) {
    quotas <- quotas |>
      arrange(desc(available - quota)) |>
      mutate(quota = if_else(row_number() == 1 & quota < available, quota + 1L, quota))
    leftover <- n_target - sum(quotas$quota)
  }

  pool |>
    left_join(quotas |> select(year_bin, quota), by = "year_bin") |>
    group_by(year_bin) |>
    arrange(desc(numVotes), .by_group = TRUE) |>
    filter(row_number() <= quota) |>
    ungroup() |>
    select(tconst, titleType, primaryTitle, startYear, year_bin, genres, averageRating, numVotes) |>
    arrange(desc(numVotes))
}

#' Probability-proportional-to-votes random draw without replacement,
#' pre-shuffled into final order -- "representative of the real, naturally
#' vote-weighted population," and safe to interrupt partway through a fetch
#' without biasing the subsample toward high-vote titles (see DECISIONS.md,
#' wave 2 writeup, for why the belt-and-braces double shuffle).
sample_pps <- function(pool, n_target, ...) {
  pool |>
    slice_sample(n = min(n_target, nrow(pool)), weight_by = numVotes) |>
    slice(sample(n())) |>
    select(tconst, titleType, primaryTitle, startYear, year_bin, genres, averageRating, numVotes)
}

#' Select an explicit, named set of tconsts from a pool -- "deliberately
#' curated for being an interesting/flagged case," not a statistical draw
#' at all. `pool` should already be restricted to (or at least include) the
#' titles named in `tconsts`; any requested tconst not found in `pool` is
#' warned about rather than silently dropped, since a curated list existing
#' to be *complete* is the entire point of it.
sample_explicit <- function(pool, tconsts, ...) {
  found <- pool |> filter(tconst %in% tconsts)
  missing <- setdiff(tconsts, found$tconst)
  if (length(missing) > 0) {
    warning(
      length(missing), " requested tconst(s) not found in the supplied pool: ",
      paste(missing, collapse = ", "), " -- check they're spelled right and ",
      "that the pool passed to sample_explicit() actually contains them."
    )
  }
  found |>
    select(tconst, titleType, primaryTitle, startYear, year_bin, genres, averageRating, numVotes)
}

# ---- the one shared driver --------------------------------------------------

#' Pick a filename that matches the *sample_titles*.csv convention
#' (00_files.R) and won't silently clobber a previous run. The first call
#' for a given `tag` gets the clean, readable name; if that file already
#' exists (e.g. you're re-running the same top-up strategy again later),
#' it gets a timestamp suffix instead of overwriting -- so repeated
#' tinkering is safe by default, not just safe if you remember to rename
#' something yourself.
unique_sample_path <- function(tag, dir = data_proc_dir) {
  base <- file.path(dir, paste0(tag, "_sample_titles.csv"))
  if (!file.exists(base)) return(base)
  timestamped <- file.path(dir, paste0(tag, "_", format(Sys.time(), "%Y%m%d_%H%M%S"), "_sample_titles.csv"))
  message(base, " already exists -- writing this run to ", timestamped, " instead of overwriting it.")
  timestamped
}

#' The single entry point every selection script should call. Handles the
#' three things that must happen every time, identically, regardless of
#' which strategy or reason-for-inclusion is in play:
#'   1. exclude every tconst already recorded in ANY *sample_titles*.csv on
#'      disk (via read_all_sample_titles(), 00_files.R) -- so this is
#'      always safe to call again later with a bigger n_target or an
#'      expanded curated list; it only ever adds what's genuinely new.
#'   2. tag the result with `sample_source` so downstream analysis can
#'      filter by *why* a title is in the sample (e.g. exclude
#'      "curated_brigaded" from the bake-off; report a breakdown by
#'      source).
#'   3. write it to a uniquely-named file matching the sample CSV
#'      convention, and say what it did.
#'
#' @param pool          eligible rows to select from (must have tconst,
#'                       titleType, primaryTitle, startYear, year_bin,
#'                       genres, averageRating, numVotes)
#' @param strategy      one of sample_stratified_by_era / sample_pps /
#'                       sample_explicit (or a new one implementing the same
#'                       "pool + ... -> selected rows" contract)
#' @param sample_source short, filesystem-safe tag recording *why* these
#'                       titles were picked -- becomes both the
#'                       `sample_source` column and (absent a collision)
#'                       the output filename
#' @param ...           passed straight through to `strategy()` -- e.g.
#'                       n_target for the two statistical strategies,
#'                       tconsts for sample_explicit()
#' @param seed          optional -- set before drawing, for the rare case
#'                       where a specific draw needs to be exactly
#'                       reproducible (e.g. a named, citable wave). Most
#'                       repeatable top-ups deliberately don't set one, so
#'                       each run draws freshly from whatever's left.
draw_sample <- function(pool, strategy, sample_source, ..., seed = NULL) {
  if (!is.null(seed)) set.seed(seed)

  already <- read_all_sample_titles()
  eligible <- if (nrow(already) > 0) pool |> anti_join(already, by = "tconst") else pool

  ## `arrange(fetch_order)` here is not cosmetic -- without it, this was a
  ## real bug: `fetch_order` got a genuinely shuffled value, but the ROWS
  ## themselves stayed in whatever order `strategy()` produced (descending
  ## numVotes for sample_stratified_by_era(), a DIFFERENT independent
  ## shuffle for sample_pps()'s own internal slice(sample(n()))). Since
  ## run_full_batch() (02_scrape_histograms.R) just processes the CSV's
  ## physical row order, not this column's value, the "safe to interrupt"
  ## property this column exists for was never actually true for the
  ## core/tv_topup cohorts (fetched strictly highest-votes-first) --
  ## which is also the real explanation for why the no_data rate looked
  ## like it "increased over the course of a run": later rows genuinely
  ## were lower-vote titles, not a random subset of the whole draw. This
  ## line makes the physical row order match the recorded fetch_order
  ## column for every strategy, uniformly, so the property is actually
  ## true from here on.
  selected <- strategy(eligible, ...) |>
    mutate(sample_source = sample_source, fetch_order = sample(row_number())) |>
    arrange(fetch_order)

  path <- unique_sample_path(sample_source)
  write_csv(selected, path)

  message(
    sample_source, ": drew ", nrow(selected), " of ", nrow(eligible), " eligible ",
    "(", nrow(pool) - nrow(eligible), " already spoken for by earlier draws) -> ", path
  )
  # Stashed as an attribute (not a column) so callers can find the exact
  # file this run wrote -- e.g. to hand straight to run_full_batch()'s
  # sample_csv argument -- without needing to re-derive or remember it.
  attr(selected, "path") <- path
  invisible(selected)
}

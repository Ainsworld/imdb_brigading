## 01_get_title_list.R
##
## Build the bake-off sample using IMDb's OFFICIAL non-commercial bulk
## datasets (datasets.imdbws.com). This step needs no scraping at all --
## title.basics + title.ratings give us tconst, titleType, startYear,
## averageRating and numVotes, which is everything needed to pick the
## sample; title.episode additionally maps tvEpisode tconsts to their
## parent series + season/episode number, needed to resolve specific
## episodes in the known-brigaded exclusion list below. Only the per-score
## histogram (script 02) requires hitting anything beyond these bulk files.
##
## Sampling design: stratify by year bin, take the most-voted titles within
## each bin, so the bake-off isn't dominated by recent franchise titles
## (which vote-count alone would over-select). Run twice: once against the
## combined movie+tvEpisode pool (the original ~500-title sample -- in
## practice this ends up almost all movies, since individual episodes
## rarely out-vote movies within a bin), then again against a tvEpisode-only
## pool for a further ~250-title top-up, so TV ends up a deliberate ~1/3 of
## the combined sample rather than whatever the vote-count competition
## happens to leave for it.
##
## Known-brigaded titles (reference/known_brigaded_titles.csv, hand-curated
## and citation-checked -- see DECISIONS.md) are excluded from both pools
## before sampling, so the core bake-off isn't seeded with titles already
## known to have a contaminated vote history.
##
## This script only ever reads/writes plain files (the sample CSV) -- it
## has no database dependency at all. The DuckDB warehouse (00_db.R) is
## rebuilt from these files by rehydrate_db() as a separate, later step for
## analysis; see DECISIONS.md for why that split is deliberate.

library(tidyverse)
library(httr2)

source("R/00_files.R")

# ---- config ------------------------------------------------------------

data_raw_dir   <- "data/raw"
data_proc_dir  <- "data/processed"
reference_dir  <- "reference"
dir.create(data_raw_dir,  recursive = TRUE, showWarnings = FALSE)
dir.create(data_proc_dir, recursive = TRUE, showWarnings = FALSE)

basics_url  <- "https://datasets.imdbws.com/title.basics.tsv.gz"
ratings_url <- "https://datasets.imdbws.com/title.ratings.tsv.gz"
episode_url <- "https://datasets.imdbws.com/title.episode.tsv.gz"

basics_path  <- file.path(data_raw_dir, "title.basics.tsv.gz")
ratings_path <- file.path(data_raw_dir, "title.ratings.tsv.gz")
episode_path <- file.path(data_raw_dir, "title.episode.tsv.gz")

known_brigaded_path <- file.path(reference_dir, "known_brigaded_titles.csv")

target_n       <- 500   # movie-dominated core sample
tv_target_n    <- 250   # additional tvEpisode-only top-up
min_votes      <- 1000  # need a reasonably populated histogram to fit anything
year_bin_width <- 10    # decade bins
year_floor     <- 1950  # bin everything before this into a single "pre-1950" bucket

# ---- download (only if not already cached, with integrity checking) -------
#
# base R's download.file() respects options("timeout"), which defaults to a
# stingy 60s -- title.basics.tsv.gz is ~220MB uncompressed-on-the-wire and
# will not reliably finish in that window. Worse, a timed-out download.file()
# call can still leave a truncated .gz file sitting on disk, which a later
# run will then treat as "already cached" and silently skip re-downloading.
# read_tsv() on a truncated gzip stream does NOT reliably error either -- it
# can just read however many rows it managed to decompress before EOF and
# return that silently. So: use httr2 (its own timeout, better error surface)
# and explicitly validate every file -- cached or freshly downloaded -- by
# test-decompressing it before trusting it.

file_looks_valid <- function(path, min_bytes = 1e6) {
  if (!file.exists(path) || file.size(path) < min_bytes) return(FALSE)
  ok <- tryCatch(
    {
      con <- gzfile(path, "rt")
      on.exit(close(con), add = TRUE)
      length(readLines(con, n = 5)) > 0
    },
    error = function(e) FALSE,
    warning = function(w) FALSE
  )
  isTRUE(ok)
}

ensure_dataset <- function(url, dest, max_tries = 3) {
  for (attempt in seq_len(max_tries)) {
    if (file_looks_valid(dest)) {
      message("Using cached file: ", dest)
      return(invisible(dest))
    }
    if (file.exists(dest)) {
      message("Cached file at ", dest, " failed integrity check -- removing and re-downloading.")
      file.remove(dest)
    }
    message("Downloading ", url, " (attempt ", attempt, "/", max_tries, ")")
    tryCatch(
      {
        request(url) |>
          req_timeout(600) |>
          req_perform(path = dest)
      },
      error = function(e) message("Download attempt failed: ", conditionMessage(e))
    )
  }
  if (!file_looks_valid(dest)) {
    stop(
      "Could not obtain a valid, complete copy of ", url, " after ", max_tries,
      " attempts. Check your network connection and re-run -- this step needs ",
      "the full file, not a partial one."
    )
  }
  invisible(dest)
}

ensure_dataset(basics_url, basics_path)
ensure_dataset(ratings_url, ratings_path)
ensure_dataset(episode_url, episode_path)

# ---- load ----------------------------------------------------------------

basics <- read_tsv(
  basics_path,
  na = "\\N",
  quote = "",
  col_types = cols(
    tconst         = col_character(),
    titleType      = col_character(),
    primaryTitle   = col_character(),
    originalTitle  = col_character(),
    isAdult        = col_character(),
    startYear      = col_integer(),
    endYear        = col_integer(),
    runtimeMinutes = col_character(),
    genres         = col_character()
  )
)

ratings <- read_tsv(
  ratings_path,
  na = "\\N",
  col_types = cols(
    tconst        = col_character(),
    averageRating = col_double(),
    numVotes      = col_integer()
  )
)

episodes <- read_tsv(
  episode_path,
  na = "\\N",
  col_types = cols(
    tconst            = col_character(),
    parentTconst      = col_character(),
    seasonNumber      = col_integer(),
    episodeNumber     = col_integer()
  )
)

# ---- known-brigaded exclusion list -----------------------------------------
# Hand-curated, citation-checked list (reference/known_brigaded_titles.csv --
# see DECISIONS.md for the verification pass and what was deliberately left
# out for weak/unconfirmed sourcing). Resolved to real tconsts here, against
# the bulk datasets, rather than hardcoding IDs that could easily be wrong --
# the only IDs trusted without re-resolving are the handful directly
# confirmed from a live source in DECISIONS.md (known_tconst pre-filled).
#
# Three kinds of row:
#   - titleType == "movie"    -> match basics directly on title + year
#   - titleType == "tvSeries" -> match the series in basics, then exclude
#                                 EVERY episode of it via the episodes table
#   - titleType == "tvEpisode" -> match the parent series, then look up the
#                                 specific season/episode via the episodes
#                                 table to get that one episode's tconst

## Only `confidence == "verified"` entries are actually excluded from the
## sample. A couple of rows in the reference CSV (the Dark Knight / Godfather
## "vote war") are marked `contested` because the real evidence found for
## them was small and equivocal (a ~0.3pp shift in one film's 1-star share --
## see DECISIONS.md) -- not the kind of clear, well-documented contamination
## the verified entries have. They're kept in the reference file as a
## judgement call for whoever reviews this, not silently auto-excluded.
resolve_known_brigaded <- function(path = known_brigaded_path, min_confidence = "verified") {
  if (!file.exists(path)) {
    warning("No known-brigaded reference file at ", path, " -- skipping exclusion.")
    return(tibble(entry_id = character(), tconst = character(), resolved_title = character()))
  }

  entries_all <- read_csv(path, show_col_types = FALSE)
  contested <- entries_all |> filter(confidence != min_confidence)
  if (nrow(contested) > 0) {
    message(
      nrow(contested), " reference entr", if (nrow(contested) == 1) "y is" else "ies are",
      " marked below '", min_confidence, "' confidence and NOT excluded from the sample: ",
      paste(contested$entry_id, collapse = ", "), ". Review these by eye if you want them excluded too."
    )
  }
  entries <- entries_all |> filter(confidence == min_confidence)

  resolve_one <- function(entry_id, confidence, title_type, primary_title, year,
                           series_title, season, episode, known_tconst, note, citation_url) {
    if (!is.na(known_tconst)) {
      match <- basics |> filter(tconst == known_tconst)
      if (nrow(match) == 0) {
        warning(entry_id, ": known_tconst '", known_tconst, "' not found in title.basics -- check it's still valid.")
        return(tibble())
      }
      return(tibble(entry_id = entry_id, tconst = known_tconst, resolved_title = match$primaryTitle[1]))
    }

    if (title_type == "movie") {
      match <- basics |>
        filter(titleType == "movie", primaryTitle == .env$primary_title, startYear == .env$year)
      if (nrow(match) == 0) {
        warning(entry_id, ": no movie match for '", primary_title, "' (", year, ") -- check spelling/year in the reference CSV.")
        return(tibble())
      }
      if (nrow(match) > 1) {
        warning(entry_id, ": ", nrow(match), " ambiguous matches for '", primary_title, "' (", year, ") -- excluding all of them, but verify by eye.")
      }
      return(tibble(entry_id = entry_id, tconst = match$tconst, resolved_title = match$primaryTitle))
    }

    if (title_type %in% c("tvSeries", "tvEpisode")) {
      series_match <- basics |>
        filter(titleType == "tvSeries", primaryTitle == .env$series_title)
      if (nrow(series_match) == 0) {
        warning(entry_id, ": no tvSeries match for '", series_title, "' -- check spelling in the reference CSV.")
        return(tibble())
      }
      if (nrow(series_match) > 1) {
        warning(entry_id, ": ", nrow(series_match), " ambiguous series matches for '", series_title, "' -- using all of them, but verify by eye.")
      }

      if (title_type == "tvSeries") {
        eps <- episodes |> filter(parentTconst %in% series_match$tconst)
        if (nrow(eps) == 0) {
          warning(entry_id, ": series '", series_title, "' matched but has no episodes in title.episode -- nothing excluded.")
          return(tibble())
        }
        ep_titles <- basics |> filter(tconst %in% eps$tconst) |> select(tconst, primaryTitle)
        return(tibble(entry_id = entry_id, tconst = ep_titles$tconst,
                       resolved_title = paste0(series_title, " -- ", ep_titles$primaryTitle)))
      } else {
        eps <- episodes |>
          filter(parentTconst %in% series_match$tconst, seasonNumber == .env$season, episodeNumber == .env$episode)
        if (nrow(eps) == 0) {
          warning(entry_id, ": no S", season, "E", episode, " found for series '", series_title, "' -- check season/episode numbers.")
          return(tibble())
        }
        ep_title <- basics |> filter(tconst %in% eps$tconst) |> select(tconst, primaryTitle)
        return(tibble(entry_id = entry_id, tconst = ep_title$tconst,
                       resolved_title = paste0(series_title, " S", season, "E", episode, " -- ", ep_title$primaryTitle)))
      }
    }

    warning(entry_id, ": unrecognised title_type '", title_type, "' -- skipping.")
    tibble()
  }

  resolved <- entries |>
    pmap_dfr(function(entry_id, confidence, title_type, primary_title, year, series_title,
                       season, episode, known_tconst, note, citation_url) {
      resolve_one(entry_id, confidence, title_type, primary_title, year, series_title,
                  season, episode, known_tconst, note, citation_url)
    })

  resolved
}

known_brigaded <- resolve_known_brigaded()

message(
  "Known-brigaded reference list resolved to ", nrow(known_brigaded), " tconsts ",
  "across ", n_distinct(known_brigaded$entry_id), " entries. Review any warnings above ",
  "before trusting this -- an unmatched entry silently excludes nothing, it doesn't error."
)
write_csv(known_brigaded, file.path(data_proc_dir, "known_brigaded_resolved.csv"))

# ---- filter + join --------------------------------------------------------

candidates <- basics |>
  filter(titleType %in% c("movie", "tvEpisode"), isAdult == "0") |>
  select(tconst, titleType, primaryTitle, startYear, genres) |>
  inner_join(ratings, by = "tconst") |>
  filter(numVotes >= min_votes, !is.na(startYear)) |>
  anti_join(known_brigaded, by = "tconst") |>
  mutate(
    year_bin = if_else(
      startYear < year_floor,
      paste0("pre-", year_floor),
      as.character(year_floor + (startYear - year_floor) %/% year_bin_width * year_bin_width)
    )
  )

# ---- stratified selection --------------------------------------------------
# Equal quota per year bin (leftover from thin bins redistributed to the
# rest), then top-numVotes within each bin up to its quota. Pulled out into a
# function so it can be run once against the combined movie+tvEpisode pool
# (the core ~500) and again against a tvEpisode-only pool (the ~250 top-up),
# rather than duplicating the quota-allocation logic.
#
## NOTE: slice_max()'s `n` argument is not data-masked in current dplyr --
## it's evaluated once, outside the per-group data context, so a per-group
## column like `quota` (via first(quota)) raises "object 'quota' not found"
## even though `quota` is a perfectly good column. Rank-then-filter with
## row_number(), which *is* fully data-masked per group, does the same job.
## `pool` must already have a `year_bin` column (computed once above on
## `candidates`) -- this function only allocates quotas and ranks within
## whatever bins are already present, it doesn't recompute them.
stratified_sample <- function(pool, n_target) {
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

core_sample <- stratified_sample(candidates, target_n) |>
  mutate(sample_source = "core")

message(
  "Core sample: ", nrow(core_sample), " titles across ", n_distinct(core_sample$year_bin),
  " year bins (", sum(core_sample$titleType == "movie"), " movies, ",
  sum(core_sample$titleType == "tvEpisode"), " tv episodes)."
)

# tvEpisode-only top-up: same decade stratification, applied to whichever
# tvEpisode candidates weren't already pulled into the core sample above.
tv_pool <- candidates |>
  filter(titleType == "tvEpisode") |>
  anti_join(core_sample, by = "tconst")

tv_topup <- stratified_sample(tv_pool, tv_target_n) |>
  mutate(sample_source = "tv_topup")

message(
  "TV top-up: ", nrow(tv_topup), " additional tv episodes across ",
  n_distinct(tv_topup$year_bin), " year bins."
)

sample_titles <- bind_rows(core_sample, tv_topup) |>
  arrange(desc(numVotes))

message(
  "Combined sample: ", nrow(sample_titles), " titles ",
  "(", sum(sample_titles$titleType == "movie"), " movies, ",
  sum(sample_titles$titleType == "tvEpisode"), " tv episodes, ",
  round(100 * mean(sample_titles$titleType == "tvEpisode")), "% tv)."
)

## This CSV -- matching the *sample_titles*.csv naming convention
## (00_files.R) -- IS the operational output of this script, full stop.
## Nothing else happens here: no database write, no upsert. Analysis sees
## this data once someone runs rehydrate_db() (00_db.R), which reads every
## such CSV on disk, this one included, without needing to know it exists
## by name.
write_csv(sample_titles, file.path(data_proc_dir, "bakeoff_sample_titles.csv"))

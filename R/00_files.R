## 00_files.R
##
## The OPERATIONAL layer: plain files on disk that title selection (01/01b)
## and histogram scraping (02) read and write directly. No database is
## involved anywhere in this file, deliberately -- this is the durable
## source of truth: inspectable with a text editor, diffable, trivially
## backed up, and exactly what you'd look at by hand to answer "what have
## we actually got so far". `00_db.R`'s DuckDB warehouse is a separate,
## disposable, *rebuildable-from-these-files* copy for analysis to query --
## never the other way around, and nothing in this file or in 01/01b/02
## ever touches the database.
##
## This mirrors the operational-store / data-warehouse split Mark used at
## Schroders: two thoroughly distinct steps, not one system wearing two
## hats. Concretely: you could delete data/imdb_polarisation.duckdb outright
## and reconstruct it byte-for-byte-equivalent from what's in this file's
## purview, any time, via rehydrate_db().
##
## Two kinds of operational file:
##
##   - Title-sample CSVs, one per draw (core_sample_titles.csv,
##     tv_topup_sample_titles.csv, representative_sample_titles.csv,
##     curated_brigaded_sample_titles.csv, and whatever comes after), living
##     in data/processed/ and matching *sample_titles*.csv by NAMING
##     CONVENTION -- read_all_sample_titles() picks up anything matching
##     that pattern automatically. draw_sample() (00_sampling.R) is what
##     writes these; adding a new reason-for-inclusion later is just a new
##     strategy function plus a draw_sample() call, not a new file-handling
##     convention.
##
##   - Per-title histogram caches, one file per attempted fetch:
##     data/raw/histograms/{tconst}.rds. Each holds a structured
##     fetch_result() (tconst/status/detail/fetched_at/data -- see
##     02_scrape_histograms.R), not a bare tibble. `status` is one of:
##       "ok"          -- real 10-row histogram
##       "no_data"     -- confirmed, well-formed empty response from IMDb
##                        (correlates with vote count, not with time --
##                        see DECISIONS.md); final, not a failure
##       "http_error"  -- non-200 response; NOT final, retried later
##       "parse_error" -- 200 but unparseable/unrecognised; NOT final
##       "error"       -- an R-level error during the fetch itself; NOT final
##     Only "ok"/"no_data" count as "already attempted, don't retry"
##     (histogram_is_cached() below) -- this distinction is the fix for a
##     real bug: pre-this-change, ANY cached file (regardless of why it
##     failed) was treated as permanently resolved, so a genuine block or
##     transient error was silently never retried, indistinguishable from
##     IMDb genuinely having nothing to give. See DECISIONS.md for the
##     audit that found this (2,152 of 3,750 cached fetches had been
##     silently marked "done" this way) and R/migrate_histogram_cache_schema_once.R
##     for the one-time fix applied to files written before this change.

library(tidyverse)

samples_glob <- "data/processed/*sample_titles*.csv"
cache_dir    <- "data/raw/histograms"
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)

## Statuses that mean "don't retry this" -- a real histogram, or a
## confirmed-empty one. Everything else is treated as not-yet-resolved.
histogram_final_statuses <- c("ok", "no_data")

#' Every title-sample CSV currently on disk, read and row-bound, one row
#' per tconst (first file wins if the same tconst somehow appears in more
#' than one wave's CSV). This is the single definition of "every title
#' we've ever drawn, across every wave" at the file level -- 01b's
#' already-drawn exclusion check and rehydrate_db()'s `titles` table both
#' call this, so there is exactly one place that logic lives.
## Explicit schema for every *sample_titles*.csv -- deliberately NOT left
## to read_csv()'s per-file automatic type guessing. `year_bin` is always
## a string in R (either "pre-1950" or a decade coerced via as.character())
## but read_csv() infers types independently for each file it opens: a
## cohort with no pre-1950 titles at all (e.g. curated_brigaded, which is
## entirely modern titles) has every year_bin value looking like a plain
## number, so it gets guessed as double, while a cohort spanning back far
## enough to hit the "pre-1950" bucket (core) correctly gets guessed as
## character -- map_dfr() then can't bind a character column from one file
## to a double column from another, and errors. Pinning the schema here
## fixes this permanently rather than just for year_bin specifically --
## the same risk exists, less likely but not impossible, for any other
## column too (e.g. a titles-only-numbers-by-coincidence primaryTitle in a
## very small cohort).
##
## `fetch_order` is deliberately NOT in this pinned list. It's a newer
## column (added when 01/01b/01c were refactored around draw_sample(),
## 00_sampling.R) -- older sample CSVs written before that genuinely don't
## have it (e.g. a leftover bakeoff_sample_titles.csv from before the
## sampling refactor, still real, still load-bearing data, not something
## to delete just because its schema predates a column). Pinning it here
## would make read_csv() warn "named parsers don't match the column
## names" on every such file. Instead: left unpinned (guessed when
## present, which is safe -- every file that has it uses plain small
## integers, no cross-file type conflict risk) and explicitly backfilled
## with NA when a file doesn't have it at all. Nothing downstream
## currently depends on fetch_order's value (the actual fetch order is
## the CSV's own row order, which draw_sample() now explicitly arranges
## by fetch_order before writing -- see 00_sampling.R), so an NA here for
## old rows is a non-issue, not a silent data-quality problem.
sample_titles_col_types <- cols(
  tconst        = col_character(),
  titleType     = col_character(),
  primaryTitle  = col_character(),
  startYear     = col_integer(),
  year_bin      = col_character(),
  genres        = col_character(),
  averageRating = col_double(),
  numVotes      = col_double(),
  sample_source = col_character()
)

read_all_sample_titles <- function() {
  files <- Sys.glob(samples_glob)
  if (length(files) == 0) return(tibble())
  map_dfr(files, function(f) {
    df <- read_csv(f, col_types = sample_titles_col_types)
    if (!"fetch_order" %in% names(df)) df$fetch_order <- NA_integer_
    df
  }) |>
    distinct(tconst, .keep_all = TRUE)
}

histogram_cache_path <- function(tconst) file.path(cache_dir, paste0(tconst, ".rds"))

#' Read the whole structured fetch_result() for a tconst -- errors (rather
#' than returning NULL) if nothing's cached yet; check histogram_is_cached()
#' first if that's a live possibility.
read_cached_histogram_result <- function(tconst) readRDS(histogram_cache_path(tconst))

#' TRUE only if this tconst's cached result is in a FINAL state ("ok" or
#' "no_data") -- FALSE both when nothing's cached yet and when what's
#' cached is a non-final failure (http_error/parse_error/error), so
#' fetch_missing() will retry those rather than treating them as done.
#' A file that fails to read at all (corrupted, or written by a version
#' of this project old enough to predate the status field with no
#' migration run yet) is also treated as not-final -- see
#' R/migrate_histogram_cache_schema_once.R.
histogram_is_cached <- function(tconst) {
  path <- histogram_cache_path(tconst)
  if (!file.exists(path)) return(FALSE)
  result <- tryCatch(readRDS(path), error = function(e) NULL)
  !is.null(result) && !is.null(result$status) && result$status %in% histogram_final_statuses
}

#' Every successfully cached histogram on disk, read and row-bound.
#' "no_data"/failed statuses contribute nothing here, which is correct --
#' only "ok" results have real rows in `$data`.
read_all_cached_histograms <- function() {
  files <- list.files(cache_dir, pattern = "\\.rds$", full.names = TRUE)
  if (length(files) == 0) return(tibble())
  map_dfr(files, function(f) {
    result <- tryCatch(readRDS(f), error = function(e) NULL)
    if (is.null(result) || !identical(result$status, "ok")) return(tibble())
    result$data
  })
}

#' Which known titles (from every sample CSV on disk) still need a fetch
#' attempt -- i.e. don't yet have a FINAL cache result (see
#' histogram_is_cached() above). Purely file-vs-file -- this is what
#' scraping itself uses to decide what's left to fetch (fetch_missing() in
#' 02_scrape_histograms.R), with no database involved. (There's a
#' warehouse-side equivalent, db_titles_missing_histograms() in 00_db.R,
#' for analysis-side diagnostics -- that one's a convenience query against
#' whatever the warehouse was last rehydrated from, not something scraping
#' should depend on.)
#'
#' Returns tconst + primaryTitle (not just a bare tconst vector) so
#' fetch_missing() can print a human-readable progress line per title
#' rather than a bare ID -- see 02_scrape_histograms.R.
titles_missing_histograms_from_files <- function() {
  all_titles <- read_all_sample_titles()
  if (nrow(all_titles) == 0) return(tibble(tconst = character(), primaryTitle = character()))
  all_titles |>
    filter(!vapply(tconst, histogram_is_cached, logical(1))) |>
    select(tconst, primaryTitle)
}

#' Every cached fetch's status/detail/fetched_at, one row per tconst,
#' across ALL statuses -- not just "ok" (that's read_all_cached_histograms()).
#' This is the join key for anything that wants to relate fetch outcome to
#' title metadata (e.g. "does the no_data rate vary by numVotes bucket" --
#' exactly the analysis that surfaced the vote-count-dependent empty-
#' histogram pattern, see DECISIONS.md). Deliberately NOT part of the
#' DuckDB warehouse (00_db.R) -- rehydrate_db() only ever materialises
#' "ok" histogram rows into the `histograms` table, since analysis
#' normally only wants real data, not fetch bookkeeping. Anything that
#' specifically wants fetch status (like eda.qmd) reads it straight from
#' the cache files via this function instead.
read_all_fetch_statuses <- function() {
  files <- list.files(cache_dir, pattern = "\\.rds$", full.names = TRUE)
  if (length(files) == 0) return(tibble(tconst = character(), status = character(), detail = character(), fetched_at = as.POSIXct(character())))
  map_dfr(files, function(f) {
    result <- tryCatch(readRDS(f), error = function(e) NULL)
    if (is.null(result)) {
      return(tibble(
        tconst = tools::file_path_sans_ext(basename(f)), status = "unreadable",
        detail = NA_character_, fetched_at = file.mtime(f)
      ))
    }
    tibble(
      tconst     = if (is.null(result$tconst))     tools::file_path_sans_ext(basename(f)) else result$tconst,
      status     = if (is.null(result$status))     "legacy_unmigrated"                     else result$status,
      detail     = if (is.null(result$detail))     NA_character_                            else result$detail,
      fetched_at = if (is.null(result$fetched_at)) file.mtime(f)                            else result$fetched_at
    )
  })
}

#' Quick tally of cache state across every attempted fetch, by status --
#' the kind of check that had to be done by hand (reading .rds files
#' outside R entirely) to find the bug this file's status field fixes.
#' Run this any time you want an honest read on "how much of the sample
#' actually has data, and how much of what's missing is retryable."
histogram_cache_status_summary <- function() {
  read_all_fetch_statuses() |> count(status, name = "n") |> arrange(desc(n))
}

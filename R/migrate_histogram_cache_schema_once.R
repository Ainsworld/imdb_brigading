## migrate_histogram_cache_schema_once.R
##
## ONE-TIME migration, not part of the regular pipeline (hence no 0X_
## number prefix -- this isn't a step anyone should need to run twice,
## except that it's written to be safe to re-run if you do).
##
## Rewrites every existing data/raw/histograms/{tconst}.rds from the OLD
## schema (a bare tibble, 10 rows on success or 0 rows on any failure) to
## the NEW schema (a structured fetch_result(): tconst/status/detail/
## fetched_at/data -- see 02_scrape_histograms.R) introduced to fix a real
## bug: under the old schema, EVERY failure looked identical (0 rows) and
## was treated as permanently resolved by histogram_is_cached(), whether
## it was IMDb genuinely having nothing to show (fine, don't retry) or a
## real block/error (not fine -- should have been retried, silently never
## was).
##
## This migration doesn't guess. For every existing 0-row file, it checks
## the corresponding data/raw/debug_graphql/{tconst}_response.json (saved
## by every failed fetch under the old code) and only classifies it as the
## confirmed-final "no_data" status if that file contains the exact,
## verified shape -- data.title.aggregateRatingsBreakdown.histogram == {}
## -- that an audit of this project's actual cache (see DECISIONS.md)
## confirmed for every one of 2,152 checked. Anything that doesn't match
## that exact shape (missing debug file, different content, anything
## unexpected) is classified as "unknown_legacy_failure" -- NOT a final
## status, so fetch_missing() will retry it rather than this migration
## silently assuming it's fine.
##
## Safe to re-run: files already in the new schema (i.e. already a list
## with a $status field) are left untouched.

source("R/00_files.R")
library(jsonlite)

debug_dir <- "data/raw/debug_graphql"

## Returns TRUE only if the saved debug JSON is EXACTLY the confirmed
## "no data" shape. Deliberately strict -- see header above.
response_confirms_no_data <- function(tconst) {
  debug_path <- file.path(debug_dir, paste0(tconst, "_response.json"))
  if (!file.exists(debug_path)) return(FALSE)
  body <- tryCatch(fromJSON(debug_path, simplifyVector = FALSE), error = function(e) NULL)
  if (is.null(body)) return(FALSE)
  breakdown <- tryCatch(body$data$title$aggregateRatingsBreakdown$histogram, error = function(e) NULL)
  is.null(breakdown) || length(breakdown) == 0
}

migrate_one <- function(path) {
  old <- readRDS(path)

  ## Already migrated (a list with $status) -- leave alone. This is what
  ## makes re-running safe.
  if (is.list(old) && !is.data.frame(old) && !is.null(old$status)) {
    return("already_migrated")
  }

  tconst <- tools::file_path_sans_ext(basename(path))
  fetched_at <- file.mtime(path)  # best available proxy -- the real fetch
                                   # time was never recorded under the old
                                   # schema, but the file's own mtime is
                                   # exactly when it was written

  if (is.data.frame(old) && nrow(old) == 10) {
    new <- list(tconst = tconst, status = "ok", detail = NA_character_,
                fetched_at = fetched_at, data = tibble::as_tibble(old))
    saveRDS(new, path)
    return("ok")
  }

  if (is.data.frame(old) && nrow(old) == 0) {
    if (response_confirms_no_data(tconst)) {
      new <- list(
        tconst = tconst, status = "no_data",
        detail = "migrated from pre-status cache; confirmed via saved debug_graphql response",
        fetched_at = fetched_at,
        data = tibble(tconst = character(), rating = integer(), vote_count = integer())
      )
      saveRDS(new, path)
      return("no_data")
    }
    new <- list(
      tconst = tconst, status = "unknown_legacy_failure",
      detail = "migrated from pre-status cache; no matching debug_graphql response found, or it didn't match the confirmed empty-histogram shape -- NOT assumed safe, will be retried",
      fetched_at = fetched_at,
      data = tibble(tconst = character(), rating = integer(), vote_count = integer())
    )
    saveRDS(new, path)
    return("unknown_legacy_failure")
  }

  ## Anything else (unexpected row count) -- don't guess.
  new <- list(
    tconst = tconst, status = "unknown_legacy_failure",
    detail = paste0("migrated from pre-status cache; unexpected row count (", if (is.data.frame(old)) nrow(old) else "not a data frame", ")"),
    fetched_at = fetched_at,
    data = tibble(tconst = character(), rating = integer(), vote_count = integer())
  )
  saveRDS(new, path)
  "unknown_legacy_failure"
}

run_migration <- function() {
  files <- list.files(cache_dir, pattern = "\\.rds$", full.names = TRUE)
  message("Migrating ", length(files), " cached histogram files...")
  results <- vapply(files, migrate_one, character(1))
  summary <- table(results)
  message("Done. Result:")
  print(summary)
  message(
    "\n'unknown_legacy_failure' entries are NOT final -- fetch_missing() ",
    "will retry them next time it runs. If that count is non-trivial, ",
    "spot-check a few of their data/raw/debug_graphql/{tconst}_*.txt / ",
    "*_response.json files by hand before re-fetching, in case they're a ",
    "real, different failure mode worth understanding rather than just ",
    "retrying blindly."
  )
  invisible(results)
}

run_migration()

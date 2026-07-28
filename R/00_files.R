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
##   - Title-sample CSVs, one per "wave" (bakeoff_sample_titles.csv,
##     wave2_sample_titles.csv, and whatever comes after), living in
##     data/processed/ and matching *sample_titles*.csv by NAMING
##     CONVENTION -- read_all_sample_titles() picks up anything matching
##     that pattern automatically. Adding a wave 3 script later is just
##     "write another CSV whose name matches the pattern" -- no
##     registration anywhere else needed, no code to edit.
##
##   - Per-title histogram caches, one file per attempted fetch:
##     data/raw/histograms/{tconst}.rds. A tconst with a 10-row cached
##     tibble was fetched successfully; a 0-row one was attempted and
##     failed (see fetch_histogram() error handling in 02) -- both are
##     legitimate cache states, only the former counts as "have a
##     histogram" anywhere downstream.

library(tidyverse)

samples_glob <- "data/processed/*sample_titles*.csv"
cache_dir    <- "data/raw/histograms"
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)

#' Every title-sample CSV currently on disk, read and row-bound, one row
#' per tconst (first file wins if the same tconst somehow appears in more
#' than one wave's CSV). This is the single definition of "every title
#' we've ever drawn, across every wave" at the file level -- 01b's
#' already-drawn exclusion check and rehydrate_db()'s `titles` table both
#' call this, so there is exactly one place that logic lives.
read_all_sample_titles <- function() {
  files <- Sys.glob(samples_glob)
  if (length(files) == 0) return(tibble())
  map_dfr(files, ~ read_csv(.x, show_col_types = FALSE)) |>
    distinct(tconst, .keep_all = TRUE)
}

histogram_cache_path <- function(tconst) file.path(cache_dir, paste0(tconst, ".rds"))

histogram_is_cached <- function(tconst) file.exists(histogram_cache_path(tconst))

#' Every cached histogram file on disk, read and row-bound. Failed-fetch
#' placeholders (0-row tibbles) contribute nothing here, which is correct.
read_all_cached_histograms <- function() {
  files <- list.files(cache_dir, pattern = "\\.rds$", full.names = TRUE)
  if (length(files) == 0) return(tibble())
  map_dfr(files, readRDS) |>
    filter(!is.na(rating))
}

#' Which known tconsts (from every sample CSV on disk) don't yet have a
#' cached histogram file. Purely file-vs-file -- this is what scraping
#' itself uses to decide what's left to fetch (fetch_missing() in
#' 02_scrape_histograms.R), with no database involved. (There's a
#' warehouse-side equivalent, db_titles_missing_histograms() in 00_db.R,
#' for analysis-side diagnostics -- that one's a convenience query against
#' whatever the warehouse was last rehydrated from, not something scraping
#' should depend on.)
titles_missing_histograms_from_files <- function() {
  all_titles <- read_all_sample_titles()
  if (nrow(all_titles) == 0) return(character())
  all_titles$tconst[!file.exists(histogram_cache_path(all_titles$tconst))]
}

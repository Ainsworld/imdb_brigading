## 00_db.R
##
## The WAREHOUSE: a DuckDB file (data/imdb_polarisation.duckdb) that exists
## purely to make the operational files (00_files.R) queryable for
## analysis -- joins, aggregates, dbplyr, all the things a flat directory
## of CSVs and .rds files is awkward for. It holds no information the files
## don't already have, and rehydrate_db() always rebuilds both tables from
## scratch from those files rather than being incrementally written to.
##
## Nothing in 01/01b/02 (title selection / scraping) touches this file at
## all -- only rehydrate_db() writes to it, and only 03 onward (analysis)
## reads from it via db_read_titles()/db_read_histograms(). That separation
## is deliberate, not incidental -- see DECISIONS.md for the reasoning
## (Mark's Schroders standard: operational store and data warehouse are
## two thoroughly distinct steps, not one system doing both jobs).
##
## Practical consequence: you can delete this .duckdb file at any point and
## get it back exactly by calling rehydrate_db() -- it is disposable derived
## state, never itself a source of truth.

library(DBI)
library(duckdb)
source("R/00_files.R")

db_path <- "data/imdb_polarisation.duckdb"

get_db_con <- function(path = db_path) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  dbConnect(duckdb::duckdb(), dbdir = path)
}

#' Run `f(con)` against a fresh connection and always disconnect afterward.
with_db <- function(f) {
  con <- get_db_con()
  on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
  f(con)
}

#' Rebuild the warehouse from scratch from whatever's currently on disk in
#' the operational layer (00_files.R) -- every *sample_titles*.csv, every
#' cached histogram .rds. Drops and recreates both tables every time rather
#' than upserting, so the warehouse always exactly reflects current files
#' with no possibility of stale or orphaned rows left over from an earlier
#' state. Cheap at this project's scale (thousands of rows); if that ever
#' stops being true, an incremental version could filter to files newer
#' than the database's own mtime, but that's not needed yet.
#'
#' Call this explicitly whenever you want analysis to see the latest
#' fetched data -- it's a deliberate, visible step, never triggered
#' automatically by scraping or by the analysis scripts themselves.
rehydrate_db <- function() {
  titles <- read_all_sample_titles()
  histograms <- read_all_cached_histograms()

  with_db(function(con) {
    dbExecute(con, "DROP TABLE IF EXISTS titles")
    dbExecute(con, "DROP TABLE IF EXISTS histograms")
    if (nrow(titles) > 0) dbWriteTable(con, "titles", titles)
    if (nrow(histograms) > 0) {
      dbWriteTable(con, "histograms", histograms |> select(tconst, rating, vote_count))
    }
  })

  message(
    "Rehydrated ", db_path, " from disk: ", nrow(titles), " titles known, ",
    n_distinct(histograms$tconst), " with a fetched histogram (",
    nrow(histograms), " rating rows total)."
  )
  invisible(list(titles = titles, histograms = histograms))
}

#' Read the `titles` table as it stood at the last rehydrate_db() call --
#' NOT a live view of the operational files (that's read_all_sample_titles()
#' in 00_files.R). Analysis scripts use this one.
db_read_titles <- function() {
  with_db(function(con) DBI::dbReadTable(con, "titles") |> tibble::as_tibble())
}

#' Read the `histograms` table as it stood at the last rehydrate_db() call.
db_read_histograms <- function() {
  with_db(function(con) DBI::dbReadTable(con, "histograms") |> tibble::as_tibble())
}

#' Analysis-side diagnostic: which titles in the (already-rehydrated)
#' warehouse don't have a full 10-row histogram. This is a read-only
#' convenience for reporting -- scraping does NOT use this to decide what
#' to fetch; it uses the file-based
#' titles_missing_histograms_from_files() in 00_files.R instead, so that
#' decision never depends on whether/when the warehouse was last rehydrated.
db_titles_missing_histograms <- function() {
  with_db(function(con) {
    DBI::dbGetQuery(con, "
      SELECT t.tconst
      FROM titles t
      LEFT JOIN (
        SELECT tconst, COUNT(*) AS n_ratings FROM histograms GROUP BY tconst
      ) h ON t.tconst = h.tconst
      WHERE COALESCE(h.n_ratings, 0) < 10
    ")$tconst
  })
}

# rehydrate_db()   # run this before any of 03/04/05/06/app.R

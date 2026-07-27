## 01_get_title_list.R
##
## Build the ~500-title sample for the functional-form bake-off using IMDb's
## OFFICIAL non-commercial bulk datasets (datasets.imdbws.com). This step
## needs no scraping at all -- title.basics + title.ratings give us tconst,
## titleType, startYear, averageRating and numVotes, which is everything
## needed to pick the sample. Only the per-score histogram (script 02)
## requires hitting the /ratings/ subpage.
##
## Sampling design: stratify by year bin, take the most-voted movies +
## tv episodes within each bin, so the bake-off isn't dominated by recent
## franchise titles (which vote-count alone would over-select).

library(tidyverse)
library(httr2)

# ---- config ------------------------------------------------------------

data_raw_dir   <- "data/raw"
data_proc_dir  <- "data/processed"
dir.create(data_raw_dir,  recursive = TRUE, showWarnings = FALSE)
dir.create(data_proc_dir, recursive = TRUE, showWarnings = FALSE)

basics_url  <- "https://datasets.imdbws.com/title.basics.tsv.gz"
ratings_url <- "https://datasets.imdbws.com/title.ratings.tsv.gz"

basics_path  <- file.path(data_raw_dir, "title.basics.tsv.gz")
ratings_path <- file.path(data_raw_dir, "title.ratings.tsv.gz")

target_n       <- 500   # total titles in the bake-off sample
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

# ---- filter + join --------------------------------------------------------

candidates <- basics |>
  filter(titleType %in% c("movie", "tvEpisode"), isAdult == "0") |>
  select(tconst, titleType, primaryTitle, startYear, genres) |>
  inner_join(ratings, by = "tconst") |>
  filter(numVotes >= min_votes, !is.na(startYear)) |>
  mutate(
    year_bin = if_else(
      startYear < year_floor,
      paste0("pre-", year_floor),
      as.character(year_floor + (startYear - year_floor) %/% year_bin_width * year_bin_width)
    )
  )

# ---- stratified selection --------------------------------------------------
# Equal quota per year bin (leftover from thin bins redistributed to the rest),
# then top-numVotes within each bin up to its quota.

#candidates |> view()

n_bins <- n_distinct(candidates$year_bin)
base_quota <- floor(target_n / n_bins)

bin_counts <- candidates |> count(year_bin, name = "available")

# first pass: give every bin min(available, base_quota)
first_pass <- bin_counts |>
  mutate(quota = pmin(available, base_quota))

leftover <- target_n - sum(first_pass$quota)

# second pass: hand out the leftover to bins that still have spare titles,
# largest-available-first, one at a time, until leftover is exhausted or
# every bin is tapped out
quotas <- first_pass |> select(year_bin, available, quota)
while (leftover > 0 && any(quotas$quota < quotas$available)) {
  quotas <- quotas |>
    arrange(desc(available - quota)) |>
    mutate(quota = if_else(row_number() == 1 & quota < available, quota + 1L, quota))
  leftover <- target_n - sum(quotas$quota)
}

## NOTE: slice_max()'s `n` argument is not data-masked in current dplyr --
## it's evaluated once, outside the per-group data context, so a per-group
## column like `quota` (via first(quota)) raises "object 'quota' not found"
## even though `quota` is a perfectly good column. Rank-then-filter with
## row_number(), which *is* fully data-masked per group, does the same job.
sample_titles <- candidates |>
  left_join(quotas |> select(year_bin, quota), by = "year_bin") |>
  group_by(year_bin) |>
  arrange(desc(numVotes), .by_group = TRUE) |>
  filter(row_number() <= quota) |>
  ungroup() |>
  select(tconst, titleType, primaryTitle, startYear, year_bin, genres, averageRating, numVotes) |>
  arrange(desc(numVotes))

message(
  "Selected ", nrow(sample_titles), " titles across ", n_bins, " year bins ",
  "(", sum(sample_titles$titleType == "movie"), " movies, ",
  sum(sample_titles$titleType == "tvEpisode"), " tv episodes)."
)

write_csv(sample_titles, file.path(data_proc_dir, "bakeoff_sample_titles.csv"))

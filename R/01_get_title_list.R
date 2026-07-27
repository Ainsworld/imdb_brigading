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

# ---- download (only if not already cached) ------------------------------

download_if_missing <- function(url, dest) {
  if (!file.exists(dest)) {
    message("Downloading ", url)
    download.file(url, dest, mode = "wb", quiet = TRUE)
  } else {
    message("Using cached file: ", dest)
  }
}

download_if_missing(basics_url, basics_path)
download_if_missing(ratings_url, ratings_path)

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

sample_titles <- candidates |>
  left_join(quotas |> select(year_bin, quota), by = "year_bin") |>
  group_by(year_bin) |>
  slice_max(order_by = numVotes, n = first(quota), with_ties = FALSE) |>
  ungroup() |>
  select(tconst, titleType, primaryTitle, startYear, year_bin, genres, averageRating, numVotes) |>
  arrange(desc(numVotes))

message(
  "Selected ", nrow(sample_titles), " titles across ", n_bins, " year bins ",
  "(", sum(sample_titles$titleType == "movie"), " movies, ",
  sum(sample_titles$titleType == "tvEpisode"), " tv episodes)."
)

write_csv(sample_titles, file.path(data_proc_dir, "bakeoff_sample_titles.csv"))

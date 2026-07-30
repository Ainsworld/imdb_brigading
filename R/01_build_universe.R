## 01_build_universe.R
##
## Builds the shared "universe" every sampling script draws from: the
## official non-commercial bulk datasets (datasets.imdbws.com), the
## known-brigaded reference list resolved to real tconsts, and the
## resulting `candidates` pool. This step needs no scraping at all --
## title.basics + title.ratings give us tconst, titleType, startYear,
## averageRating and numVotes, which is everything needed to pick a
## sample; title.episode additionally maps tvEpisode tconsts to their
## parent series + season/episode number, needed to resolve specific
## episodes in the known-brigaded reference list. Only the per-score
## histogram (script 02) requires hitting anything beyond these bulk files.
##
## Deliberately separate from any actual DRAW (01a's core/tv_topup, 01b's
## representative, 01c's curated): this file just builds the pool and the
## reference data every draw script needs, and does nothing else -- no
## draw_sample() call here, no *sample_titles*.csv written. That matters
## because 01a/01b/01c source this file to reuse `candidates`/`basics`/
## `ratings`/`episodes`/`known_brigaded`, and re-sourcing it (e.g. because
## you just sourced 01b, which sources this) must be a no-op with respect
## to the sample itself -- it would be a real bug if drawing a
## representative top-up quietly triggered a fresh, unwanted redraw of the
## core cohort too. That's exactly what happened in an earlier version of
## this file (when universe-building and the core draw lived in one
## script) -- split out here to make it structurally impossible to repeat.
##
## Known-brigaded titles (reference/known_brigaded_titles.csv, hand-curated
## and citation-checked -- see DECISIONS.md) are excluded from `candidates`
## below, so every statistically-drawn cohort (01a's core/tv_topup, 01b's
## representative) isn't seeded with titles already known to have a
## contaminated vote history. That does NOT mean they're never fetched at
## all -- 01c_sample_curated.R deliberately draws them into their own,
## separately-tagged cohort so their actual histograms can still be
## inspected and compared.
##
## This script only ever reads/writes plain files (the bulk dataset
## downloads, plus a known_brigaded_resolved.csv snapshot) -- no database
## dependency at all. The DuckDB warehouse (00_db.R) is rebuilt from the
## sample files (not this one) by rehydrate_db() as a separate, later step
## for analysis; see DECISIONS.md for why that split is deliberate.

library(tidyverse)
library(httr2)

source("R/00_sampling.R")  # also sources R/00_files.R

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

## Three kinds of entity this project scores -- made an explicit, single
## vocabulary rather than scattering slightly-different `titleType %in%
## c(...)` checks across `candidates`, the known-brigaded resolver, and
## each cohort's draw. That inconsistency is exactly how a real bug went
## unnoticed: the known-brigaded resolver's series-matching branch
## hardcoded `titleType == "tvSeries"`, but IMDb's own bulk data classifies
## She-Hulk: Attorney at Law (2022) as `titleType == "tvMiniSeries"` --
## a distinction with no bearing on how brigading/voting works, but enough
## to silently zero out that entire reference-list entry (0 tconsts
## resolved -- not the show, not one episode -- with only an easy-to-miss
## warning). Mark's framing, after that bug surfaced: there are three
## parallel things worth scoring, not two --
##
##   "movie"   -- titleType == "movie" (e.g. Snow White (2025))
##   "show"    -- titleType %in% c("tvSeries", "tvMiniSeries") -- the
##                show's OWN aggregate rating, exactly where a showrunner-
##                targeted brigading event typically lands (e.g. She-Hulk:
##                Attorney at Law, 2022 -- 210,694 votes on the SERIES'
##                own tconst tt10857160, averageRating 5.2, vs any single
##                episode's few tens of thousands)
##   "episode" -- titleType == "tvEpisode" (e.g. Breaking Bad's
##                "Ozymandias", or The Last of Us S1E3)
##
## A show's own tconst and its episodes' tconsts are BOTH real, separately
## rateable things on IMDb -- neither is a summary or roll-up of the
## other -- so both deserve to be first-class candidates, not just one.
show_title_types <- c("tvSeries", "tvMiniSeries")

classify_entity_kind <- function(titleType) {
  case_when(
    titleType == "movie" ~ "movie",
    titleType %in% show_title_types ~ "show",
    titleType == "tvEpisode" ~ "episode",
    TRUE ~ NA_character_
  )
}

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

# ---- known-brigaded reference list -----------------------------------------
# Hand-curated, citation-checked list (reference/known_brigaded_titles.csv --
# see DECISIONS.md for the verification pass and what was deliberately left
# out for weak/unconfirmed sourcing). Resolved to real tconsts here, against
# the bulk datasets, rather than hardcoding IDs that could easily be wrong --
# the only IDs trusted without re-resolving are the handful directly
# confirmed from a live source in DECISIONS.md (known_tconst pre-filled).
#
# Three kinds of row, matching the movie/show/episode entity_kind vocabulary
# above (the CSV's own `title_type` column uses these same three values --
# "movie" / "show" / "tvEpisode" -- deliberately NOT IMDb's raw titleType,
# so a curator never needs to know in advance whether a given show happens
# to be IMDb-classified as tvSeries or tvMiniSeries; see show_title_types):
#   - title_type == "movie" -> match basics directly on title + year
#   - title_type == "show"  -> match the show in basics (titleType %in%
#                                show_title_types), resolve to BOTH the
#                                show's own tconst (its own separate,
#                                real, votable rating -- see entity_kind
#                                comment above) AND every one of its
#                                episodes (so both are excluded from the
#                                "clean" statistical sample, and both get
#                                fetched by 01c)
#   - title_type == "tvEpisode" -> match the parent show, then look up the
#                                 specific season/episode via the episodes
#                                 table to get that one episode's tconst

## Only `confidence == "verified"` entries are actually excluded from
## `candidates`. A couple of rows in the reference CSV (the Dark Knight /
## Godfather "vote war") are marked `contested` because the real evidence
## found for them was small and equivocal (a ~0.3pp shift in one film's
## 1-star share -- see DECISIONS.md) -- not the kind of clear,
## well-documented contamination the verified entries have. They're kept
## in the reference file as a judgement call for whoever reviews this, not
## silently auto-excluded.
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
      " not at '", min_confidence, "' confidence (contested / vote_disparity / etc.) and NOT excluded ",
      "from `candidates`: ", paste(contested$entry_id, collapse = ", "),
      ". Review these by eye if you want them excluded too."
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
        ## Same title AND same year genuinely collide sometimes -- e.g. "The
        ## Little Mermaid" (2023) matches BOTH the real Halle Bailey Disney
        ## release (tt5971474, ~180k votes) and an unrelated 98-minute movie
        ## sharing the exact title and year (tt27834173, 248 votes). Title +
        ## year alone isn't always enough. A real brigading controversy
        ## necessarily involves a title with real audience volume behind it,
        ## so numVotes is a reasonable, non-arbitrary tie-breaker: take the
        ## highest-voted match, not all of them (which would silently sweep
        ## an irrelevant lookalike into the curated sample) and not none of
        ## them (which would silently drop the real title). Still warns
        ## loudly either way -- this picks a default, it doesn't hide the
        ## ambiguity.
        match <- match |>
          left_join(ratings |> select(tconst, numVotes), by = "tconst") |>
          mutate(numVotes = coalesce(numVotes, 0)) |>
          arrange(desc(numVotes))
        warning(
          entry_id, ": ", nrow(match), " matches for '", primary_title, "' (", year, ") -- ",
          "using highest-vote match (", match$tconst[1], ", ", match$numVotes[1], " votes) over: ",
          paste0(match$tconst[-1], " (", match$numVotes[-1], " votes)", collapse = ", "),
          ". Verify by eye; if this picked the wrong one, pre-fill known_tconst for this entry instead."
        )
        match <- match |> slice(1)
      }
      return(tibble(entry_id = entry_id, tconst = match$tconst, resolved_title = match$primaryTitle))
    }

    if (title_type %in% c("show", "tvEpisode")) {
      ## Match against BOTH tvSeries and tvMiniSeries (show_title_types) --
      ## not a hardcoded single titleType. This is the exact fix for the
      ## She-Hulk bug: it's real, IMDb-classified as tvMiniSeries, and a
      ## resolver that only accepted "tvSeries" silently matched nothing.
      series_match <- basics |>
        filter(titleType %in% show_title_types, primaryTitle == .env$series_title)
      if (nrow(series_match) == 0) {
        warning(entry_id, ": no show match for '", series_title, "' (checked titleType %in% c(",
                paste(show_title_types, collapse = ", "), ")) -- check spelling in the reference CSV.")
        return(tibble())
      }
      if (nrow(series_match) > 1) {
        warning(entry_id, ": ", nrow(series_match), " ambiguous show matches for '", series_title, "' -- using all of them, but verify by eye.")
      }

      if (title_type == "show") {
        ## Resolve to the show's OWN tconst(s) AND every one of its
        ## episodes -- not episodes only. The show's own rating is a
        ## real, separately-votable thing (see entity_kind comment above),
        ## and for a case like She-Hulk it's specifically where the
        ## documented contamination landed (210,694 votes on tt10857160
        ## itself, vs a few tens of thousands on any single episode) --
        ## resolving to episodes only would have excluded/curated
        ## everything EXCEPT the one tconst the actual news coverage is
        ## about.
        eps <- episodes |> filter(parentTconst %in% series_match$tconst)
        ep_titles <- basics |> filter(tconst %in% eps$tconst) |> select(tconst, primaryTitle)
        if (nrow(ep_titles) == 0) {
          warning(entry_id, ": show '", series_title, "' matched (", paste(series_match$tconst, collapse = ", "),
                   ") but has no episodes in title.episode -- resolving to the show's own tconst only.")
        }
        return(tibble(
          entry_id = entry_id,
          tconst = c(series_match$tconst, ep_titles$tconst),
          resolved_title = c(series_match$primaryTitle, paste0(series_title, " -- ", ep_titles$primaryTitle))
        ))
      } else {
        eps <- episodes |>
          filter(parentTconst %in% series_match$tconst, seasonNumber == .env$season, episodeNumber == .env$episode)
        if (nrow(eps) == 0) {
          warning(entry_id, ": no S", season, "E", episode, " found for show '", series_title, "' -- check season/episode numbers.")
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

# ---- the pool every statistically-drawn cohort samples from ----------------

## Includes all three entity kinds (movie / show / episode -- see
## classify_entity_kind() above), not just movie + tvEpisode. Shows'
## own aggregate tconsts were excluded here entirely until this was fixed
## alongside the known-brigaded resolver's matching bug -- see
## DECISIONS.md. A show's own rating routinely carries as much or more
## vote volume as many movies (She-Hulk: Attorney at Law's own tconst has
## 210,694 votes), so treating it as a first-class candidate rather than
## an afterthought matters for `representative` (01b) in particular.
candidates <- basics |>
  filter(titleType %in% c("movie", "tvEpisode", show_title_types), isAdult == "0") |>
  select(tconst, titleType, primaryTitle, startYear, genres) |>
  inner_join(ratings, by = "tconst") |>
  filter(numVotes >= min_votes, !is.na(startYear)) |>
  anti_join(known_brigaded, by = "tconst") |>
  mutate(
    entity_kind = classify_entity_kind(titleType),
    year_bin = if_else(
      startYear < year_floor,
      paste0("pre-", year_floor),
      as.character(year_floor + (startYear - year_floor) %/% year_bin_width * year_bin_width)
    )
  )

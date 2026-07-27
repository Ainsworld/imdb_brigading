## 02_scrape_histograms.R
##
## Pull the per-score (1-10) vote histogram for each title in the bake-off
## sample from IMDb's /title/{tconst}/ratings/ subpage. This is the one part
## of the pipeline that isn't covered by the official bulk datasets, so it's
## the one part exposed to IMDb's Conditions of Use scraping clause.
##
## Kept deliberately polite regardless of legal stance: sequential requests,
## randomised delay, a real browser UA, and on-disk caching so a re-run never
## re-fetches a title it already has. This is a personal / non-commercial
## research pass over ~500 titles, not a production crawler.
##
## IMPORTANT: IMDb renders this page with Next.js and embeds the histogram
## inside a <script id="__NEXT_DATA__"> JSON blob server-side. The exact JSON
## *path* to the histogram has moved before and will probably move again, so
## rather than hardcoding e.g. props$pageProps$aboveTheFoldData$..., this
## walks the parsed JSON recursively looking for a list shaped like
## {rating, voteCount} pairs. Smoke-test on 2-3 known titles (see bottom of
## file) before trusting it on all 500 -- if IMDb changed the page layout
## since this was written, the recursive search will return NULL and you'll
## know immediately rather than silently getting empty histograms.

library(tidyverse)
library(httr2)
library(rvest)
library(jsonlite)

cache_dir <- "data/raw/histograms"
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)

user_agent_string <- paste(
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
)

# ---- recursive histogram finder -------------------------------------------
# Looks for the first node in a parsed-JSON list tree that is itself a list
# of elements each containing both a `rating` and a `voteCount` field. This
# is robust to IMDb moving the field *around* in the tree, but will still
# break if they rename the fields themselves -- in which case this function
# returns NULL and find_histogram() below will error loudly rather than
# fitting models to garbage.

looks_like_histogram <- function(x) {
  is.list(x) && length(x) > 0 &&
    all(map_lgl(x, ~ is.list(.x) && all(c("rating", "voteCount") %in% names(.x))))
}

find_histogram <- function(node, depth = 0, max_depth = 25) {
  if (depth > max_depth || !is.list(node)) return(NULL)
  if (looks_like_histogram(node)) return(node)
  for (child in node) {
    found <- find_histogram(child, depth + 1, max_depth)
    if (!is.null(found)) return(found)
  }
  NULL
}

# ---- single-title fetch ---------------------------------------------------

or_none <- function(x) if (is.null(x) || length(x) == 0) "(none)" else x

fetch_histogram <- function(tconst, verbose_on_failure = TRUE) {
  url <- paste0("https://www.imdb.com/title/", tconst, "/ratings/")

  resp <- request(url) |>
    req_user_agent(user_agent_string) |>
    req_headers(
      `Accept-Language` = "en-US,en;q=0.9",
      `Accept` = "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8",
      `Accept-Encoding` = "gzip, deflate, br",
      `Sec-Fetch-Mode` = "navigate",
      `Sec-Fetch-Site` = "none",
      `Sec-Fetch-Dest` = "document",
      `Upgrade-Insecure-Requests` = "1"
    ) |>
    req_retry(max_tries = 3, backoff = function(n) 5) |>
    req_perform()

  ## An empty 2xx body (rather than a normal HTTP error) here is the
  ## signature of edge-level bot detection (Akamai/similar), not a header
  ## problem -- these systems commonly fingerprint the TLS handshake itself
  ## (JA3/JA4), which a UA string can't spoof, and respond with a
  ## seemingly-successful but empty page rather than an explicit 403. If
  ## that's what's happening, this diagnostic block will show a 200 status
  ## with content-length 0 or missing, and the fix is a genuine browser
  ## engine (e.g. `chromote`), not more httr2 headers. If it shows something
  ## else (redirect, 403, consent-wall HTML), the fix is different -- read
  ## what actually gets printed before assuming which.
  html <- tryCatch(
    resp_body_string(resp),
    error = function(e) {
      if (verbose_on_failure) {
        message("---- diagnostic for ", tconst, " ----")
        message("HTTP status: ", resp_status(resp))
        message("Content-Length: ", or_none(resp_header(resp, "content-length")))
        message("Content-Type: ", or_none(resp_header(resp, "content-type")))
        message("Content-Encoding: ", or_none(resp_header(resp, "content-encoding")))
        message("Full response headers:")
        print(resp_headers(resp))
        raw_len <- length(resp_body_raw(resp))
        message("Raw body length (bytes): ", raw_len)
      }
      stop("Empty or unreadable response body for ", tconst, ": ", conditionMessage(e))
    }
  )
  page <- read_html(html)

  script_node <- page |> html_element("script#__NEXT_DATA__")
  if (is.na(script_node)) {
    stop("No __NEXT_DATA__ script block found for ", tconst,
         " -- IMDb's page structure has likely changed.")
  }

  parsed <- fromJSON(html_text(script_node), simplifyVector = FALSE)
  hist_node <- find_histogram(parsed)

  if (is.null(hist_node)) {
    stop("Could not locate a {rating, voteCount} histogram in the page JSON ",
         "for ", tconst, " -- IMDb's data schema has likely changed. ",
         "Inspect the raw JSON manually before re-running at scale.")
  }

  map_dfr(hist_node, ~ tibble(rating = as.integer(.x$rating), vote_count = as.integer(.x$voteCount))) |>
    mutate(tconst = tconst, .before = 1)
}

# ---- polite batch fetch with caching --------------------------------------

fetch_histogram_cached <- function(tconst, min_delay = 2, max_delay = 4) {
  cache_path <- file.path(cache_dir, paste0(tconst, ".rds"))
  if (file.exists(cache_path)) return(readRDS(cache_path))

  message("Fetching ", tconst, " ...")
  Sys.sleep(runif(1, min_delay, max_delay))

  result <- tryCatch(
    fetch_histogram(tconst),
    error = function(e) {
      warning("Failed for ", tconst, ": ", conditionMessage(e))
      tibble(tconst = tconst, rating = integer(), vote_count = integer())
    }
  )

  saveRDS(result, cache_path)
  result
}

# ---- smoke test ------------------------------------------------------------
# Run this on a small, known set BEFORE looping over all 500. If these three
# don't come back with sensible histograms (roughly monotone-ish counts,
# summing to something in the right ballpark of numVotes), stop and fix the
# parser rather than firing 500 requests at IMDb.

## NOTE: double-check these tconsts resolve to the intended titles before
## relying on them -- they're written from memory, not looked up live, and
## this whole file hasn't been executed anywhere in building this pipeline
## (no R interpreter or IMDb network access in the environment used to write
## it). Swap in whichever 2-3 tconsts you trust once you're running this
## for real, and read the printed output before trusting it.
smoke_test_tconsts <- c(
  "tt0111161", # The Shawshank Redemption -- high vote, uncontroversial, unimodal
  "tt2488496", # Star Wars: The Force Awakens -- large fandom, mild polarity
  "tt1160419"  # Dune (2021)
)

run_smoke_test <- function() {
  results <- map(smoke_test_tconsts, fetch_histogram_cached)
  walk2(smoke_test_tconsts, results, function(tc, df) {
    message("---- ", tc, " ----")
    print(df |> arrange(rating))
  })
  invisible(results)
}

# Uncomment to smoke-test interactively:
# run_smoke_test()

# ---- full batch (only run once the smoke test looks right) ----------------

run_full_batch <- function(sample_csv = "data/processed/bakeoff_sample_titles.csv") {
  titles <- read_csv(sample_csv, show_col_types = FALSE)

  histograms <- map_dfr(titles$tconst, fetch_histogram_cached)

  write_csv(histograms, "data/processed/histograms_raw.csv")
  histograms
}

# Uncomment once ready:
# histograms <- run_full_batch()

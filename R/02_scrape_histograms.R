## 02_scrape_histograms.R
##
## Pull the per-score (1-10) vote histogram for each title in the bake-off
## sample from IMDb's /title/{tconst}/ratings/ subpage. This is the one part
## of the pipeline that isn't covered by the official bulk datasets, so it's
## the one part exposed to IMDb's Conditions of Use scraping clause.
##
## Kept deliberately polite regardless of legal stance: sequential requests,
## a real browser, and on-disk caching so a re-run never re-fetches a title
## it already has. This is a personal / non-commercial research pass over
## ~500 titles, not a production crawler.
##
## WHY THIS USES A REAL BROWSER (chromote), NOT httr2/curl
## --------------------------------------------------------------------------
## The first version of this file used httr2 for plain HTTP GETs. That hit
## two failures in sequence:
##   1. "Empty body" on every request -- fixed by adding fuller browser-shaped
##      headers (Accept/Accept-Encoding/Sec-Fetch-*).
##   2. "No __NEXT_DATA__ script block found" on every request AFTER that fix
##      -- but Mark then pasted the real page source from his own browser,
##      which clearly contains a valid <script id="__NEXT_DATA__"> with the
##      real histogram data in it. So the tag genuinely exists; httr2 just
##      wasn't getting it.
##
## Root cause, confirmed from the request headers Mark's own browser sent to
## the same URL: an `aws-waf-token` cookie, an `x-amzn-waf-frontier-ja4`
## header (a TLS fingerprint), and `x-amzn-waf-frontier-bot-control`. This is
## AWS WAF Bot Control gating the page behind a JS proof-of-work challenge --
## a real browser executes the challenge script, earns a token, and *then*
## gets served the real page. A plain HTTP client never executes that JS, so
## it never earns the token and gets served a shell/interstitial instead --
## consistent with both failures above (empty body, then a body that parses
## as HTML but doesn't contain the real script content).
##
## The histogram JSON *schema* has NOT changed -- what Mark pasted still
## matches the {rating, voteCount} shape find_histogram() below looks for.
## Only the fetch mechanism needed to change.
##
## Fix: drive an actual headless Chrome via the `chromote` package so the
## challenge JS actually runs, then read __NEXT_DATA__ back out of the live
## DOM rather than a raw HTTP response body.
##
## STATUS (as of the chromote smoke test Mark actually ran): PAUSED, not
## working yet. Two of three smoke-test requests hung waiting for the page
## to finish loading at all; the third came back with a bare, unbranded
## `403 Forbidden` (no IMDb chrome, no challenge script -- a flat edge-level
## deny). That escalating pattern -- silent hang, silent hang, then a clean
## block -- looks like either (a) short-term IP/session-level rate limiting
## triggered by several automated page-loads in quick succession today
## (across both the earlier httr2 attempts and this chromote run), or (b)
## AWS WAF fingerprinting the headless-Chrome/CDP automation itself and
## denying it outright rather than issuing a solvable challenge. Can't tell
## which from one run. (a) is self-resolving with time + much slower pacing;
## (b) would need spoofing navigator.webdriver / CDP tells before pushing
## further, which is a real step up in effort and a step further into
## actively defeating deliberate anti-automation controls rather than just
## "needs a browser" -- see DECISIONS.md for why that distinction matters
## enough to pause and ask before doing it.
##
## Before retrying: wait several hours (not minutes) to let any short-term
## IP block clear, then test with ONE title at a time (not run_smoke_test()'s
## three-in-a-row), with the now much longer default delay below. If the
## bare 403 recurs even after a long pause and a single slow request, that's
## stronger evidence for (b) and worth a fresh conversation before writing
## any evasion code.
##
## Meanwhile: `ggplot2movies` (CRAN) has a `movies` dataset with r1-r10
## columns -- the actual per-decile vote-share histogram shape, no scraping
## needed -- for ~58,800 titles. Caveats: movies only (no TV episodes), a
## frozen ~2009-2010 snapshot (had.co.nz), and the r1-r10 encoding is
## ambiguous enough in its own documentation ("multiplying by ten gives
## percentile to nearest 10%") that it's worth checking `rowSums(r1:r10)`
## against `votes` yourself before trusting it as exact vote counts. Useful
## as an immediate pilot data source for the M0-M3 bake-off while the live
## scraper is paused -- not yet wired into this pipeline (different schema,
## no tconst to join on).

library(tidyverse)
library(chromote)
library(jsonlite)

cache_dir <- "data/raw/histograms"
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)
debug_dir <- "data/raw/debug_html"
dir.create(debug_dir, recursive = TRUE, showWarnings = FALSE)

# ---- recursive histogram finder -------------------------------------------
# Looks for the first node in a parsed-JSON list tree that is itself a list
# of elements each containing both a `rating` and a `voteCount` field. This
# is robust to IMDb moving the field *around* in the tree (it currently
# appears at two different nesting depths -- see comment above), but will
# still break if they rename the fields themselves -- in which case this
# function returns NULL and find_histogram() below will error loudly rather
# than fitting models to garbage.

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

# ---- single-title fetch, via headless Chrome -------------------------------

or_none <- function(x) if (is.null(x) || length(x) == 0) "(none)" else x

## A single persistent Chromote session, reused across all fetches --
## spinning up a fresh Chrome process per title would be far slower and
## isn't necessary; navigating the same session to a new URL is the normal
## chromote idiom.
.chromote_session <- NULL

get_chromote_session <- function() {
  if (is.null(.chromote_session) || !.chromote_session$is_active()) {
    .chromote_session <<- ChromoteSession$new()
  }
  .chromote_session
}

#' Fetch and parse the ratings histogram for one title using a real
#' (headless) Chrome session, so any AWS WAF JS challenge on the page
#' actually gets executed before we read the DOM.
#'
#' @param tconst              IMDb title id, e.g. "tt0111161"
#' @param wait_secs           seconds to wait after the load event fires,
#'                            to give any bot-check JS time to finish and
#'                            (if applicable) re-render the real content.
#'                            4s is a starting guess, not a verified value --
#'                            increase it if the smoke test comes back empty.
#' @param verbose_on_failure  print diagnostics if __NEXT_DATA__ / the
#'                            histogram can't be found
fetch_histogram <- function(tconst, wait_secs = 4, verbose_on_failure = TRUE) {
  url <- paste0("https://www.imdb.com/title/", tconst, "/ratings/")
  b <- get_chromote_session()

  b$Page$navigate(url)
  b$Page$loadEventFired()
  Sys.sleep(wait_secs)

  ## Pull __NEXT_DATA__'s raw JSON text straight out of the live, fully
  ## rendered DOM (i.e. after any client-side challenge/hydration), rather
  ## than out of the initial HTTP response body.
  next_data_text <- b$Runtime$evaluate(
    "(() => { const el = document.querySelector('script#__NEXT_DATA__'); return el ? el.textContent : null; })()"
  )$result$value

  if (is.null(next_data_text)) {
    if (verbose_on_failure) {
      page_html <- b$Runtime$evaluate("document.documentElement.outerHTML")$result$value
      page_title <- b$Runtime$evaluate("document.title")$result$value
      writeLines(or_none(page_html), file.path(debug_dir, paste0(tconst, ".html")), useBytes = TRUE)
      message("---- diagnostic for ", tconst, " ----")
      message("Rendered page <title>: ", or_none(page_title))
      message("Full rendered HTML saved to ", file.path(debug_dir, paste0(tconst, ".html")),
              " for manual inspection.")
      message("If this still looks like a challenge/interstitial page rather than ",
              "the real ratings page, try increasing wait_secs, or check whether ",
              "headless Chrome itself is being detected (see notes above run_smoke_test()).")
    }
    stop("No __NEXT_DATA__ script found in the rendered page for ", tconst,
         " -- either still blocked, or the page structure has changed again.")
  }

  parsed <- fromJSON(next_data_text, simplifyVector = FALSE)
  hist_node <- find_histogram(parsed)

  if (is.null(hist_node)) {
    debug_path <- file.path(debug_dir, paste0(tconst, "_next_data.json"))
    writeLines(next_data_text, debug_path, useBytes = TRUE)
    stop("Found __NEXT_DATA__ but could not locate a {rating, voteCount} ",
         "histogram inside it for ", tconst, " -- IMDb's JSON schema has ",
         "likely changed again. Raw JSON saved to ", debug_path, " for inspection.")
  }

  map_dfr(hist_node, ~ tibble(rating = as.integer(.x$rating), vote_count = as.integer(.x$voteCount))) |>
    mutate(tconst = tconst, .before = 1)
}

# ---- polite batch fetch with caching --------------------------------------

## Delay bumped up substantially after today's escalating block (see status
## note at top of file) -- 1-2s was fine for the empty-body/headers issue,
## but is far too fast now that a 403 has actually been observed. Increase
## further if the bare 403 recurs even after a long pause.
fetch_histogram_cached <- function(tconst, min_delay = 20, max_delay = 40) {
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
# parser/wait-time rather than firing 500 requests at IMDb.
#
# Troubleshooting if the smoke test still fails:
#   - Increase wait_secs (fetch_histogram_cached doesn't expose it directly;
#     call fetch_histogram(tconst, wait_secs = 8) by hand to test).
#   - Check data/raw/debug_html/{tconst}.html -- if it's an interstitial /
#     "checking your browser" page rather than the real ratings page, Chrome
#     itself is being detected as headless. Try a non-headless session
#     instead, e.g. `chromote::default_chromote_object(Chromote$new(headless = FALSE))`
#     before calling get_chromote_session() -- a visible browser window is
#     fine for a personal script running on your own machine.
#   - Confirm Chrome/Chromium is actually installed and discoverable:
#     `chromote::find_chrome()`. Edge may not be picked up automatically --
#     if it isn't, install Chrome/Chromium.

## NOTE: double-check these tconsts resolve to the intended titles before
## relying on them -- they're written from memory, not looked up live.
## Swap in whichever 2-3 tconsts you trust once you're running this for
## real, and read the printed output before trusting it.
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

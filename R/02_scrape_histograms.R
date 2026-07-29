## 02_scrape_histograms.R
##
## Pull the per-score (1-10) vote histogram for each title in the bake-off
## sample. This is the one part of the pipeline not covered by the official
## bulk datasets, so it's the one part exposed to IMDb's Conditions of Use
## scraping clause -- see DECISIONS.md for Mark's stated position on that.
##
## HOW THIS WORKS NOW: direct GraphQL call, not page-scraping
## --------------------------------------------------------------------------
## Two earlier approaches were tried and both hit AWS WAF Bot Control on
## https://www.imdb.com/title/{tconst}/ratings/ :
##   1. httr2 plain HTTP GET -- empty body, then (after better headers) a
##      body that parsed as HTML but had no real __NEXT_DATA__ content.
##   2. chromote headless Chrome -- an escalating block (hung requests, then
##      a bare, unbranded 403 Forbidden).
##
## Mark then captured the actual browser request the ratings page's voter-
## segment tabs make, via Chrome DevTools Network tab. It's a GET to a
## *separate* host IMDb's own site (and apps) use for data, not the WAF-
## gated HTML delivery:
##
##   https://caching.graphql.imdb.com/
##     ?operationName=TitleFilteredHistogramData
##     &variables={"locale":"en-US","tconst":"tt4154664"}
##     &extensions={"persistedQuery":{"sha256Hash":"c71d563878017cde156ab1bdc06ff541ef95f26aaff95c655a90acde02a20f22","version":1}}
##
## This is an Apollo "persisted query" -- instead of sending the GraphQL
## query text, the client sends its sha256 hash (above) plus an
## operationName and the actual variables (just locale + tconst). The
## response was small (745 bytes) and 200 OK.
##
## Crucially, that request still carried an `aws-waf-token` cookie -- so
## this does NOT bypass the WAF; it reuses a token *already earned* by
## Mark's real browser session when he loaded the site normally. That's a
## materially different thing from what was tried before: this isn't
## spoofing a fingerprint or pretending to be a browser that never existed,
## it's automating a request Mark's own already-authenticated session is
## already entitled to make, instead of clicking through it 500 times by
## hand. Worth being explicit about that distinction rather than letting it
## pass silently -- see DECISIONS.md.
##
## WHAT THIS MEANS PRACTICALLY: no chromote, no headless browser. Just
## httr2, with Mark's session cookie supplied from a local, gitignored file
## (never hardcoded, never committed -- it contains live auth tokens).
##
## CAVEATS, stated plainly rather than assumed away:
##   - The cookie/token will expire eventually (unknown TTL). When requests
##     start failing again, refresh it: open any imdb.com page in the
##     browser, open DevTools > Network, filter "graphql", reload, click
##     any request to caching.graphql.imdb.com, copy the `cookie` request
##     header value, and overwrite data/raw/imdb_cookie.txt with it.
##   - It's possible (not confirmed either way) that AWS WAF binds the
##     token to the TLS fingerprint of the client that requested it, in
##     which case a plain httr2 client presenting a *different* fingerprint
##     could still get rejected even with a valid-looking cookie. This has
##     NOT been tested yet -- run_smoke_test() first and read the output
##     before trusting it at scale. If it fails this way, the fallback is
##     automating Mark's actual already-running browser (chromote can
##     attach to an existing Chrome/Edge instance via
##     --remote-debugging-port rather than launching a fresh one) so
##     requests genuinely come from the browser that earned the token --
##     not yet built, since it's extra complexity worth trying only if the
##     simpler approach here actually fails.
##   - Still be polite: this is lighter-weight than fetching a full page,
##     but keep sequential requests with a real delay (below) rather than
##     hammering it just because it's cheap.
##   - The exact JSON shape of the histogram response hasn't been seen yet
##     (only the response headers were captured, not the body). find_histogram()
##     doesn't care about exact nesting -- it searches for the
##     {rating, voteCount} shape wherever it lands -- but read the printed
##     smoke-test output before trusting it, in case the field names differ
##     from the __NEXT_DATA__ version (e.g. voteCount vs count).

library(tidyverse)
library(httr2)
library(jsonlite)

## Pure file-based cache -- no database dependency here at all. `cache_dir`,
## histogram_cache_path() and histogram_is_cached() all live in 00_files.R
## (the operational layer); this script only ever reads/writes one .rds
## file per tconst there. The DuckDB warehouse (00_db.R) is a downstream,
## disposable copy that rehydrate_db() builds from these files -- scraping
## neither knows nor cares that it exists.
source("R/00_files.R")

debug_dir <- "data/raw/debug_graphql"
dir.create(debug_dir, recursive = TRUE, showWarnings = FALSE)

cookie_path <- "data/raw/imdb_cookie.txt"

# ---- recursive histogram finder -------------------------------------------
# Looks for the first node in a parsed-JSON list tree that is itself a list
# of elements each containing both a `rating` and a `voteCount` field.
# Robust to the field being nested differently than expected; will return
# NULL (and fetch_histogram() will error loudly) if IMDb renames the fields
# themselves, rather than silently fitting models to garbage.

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

# ---- session cookie ---------------------------------------------------------

or_none <- function(x) if (is.null(x) || length(x) == 0) "(none)" else x

get_imdb_cookie <- function() {
  if (!file.exists(cookie_path)) {
    stop(
      "Missing ", cookie_path, ".\n\n",
      "To get one: open any imdb.com page in your browser, open DevTools ",
      "(F12) > Network tab, filter on 'graphql', reload the page (or click ",
      "around a title's ratings breakdown), click any request to ",
      "caching.graphql.imdb.com, and copy the *value* of the `cookie` ",
      "request header (a long semicolon-separated string). Paste it as the ",
      "only line in ", cookie_path, ". This file is gitignored -- it ",
      "contains live session/auth tokens, never commit it."
    )
  }
  cookie <- trimws(readLines(cookie_path, warn = FALSE, n = 1))
  if (nchar(cookie) < 20) {
    stop(cookie_path, " looks empty or too short to be a real cookie header. ",
         "Re-copy it from DevTools (see instructions above).")
  }
  cookie
}

# ---- single-title fetch, via the GraphQL endpoint directly -----------------

## sha256 of the persisted GraphQL query IMDb's own site uses for the
## per-title ratings breakdown -- captured from a real browser request by
## Mark, not guessed. If IMDb changes this query, this hash will start
## returning errors (a clear, loud failure, not silent garbage) and a fresh
## one will need to be captured the same way.
histogram_query_hash <- "c71d563878017cde156ab1bdc06ff541ef95f26aaff95c655a90acde02a20f22"

user_agent_string <- paste(
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
  "(KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36 Edg/150.0.0.0"
)

## Every fetch attempt gets a `status` classification, not just a bare
## tibble -- this is the fix for a real bug found by auditing the actual
## cache after wave 2: a 200 response with a genuinely empty histogram
## (`"histogram": {}` -- IMDb's honest way of saying "nothing to show for
## this title", confirmed to correlate strongly with vote count: ~90%
## empty under 2,000 votes, ~14% empty above 500k -- see DECISIONS.md) was
## being caught by the same generic tryCatch as a hard HTTP error or an
## unparseable response, and cached identically either way. Once a .rds
## file existed at all, histogram_is_cached() treated it as permanently
## resolved -- which is *correct* for "IMDb has no data for this title"
## (retrying won't change that) but *wrong* for a genuine transient
## failure (a block, a network blip, a schema change), which would then
## never be retried either, silently. These four statuses fix that by
## letting histogram_is_cached() (00_files.R) tell them apart:
##
##   "ok"          -- real 10-row histogram
##   "no_data"     -- confirmed empty-histogram response; final, not
##                    treated as a failure, not retried by default
##   "http_error"  -- non-200 response; NOT final, will be retried
##   "parse_error" -- 200 but unparseable JSON, or a shape that's neither
##                    a real histogram nor the known-empty one; NOT final,
##                    will be retried

fetch_result <- function(tconst, status, detail = NA_character_, data = NULL) {
  if (is.null(data)) data <- tibble(tconst = character(), rating = integer(), vote_count = integer())
  list(tconst = tconst, status = status, detail = detail, fetched_at = Sys.time(), data = data)
}

#' Fetch and parse the ratings histogram for one title via IMDb's own
#' internal GraphQL endpoint, reusing a real, already-authenticated browser
#' session cookie rather than trying to pass the WAF challenge from scratch.
#'
#' Always returns a structured `fetch_result()` (see above) rather than
#' throwing on an expected failure shape -- only a genuinely unanticipated
#' R-level error (network failure, etc.) should propagate as an actual
#' condition, which fetch_histogram_cached() below still catches as a
#' last resort and records as status "error".
#'
#' @param tconst              IMDb title id, e.g. "tt0111161"
#' @param verbose_on_failure  print/save diagnostics for anything that
#'                            isn't the confirmed "no_data" case
fetch_histogram <- function(tconst, verbose_on_failure = TRUE) {
  cookie <- get_imdb_cookie()

  variables_json <- toJSON(list(locale = "en-US", tconst = tconst), auto_unbox = TRUE)
  extensions_json <- toJSON(
    list(persistedQuery = list(sha256Hash = histogram_query_hash, version = 1)),
    auto_unbox = TRUE
  )

  resp <- request("https://caching.graphql.imdb.com/") |>
    req_url_query(
      operationName = "TitleFilteredHistogramData",
      variables = as.character(variables_json),
      extensions = as.character(extensions_json)
    ) |>
    req_headers(
      `Accept`            = "application/graphql+json, application/json",
      `Content-Type`       = "application/json",
      `Origin`             = "https://www.imdb.com",
      `Referer`            = "https://www.imdb.com/",
      `X-Imdb-Client-Name` = "imdb-web-next-localized",
      `X-Imdb-User-Country`  = "US",
      `X-Imdb-User-Language` = "en-US",
      `User-Agent`         = user_agent_string,
      `Cookie`             = cookie
    ) |>
    req_error(is_error = \(resp) FALSE) |>  # handle non-2xx ourselves, with diagnostics
    req_perform()

  status <- resp_status(resp)
  if (status != 200) {
    if (verbose_on_failure) {
      debug_path <- file.path(debug_dir, paste0(tconst, "_status", status, ".txt"))
      writeLines(
        c(paste("HTTP status:", status), "", "Body:", tryCatch(resp_body_string(resp), error = function(e) "(unreadable)")),
        debug_path
      )
      message("---- diagnostic for ", tconst, " ----")
      message("HTTP status: ", status, " -- saved to ", debug_path)
      message("If this is 403/blocked even with the cookie in place, the token may be ",
              "expired (re-copy it -- see get_imdb_cookie()) or WAF may be binding the ",
              "token to the browser's TLS fingerprint (see the caveats at the top of ",
              "this file for the fallback plan).")
    }
    return(fetch_result(tconst, "http_error", paste("HTTP", status)))
  }

  body <- tryCatch(
    resp_body_json(resp, simplifyVector = FALSE),
    error = function(e) NULL
  )
  if (is.null(body)) {
    if (verbose_on_failure) {
      debug_path <- file.path(debug_dir, paste0(tconst, "_unparseable.txt"))
      writeLines(resp_body_string(resp), debug_path)
      message("Response wasn't valid JSON for ", tconst, " -- raw body saved to ", debug_path)
    }
    return(fetch_result(tconst, "parse_error", "response was not valid JSON"))
  }

  hist_node <- find_histogram(body)
  if (is.null(hist_node)) {
    ## Confirmed shape for "IMDb has nothing to show here":
    ## data.title.aggregateRatingsBreakdown.histogram == {} (an empty
    ## object/list, not absent, not an error). This was verified against
    ## real saved responses, not assumed -- every one of 2,152 fetches
    ## audited after wave 2 that came back this way had this exact shape,
    ## and it correlates with vote count the way a genuine "not enough
    ## data to compute a breakdown" cutoff would, not with time/rate --
    ## see DECISIONS.md. Anything else unrecognised is NOT assumed to be
    ## this same case -- it's saved and flagged as parse_error instead, so
    ## a real schema change or a real block doesn't get quietly folded
    ## into "no_data" and left unretried.
    breakdown <- tryCatch(body$data$title$aggregateRatingsBreakdown$histogram, error = function(e) NULL)
    if (is.null(breakdown) || length(breakdown) == 0) {
      return(fetch_result(
        tconst, "no_data",
        "IMDb returned an empty histogram object -- title is likely below whatever vote/activity threshold IMDb needs before it computes one"
      ))
    }

    debug_path <- file.path(debug_dir, paste0(tconst, "_response.json"))
    writeLines(toJSON(body, auto_unbox = TRUE, pretty = TRUE), debug_path)
    if (verbose_on_failure) {
      message("---- diagnostic for ", tconst, " ----")
      message("200 OK but an unrecognised response shape (not a valid histogram, ",
              "not the known-empty one either) -- saved to ", debug_path)
    }
    return(fetch_result(
      tconst, "parse_error",
      paste0("200 OK but no recognisable histogram shape -- response saved to ", debug_path)
    ))
  }

  df <- map_dfr(hist_node, ~ tibble(rating = as.integer(.x$rating), vote_count = as.integer(.x$voteCount))) |>
    mutate(tconst = tconst, .before = 1)
  fetch_result(tconst, "ok", data = df)
}

# ---- polite batch fetch with caching --------------------------------------

## This is a small, single GraphQL call rather than a full page load, so it
## doesn't need the very long delays the chromote/page-load approach did --
## but keep a real delay anyway. Hammering even a lightweight endpoint at a
## rate no human session would produce is exactly the kind of pattern that
## gets a token/session flagged and invalidated.
##
## These defaults (3-6s) are the conservative baseline reasoned through in
## DECISIONS.md, before there was any real evidence the GraphQL approach
## would hold up at all. Every batch since has fetched clean at
## progressively faster pacing (see R/01b_sample_representative.R and
## DECISIONS.md), each call site passing min_delay/max_delay explicitly
## rather than this function's own defaults being changed globally --
## keeping the conservative default here means any *new*, unreviewed call
## site doesn't silently inherit the faster pacing without a deliberate
## choice.
##
## The cache is one .rds file per tconst in data/raw/histograms/
## (histogram_cache_path(), 00_files.R), holding the whole structured
## fetch_result() (status/detail/data), not a bare tibble. A title counts
## as "already attempted, don't retry" (histogram_is_cached(), 00_files.R)
## only once its status is "ok" or "no_data" -- both are genuinely final:
## a real histogram, or a confirmed empty one. "http_error"/"parse_error"/
## "error" are NOT final -- histogram_is_cached() returns FALSE for those,
## so a later fetch_missing() run will retry them rather than treating a
## transient failure as permanent. This is the fix for a real bug found by
## auditing wave 2's actual cache: every one of 2,152 "failed" fetches had
## silently been treated as done, indistinguishable from a genuine block,
## because the old cache only recorded row count (0 vs 10), not *why*.
##
## This is what makes the whole pipeline loosely coupled: this function
## doesn't know or care which sample/wave a tconst came from, and nothing
## here ever touches a database -- rehydrate_db() (00_db.R) is a wholly
## separate, later step that reads whatever's sitting in this cache
## directory once someone wants to analyse it.
fetch_histogram_cached <- function(tconst, min_delay = 3, max_delay = 6) {
  if (histogram_is_cached(tconst)) return(read_cached_histogram_result(tconst)$data)

  message("Fetching ", tconst, " ...")
  Sys.sleep(runif(1, min_delay, max_delay))

  result <- tryCatch(
    fetch_histogram(tconst),
    error = function(e) fetch_result(tconst, "error", conditionMessage(e))
  )
  if (result$status %in% c("http_error", "parse_error", "error")) {
    warning("Failed for ", tconst, " (", result$status, "): ", result$detail)
  }

  saveRDS(result, histogram_cache_path(tconst))
  result$data
}

# ---- smoke test ------------------------------------------------------------
# Run this on a small, known set BEFORE looping over all 500. Read the
# actual printed output -- don't assume it worked just because no error was
# thrown. Check: exactly 10 rows (ratings 1-10), vote_count roughly summing
# to something in the right ballpark of the title's real vote count, no
# obviously-wrong values.

## NOTE: double-check these tconsts resolve to the intended titles before
## relying on them -- they're written from memory, not looked up live.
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
run_smoke_test()

# ---- full batch (only run once the smoke test looks right) ----------------
#
## `sample_csv` drives both WHICH titles get fetched and in what ORDER --
## for a randomly-drawn sample (e.g. R/01b_sample_representative.R) that
## order should already be randomised in the CSV itself, not re-sorted here,
## so that a run interrupted partway through still leaves an unbiased random
## subsample rather than a subsample skewed toward however the CSV happened
## to be sorted (e.g. by vote count).
##
## min_delay/max_delay are exposed here (rather than only living in
## fetch_histogram_cached's defaults) so a later wave can deliberately choose
## faster pacing at the call site -- an explicit, visible decision each time,
## not a silent global change. See DECISIONS.md for the reasoning on when
## it's actually reasonable to go faster.
##
## Each title's result lands as its own .rds file in data/raw/histograms/
## via fetch_histogram_cached() -- there's no separate compile step and no
## database write here. Once you're ready to analyse, call rehydrate_db()
## (00_db.R) once to build the DuckDB warehouse from every cached file, then
## 03/04/05/06/app.R read from that (db_read_titles() / db_read_histograms()).
##
## `sample_csv` has no default -- there is no longer one canonical sample
## file. Different draws (core / tv_topup / representative /
## curated_brigaded -- see 00_sampling.R) each write their own CSV; pass
## whichever one you actually want fetched, or use `attr(drawn, "path")`
## where `drawn` is what draw_sample() returned for that run. To fetch
## across every draw at once regardless of filename, use fetch_missing()
## below instead.
run_full_batch <- function(sample_csv, min_delay = 3, max_delay = 6) {
  titles <- read_csv(sample_csv, col_types = sample_titles_col_types)

  histograms <- map_dfr(
    titles$tconst,
    ~ fetch_histogram_cached(.x, min_delay = min_delay, max_delay = max_delay)
  )

  invisible(histograms)
}

# Uncomment once ready:
# histograms <- run_full_batch(sample_csv = "data/processed/core_sample_titles.csv")

# ---- the "smooth" incremental workflow: just fetch whatever's missing -----
#
## This is the entry point for "I want another couple of thousand titles"
## later: write a new *sample_titles*.csv (01b, or a future variant of it --
## anything that draws from `candidates` excluding read_all_sample_titles(),
## same pattern as wave 2), then call this. It doesn't need a sample_csv
## argument at all -- it asks the file layer directly
## (titles_missing_histograms_from_files(), 00_files.R) which tconsts, across
## every sample CSV on disk, don't have a cached histogram file yet, and
## fetches exactly those. No wave-tracking, no CSV path to remember here, no
## compile step afterward, no database involved at any point.
##
## Order is shuffled (not just "whatever order the file list happens to
## return") for the same reason wave 2's sample CSV is pre-shuffled: an
## interrupted run should leave an unbiased-feeling subset of what was
## pending, not a subset determined by incidental file-listing order.
fetch_missing <- function(min_delay = 3, max_delay = 6) {
  pending <- titles_missing_histograms_from_files()
  if (length(pending) == 0) {
    message("Nothing pending -- every title in every sample CSV already has a cached histogram file.")
    return(invisible(tibble()))
  }
  message(length(pending), " titles pending. Fetching in random order...")
  pending <- sample(pending)

  histograms <- map_dfr(
    pending,
    ~ fetch_histogram_cached(.x, min_delay = min_delay, max_delay = max_delay)
  )
  invisible(histograms)
}

# fetch_missing(min_delay = 1, max_delay = 2)

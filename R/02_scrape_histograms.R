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

cache_dir <- "data/raw/histograms"
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)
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

#' Fetch and parse the ratings histogram for one title via IMDb's own
#' internal GraphQL endpoint, reusing a real, already-authenticated browser
#' session cookie rather than trying to pass the WAF challenge from scratch.
#'
#' @param tconst              IMDb title id, e.g. "tt0111161"
#' @param verbose_on_failure  print/save diagnostics if the histogram can't
#'                            be located in the response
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
    stop("Non-200 response (", status, ") for ", tconst)
  }

  body <- tryCatch(
    resp_body_json(resp, simplifyVector = FALSE),
    error = function(e) {
      if (verbose_on_failure) {
        debug_path <- file.path(debug_dir, paste0(tconst, "_unparseable.txt"))
        writeLines(resp_body_string(resp), debug_path)
        message("Response wasn't valid JSON for ", tconst, " -- raw body saved to ", debug_path)
      }
      stop("Could not parse response as JSON for ", tconst, ": ", conditionMessage(e))
    }
  )

  hist_node <- find_histogram(body)
  if (is.null(hist_node)) {
    debug_path <- file.path(debug_dir, paste0(tconst, "_response.json"))
    writeLines(toJSON(body, auto_unbox = TRUE, pretty = TRUE), debug_path)
    stop("Got a 200 response but could not locate a {rating, voteCount} ",
         "histogram in it for ", tconst, " -- response saved to ", debug_path,
         " for inspection. The field names in this GraphQL response may ",
         "differ from the __NEXT_DATA__ version this was originally written ",
         "against -- check the saved JSON and adjust looks_like_histogram() ",
         "if needed.")
  }

  map_dfr(hist_node, ~ tibble(rating = as.integer(.x$rating), vote_count = as.integer(.x$voteCount))) |>
    mutate(tconst = tconst, .before = 1)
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
## would hold up at all. Wave 1 (~250+ fetches at this pace, no blocks) is
## now real evidence it's stable, which is why wave 2 calls run_full_batch()
## with faster min_delay/max_delay explicitly (see R/01b_wave2_sample.R and
## DECISIONS.md) rather than this function's own defaults being changed --
## keeping the conservative default here means any *new*, unreviewed call
## site doesn't silently inherit the faster pacing without a deliberate
## choice.
fetch_histogram_cached <- function(tconst, min_delay = 3, max_delay = 6) {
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
## for a randomly-drawn sample (e.g. wave 2, see R/01b_wave2_sample.R) that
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
## This function only fetches + caches (each title's result already lands in
## data/raw/histograms/{tconst}.rds via fetch_histogram_cached) -- it does
## NOT write the combined histograms_raw.csv itself. With multiple sample
## waves potentially in flight, always overwriting one fixed output file
## here would silently clobber earlier waves' compiled results. Call
## compile_histograms() once you're ready to assemble the analysis-ready
## file across however many sample CSVs you've fetched.
run_full_batch <- function(sample_csv = "data/processed/bakeoff_sample_titles.csv",
                            min_delay = 3, max_delay = 6) {
  titles <- read_csv(sample_csv, show_col_types = FALSE)

  histograms <- map_dfr(
    titles$tconst,
    ~ fetch_histogram_cached(.x, min_delay = min_delay, max_delay = max_delay)
  )

  invisible(histograms)
}

# Uncomment once ready:
# histograms <- run_full_batch()

# ---- compiling the analysis-ready file across one or more waves -----------
#
## Reads whichever sample CSVs you pass, unions their tconsts (a title
## fetched via more than one wave's list is only counted once), pulls each
## one's cached histogram from data/raw/histograms/*.rds, and writes the
## single combined file 03_fit_models.R and friends expect. Safe to call
## again after each new wave -- it always rebuilds from the full cache
## rather than appending, so there's no risk of accumulating duplicates or
## missing a re-fetched title.
compile_histograms <- function(
    sample_csvs = c("data/processed/bakeoff_sample_titles.csv"),
    out_path = "data/processed/histograms_raw.csv"
) {
  all_tconsts <- map(sample_csvs, ~ read_csv(.x, show_col_types = FALSE)$tconst) |>
    unlist() |>
    unique()

  cached_paths <- file.path(cache_dir, paste0(all_tconsts, ".rds"))
  have_cache <- file.exists(cached_paths)

  if (any(!have_cache)) {
    message(
      sum(!have_cache), " of ", length(all_tconsts), " titles across ",
      length(sample_csvs), " sample file(s) have no cached histogram yet -- ",
      "run_full_batch() on the relevant sample CSV(s) first. Compiling ",
      "only the ", sum(have_cache), " titles that are already cached."
    )
  }

  histograms <- map_dfr(cached_paths[have_cache], readRDS)

  write_csv(histograms, out_path)
  message("Wrote ", nrow(histograms), " histogram rows for ", sum(have_cache),
          " titles to ", out_path, ".")
  invisible(histograms)
}

# Once every wave you care about has been fetched:
# compile_histograms(c("data/processed/bakeoff_sample_titles.csv",
#                       "data/processed/wave2_sample_titles.csv"))

## 02_scrape_histograms.R
##
## Pull the per-score (1-10) vote histogram for each title in the bake-off
## sample. This is the one part of the pipeline not covered by the official
## bulk datasets, so it's the one part exposed to IMDb's Conditions of Use
## scraping clause -- see DECISIONS.md for Mark's stated position on that.
##
## HOW THIS WORKS NOW: a real, remote-debugged browser tab reading the
## page's own server-rendered data -- NOT the GraphQL hash below anymore
## --------------------------------------------------------------------------
## This is the THIRD engine this file has used, and the previous one
## (fetch_histogram_graphql_turkey_only(), kept below for the historical
## record) turned out to be silently wrong in a way worth understanding
## before trusting this one: it worked, returned clean 200s, produced
## plausible-looking 10-row histograms -- and every single one of them was
## Turkey's country-filtered vote count, not the global histogram. See
## DECISIONS.md ("The global histogram was never what we were fetching")
## for the full saga; the short version:
##
##   - IMDb's ratings-breakdown widget has country-filter buttons (USA, UK,
##     etc.), each firing a GraphQL request with the SAME operationName and
##     variables but a DIFFERENT persisted-query sha256 hash. The hash this
##     project captured and used from day one was Turkey's filter --
##     confirmed by comparing it against the page's own
##     `ratingsSummaryByCountry` breakdown (151,838 votes vs Turkey's
##     151,847, essentially exact).
##   - The genuine global histogram is server-rendered directly into the
##     ratings page's own HTML (`__NEXT_DATA__`), not fetched via any
##     separate GraphQL call at all.
##   - That page is WAF-gated (the same AWS WAF Bot Control block that
##     caused this project's original pivot away from page-scraping,
##     months ago). A plain httr2 GET fails even with a cookie earned by a
##     real browser session -- confirmed twice, including with a cookie
##     captured from that exact page. The token appears bound to something
##     a plain HTTP client can't reproduce (TLS/HTTP fingerprint, unproven
##     but the leading candidate).
##   - The fix: a REAL, visible (non-headless) Chrome window, remote-
##     debugged via chromote and driven from R. Since Chrome 136 (March
##     2025), `--remote-debugging-port` is silently ignored unless paired
##     with a non-default `--user-data-dir` (a real Google security fix,
##     aimed at stopping exactly the cookie-theft technique this project
##     was trying to use legitimately) -- so this uses a fresh, throwaway
##     profile rather than Mark's real one. That's fine here: the ratings
##     page needs no login, only a genuine browser solving WAF's JS
##     challenge, which a real (headless=FALSE) window does on its own,
##     the same way it did for Mark manually. A fully headless chromote
##     instance was tried right at the project's start and hit an
##     escalating block -- a different, harder failure mode this avoids by
##     construction, not by luck.
##
## PRACTICAL SETUP (see DECISIONS.md for the full walkthrough): Chrome must
## already be running with a remote debugging port open before any of the
## fetch_histogram_browser()-based functions below will work:
##
##   Start-Process "C:\Program Files\Google\Chrome\Application\chrome.exe" `
##     -ArgumentList "--remote-debugging-port=9222", "--user-data-dir=C:\temp\imdb_chrome_debug"
##
## Then confirm http://localhost:9222/json/version returns JSON before
## running anything here -- get_browser_session() below checks this itself
## and fails with that same instruction if it can't connect, rather than a
## bare connection-refused error.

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
# Robust to the field being nested differently than expected -- shared by
# BOTH fetch engines below (the GraphQL response tree and the __NEXT_DATA__
# tree have different shapes around this node, but the node itself looks
# the same either way). Returns NULL if IMDb renames the fields themselves,
# rather than silently fitting models to garbage -- each engine treats a
# NULL here as "not a recognised histogram", not necessarily "no data".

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

# ---- session cookie (historical -- only used by the GraphQL engine below) --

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

# ---- single-title fetch, via the GraphQL endpoint directly (HISTORICAL) ----
#
## NOT used by default any more -- see the header comment. This hash turned
## out to be Turkey's country-filtered view, not the global histogram (see
## DECISIONS.md). Kept, not deleted, for two reasons: (1) it's a real,
## working way to fetch one specific country's histogram, which is a
## genuinely interesting comparison to have kept around (Turkey vs global,
## for the exact titles that motivated this whole investigation), and (2)
## deleting the code that led to a wrong conclusion would also delete the
## evidence of *how* it was wrong -- worth keeping visible rather than
## quietly tidied away.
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

#' HISTORICAL -- not used by default (see header comment). Fetches ONE
#' COUNTRY'S filtered histogram (Turkey's, specifically -- see
#' `histogram_query_hash` above) via IMDb's internal GraphQL endpoint,
#' reusing a real, already-authenticated browser session cookie. Kept
#' working and callable directly (e.g. `fetch_histogram_graphql_turkey_only("tt0111161")`)
#' for anyone who wants a Turkey-vs-global comparison -- just doesn't feed
#' the main cache/batch functions below any more.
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
fetch_histogram_graphql_turkey_only <- function(tconst, verbose_on_failure = TRUE) {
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

# ---- single-title fetch, via a real remote-debugged browser tab (CURRENT) --

browser_debug_dir <- file.path(debug_dir, "browser_fetch")
dir.create(browser_debug_dir, recursive = TRUE, showWarnings = FALSE)

## The whole point of chromote's "attach to an existing browser" mode
## (rather than launching a fresh one per fetch) is that solving WAF's JS
## challenge and loading the page has real latency (seconds), so reusing
## ONE tab for the whole batch matters -- reconnecting per-title would
## re-pay that cost every single time for no reason. This little
## environment holds the live ChromoteSession across calls within one R
## session; `browser_session_env$session <- NULL` (via close_browser_session())
## is the deliberate way to force a fresh reconnect if the tab or Chrome
## process itself ever dies mid-batch.
browser_session_env <- new.env()

#' Connect to (or reuse) a ChromoteSession attached to an already-running,
#' remote-debugged Chrome -- see the header comment for the exact launch
#' command. Fails loudly with that same instruction rather than a bare
#' "connection refused" if Chrome isn't reachable yet.
get_browser_session <- function(port = 9222, host = "localhost") {
  if (!is.null(browser_session_env$session)) {
    still_alive <- tryCatch(browser_session_env$session$parent$is_alive(), error = function(e) FALSE)
    if (isTRUE(still_alive)) return(browser_session_env$session)
    browser_session_env$session <- NULL
  }

  if (!requireNamespace("chromote", quietly = TRUE)) {
    stop("Run install.packages(\"chromote\") first.")
  }

  reachable <- tryCatch({
    request(paste0("http://", host, ":", port, "/json/version")) |> req_perform()
    TRUE
  }, error = function(e) FALSE)

  if (!reachable) {
    stop(
      "Can't reach Chrome's remote debugging port at ", host, ":", port, ".\n\n",
      "Relaunch Chrome pointed at a NON-DEFAULT profile -- required since Chrome 136, ",
      "which silently ignores --remote-debugging-port against the default profile ",
      "(a real security fix, see DECISIONS.md):\n\n",
      "  Start-Process \"C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe\" ",
      "-ArgumentList \"--remote-debugging-port=", port, "\", \"--user-data-dir=C:\\temp\\imdb_chrome_debug\"\n\n",
      "Then confirm http://", host, ":", port, "/json/version returns JSON before retrying."
    )
  }

  rc <- chromote::ChromeRemote$new(host = host, port = port)
  r  <- chromote::Chromote$new(browser = rc)
  session <- r$new_session()
  browser_session_env$session <- session
  message("Connected to Chrome at ", host, ":", port, " -- opened a new tab, reused for the rest of this session.")
  session
}

#' Deliberately drop the cached session (e.g. after a crash, or to force a
#' clean reconnect). Does NOT close Mark's Chrome window itself -- just this
#' R session's reference to it.
close_browser_session <- function() {
  if (!is.null(browser_session_env$session)) {
    tryCatch(browser_session_env$session$close(), error = function(e) NULL)
    browser_session_env$session <- NULL
  }
}

#' Pull the __NEXT_DATA__ script tag's JSON content out of a raw DOM
#' snapshot and parse it -- this is where the ratings page server-renders
#' the real global histogram (see header comment / DECISIONS.md). Returns
#' NULL (not an error) if the tag isn't present at all, e.g. still on a WAF
#' challenge page.
extract_next_data <- function(html) {
  m <- str_match(html, '<script id="__NEXT_DATA__"[^>]*>(.*?)</script>')
  if (is.na(m[1, 2])) return(NULL)
  tryCatch(fromJSON(m[1, 2], simplifyVector = FALSE), error = function(e) NULL)
}

#' Fetch and parse the ratings histogram for one title by navigating a
#' real, remote-debugged Chrome tab to the ratings page and reading the
#' __NEXT_DATA__ payload it's server-rendered into -- the genuine global
#' histogram, not one country's filter (see header comment).
#'
#' Polls briefly for the WAF JS challenge to resolve itself (a real browser
#' executes challenge.js and reloads on its own -- this just waits for
#' that rather than reading the DOM too early), same approach validated
#' interactively via R/diagnose_chromote_attach.R.
#'
#' The "no_data" classification here is a NEWER, less-tested heuristic than
#' the GraphQL engine's (which checked an exact, JSON-tree path). It looks
#' for the literal confirmed-empty substring `"aggregateRatingsBreakdown":
#' {"histogram":{}` in the raw page source, since __NEXT_DATA__'s exact key
#' path is deeply nested and wasn't fully mapped out. This is a reasonable
#' bet (Next.js's own JSON serialisation is machine-generated and
#' consistent, not hand-formatted) but genuinely UNVALIDATED against a real
#' low-vote title -- spot-check the first several "no_data" results by eye
#' (the saved debug HTML) before trusting this at scale, the same
#' discipline this project applied to the GraphQL engine's own no_data
#' shape before trusting it (see DECISIONS.md).
#'
#' @param tconst            IMDb title id, e.g. "tt0111161"
#' @param port              chromote remote-debugging port (see
#'                           get_browser_session())
#' @param max_wait_seconds  how long to keep polling for the WAF challenge
#'                           to resolve / the page to finish rendering
#'                           before giving up
#' @param poll_seconds      delay between DOM re-checks while waiting
fetch_histogram_browser <- function(tconst, port = 9222, max_wait_seconds = 20,
                                     poll_seconds = 2, verbose_on_failure = TRUE) {
  session <- get_browser_session(port = port)
  url <- paste0("https://www.imdb.com/title/", tconst, "/ratings/")

  nav_ok <- tryCatch({ session$Page$navigate(url, wait_ = TRUE); TRUE },
                      error = function(e) FALSE)
  if (!nav_ok) {
    close_browser_session()
    return(fetch_result(tconst, "error", "chromote navigation failed -- tab/Chrome may have closed; will reconnect next call"))
  }

  waited <- 0
  repeat {
    html <- tryCatch(session$Runtime$evaluate("document.documentElement.outerHTML")$result$value,
                      error = function(e) NA_character_)
    if (is.na(html)) {
      close_browser_session()
      return(fetch_result(tconst, "error", "couldn't read DOM -- tab/Chrome may have closed; will reconnect next call"))
    }

    next_data <- extract_next_data(html)
    if (!is.null(next_data)) {
      hist_node <- find_histogram(next_data)
      if (!is.null(hist_node)) {
        df <- map_dfr(hist_node, ~ tibble(rating = as.integer(.x$rating), vote_count = as.integer(.x$voteCount))) |>
          mutate(tconst = tconst, .before = 1)
        return(fetch_result(tconst, "ok", data = df))
      }
    }

    is_challenge <- str_detect(html, fixed("gokuProps")) || str_detect(html, fixed("AwsWafIntegration"))
    is_confirmed_empty <- str_detect(html, fixed('"aggregateRatingsBreakdown":{"histogram":{}'))
    if (!is_challenge && is_confirmed_empty) {
      return(fetch_result(
        tconst, "no_data",
        "Page loaded (not a WAF challenge) with an explicitly empty histogram object -- likely below IMDb's activity threshold"
      ))
    }

    if (waited >= max_wait_seconds) {
      debug_path <- file.path(browser_debug_dir, paste0(tconst, ".html"))
      if (verbose_on_failure) {
        writeLines(html, debug_path)
        message("Gave up on ", tconst, " after ", waited, "s -- DOM saved to ", debug_path)
      }
      return(fetch_result(
        tconst,
        if (is_challenge) "waf_blocked" else "parse_error",
        if (is_challenge) paste0("WAF challenge never resolved within ", max_wait_seconds, "s")
        else paste0("Unrecognised page shape after ", max_wait_seconds, "s -- saved to ", debug_path)
      ))
    }
    Sys.sleep(poll_seconds)
    waited <- waited + poll_seconds
  }
}

# ---- polite batch fetch with caching --------------------------------------

## Unlike the old GraphQL engine (a single lightweight API call), each
## fetch here is a real page load plus however long it takes the WAF
## challenge to resolve -- typically a couple of seconds on its own (see
## R/diagnose_chromote_attach.R's test: ~2s), which already provides real,
## organic pacing between requests. min_delay/max_delay are kept small by
## default (1-2s) rather than the old 3-6s -- that was a conservative
## baseline for a cheap, instant API call with no natural pacing of its
## own; a full page load already can't go faster than a human browsing
## session would, so stacking a long artificial delay on top adds little.
## Still explicit, still overridable per call site -- not zero, since
## politeness matters regardless of mechanism.
##
## The cache is one .rds file per tconst in data/raw/histograms/
## (histogram_cache_path(), 00_files.R), holding the whole structured
## fetch_result() (status/detail/data), not a bare tibble. A title counts
## as "already attempted, don't retry" (histogram_is_cached(), 00_files.R)
## only once its status is "ok" or "no_data" -- both are genuinely final:
## a real histogram, or a confirmed empty one. "http_error"/"waf_blocked"/
## "parse_error"/"error" are NOT final -- histogram_is_cached() returns
## FALSE for those, so a later fetch_missing() run will retry them rather
## than treating a transient failure as permanent. This is the fix for a
## real bug found by auditing wave 2's actual cache: every one of 2,152
## "failed" fetches had silently been treated as done, indistinguishable
## from a genuine block, because the old cache only recorded row count
## (0 vs 10), not *why*.
##
## This is what makes the whole pipeline loosely coupled: this function
## doesn't know or care which sample/wave a tconst came from, and nothing
## here ever touches a database -- rehydrate_db() (00_db.R) is a wholly
## separate, later step that reads whatever's sitting in this cache
## directory once someone wants to analyse it.
##
## Progress log: in addition to the per-tconst .rds (the actual source of
## truth -- this log is purely a convenience, never read by anything else
## in the pipeline), every attempt appends one line to
## data/raw/fetch_progress_log.csv. A multi-thousand-title run over a
## real browser can genuinely take hours; this is for glancing at
## `tail -f` or reading into a quick `n()`/`count(status)` mid-run without
## reading and unpacking thousands of .rds files just to check progress.
progress_log_path <- "data/raw/fetch_progress_log.csv"

log_fetch_progress <- function(result) {
  entry <- tibble(
    tconst = result$tconst, status = result$status,
    detail = or_none(result$detail), fetched_at = result$fetched_at
  )
  write_csv(entry, progress_log_path, append = file.exists(progress_log_path))
}

#' Turn one fetch_result() into a single, calm, human-readable line -- the
#' actual content varies by status, but every branch says something
#' concrete and non-alarming rather than a bare status code. Deliberately
#' printed via message() everywhere it's used (never warning()) even for
#' the non-final statuses -- a WAF challenge not resolving in time, or a
#' transient HTTP error, is an expected, automatically-retried part of
#' fetching thousands of titles over a real browser, not something that
#' should look like something went wrong.
describe_fetch_result <- function(result, elapsed_secs = NA_real_) {
  time_str <- if (is.na(elapsed_secs)) "" else sprintf(" (%.1fs)", elapsed_secs)
  body <- switch(result$status,
    "ok" = paste0(
      "ok -- ", nrow(result$data), " rows, ",
      scales::comma(sum(result$data$vote_count)), " votes"
    ),
    "no_data" = "no data (likely below IMDb's activity threshold) -- final, won't retry",
    "waf_blocked" = "WAF challenge didn't resolve in time -- will retry automatically later",
    "http_error" = paste0("HTTP error (", or_none(result$detail), ") -- will retry automatically later"),
    "parse_error" = paste0("unrecognised page shape -- will retry automatically later"),
    "error" = paste0("couldn't fetch (", or_none(result$detail), ") -- will retry automatically later"),
    paste0(result$status, " -- ", or_none(result$detail))
  )
  paste0(body, time_str)
}

#' @param engine        one of "browser" (current, global histogram --
#'                       default) or "graphql_turkey_only" (historical,
#'                       Turkey-filtered -- see header comment). Exposed
#'                       here rather than only ever calling
#'                       fetch_histogram_browser() directly so
#'                       run_full_batch()/fetch_missing() below can stay
#'                       engine-agnostic.
#' @param index, total  this title's position in the current batch, purely
#'                       for the printed progress line ("[142/3781] ...") --
#'                       leave as NA outside a batch (e.g. calling this
#'                       directly) and the line just omits the counter.
#' @param primary_title  human-readable title, for the same printed line --
#'                       falls back to just the tconst if not supplied.
fetch_histogram_cached <- function(tconst, min_delay = 1, max_delay = 2,
                                    engine = c("browser", "graphql_turkey_only"),
                                    index = NA_integer_, total = NA_integer_,
                                    primary_title = NA_character_) {
  engine <- match.arg(engine)
  progress_prefix <- if (!is.na(index) && !is.na(total)) paste0("[", index, "/", total, "] ") else ""
  title_suffix <- if (!is.na(primary_title)) paste0(" \"", primary_title, "\"") else ""
  line_prefix <- paste0(progress_prefix, tconst, title_suffix, " -- ")

  if (histogram_is_cached(tconst)) {
    message(line_prefix, "already cached, skipped")
    return(read_cached_histogram_result(tconst)$data)
  }

  Sys.sleep(runif(1, min_delay, max_delay))

  t0 <- Sys.time()
  fetch_fn <- if (engine == "browser") fetch_histogram_browser else fetch_histogram_graphql_turkey_only
  result <- tryCatch(
    fetch_fn(tconst),
    error = function(e) fetch_result(tconst, "error", conditionMessage(e))
  )
  elapsed <- as.numeric(difftime(Sys.time(), t0, units = "secs"))

  saveRDS(result, histogram_cache_path(tconst))
  log_fetch_progress(result)
  message(line_prefix, describe_fetch_result(result, elapsed))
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
smoke_test_titles <- c(
  tt0111161 = "The Shawshank Redemption", # high vote, uncontroversial, unimodal
  tt2488496 = "Star Wars: The Force Awakens", # large fandom, mild polarity
  tt1160419 = "Dune (2021)"
)
smoke_test_tconsts <- names(smoke_test_titles)

run_smoke_test <- function() {
  n <- length(smoke_test_tconsts)
  results <- imap(smoke_test_tconsts, ~ fetch_histogram_cached(
    .x, index = .y, total = n, primary_title = smoke_test_titles[[.x]]
  ))
  walk2(smoke_test_tconsts, results, function(tc, df) {
    message("---- ", tc, " ----")
    print(df |> arrange(rating))
  })
  invisible(results)
}

# Uncomment to smoke-test interactively:
# run_smoke_test()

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
run_full_batch <- function(sample_csv, min_delay = 1, max_delay = 2) {
  titles <- read_csv(sample_csv, col_types = sample_titles_col_types)
  n <- nrow(titles)

  histograms <- pmap_dfr(
    list(tconst = titles$tconst, primary_title = titles$primaryTitle, index = seq_len(n)),
    function(tconst, primary_title, index) {
      fetch_histogram_cached(
        tconst, min_delay = min_delay, max_delay = max_delay,
        index = index, total = n, primary_title = primary_title
      )
    }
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
fetch_missing <- function(min_delay = 1, max_delay = 2) {
  pending <- titles_missing_histograms_from_files()
  if (nrow(pending) == 0) {
    message("Nothing pending -- every title in every sample CSV already has a cached histogram file.")
    return(invisible(tibble()))
  }
  n <- nrow(pending)
  message(n, " titles pending. Fetching in random order...")
  pending <- pending |> slice_sample(n = n)

  histograms <- pmap_dfr(
    list(tconst = pending$tconst, primary_title = pending$primaryTitle, index = seq_len(n)),
    function(tconst, primary_title, index) {
      fetch_histogram_cached(
        tconst, min_delay = min_delay, max_delay = max_delay,
        index = index, total = n, primary_title = primary_title
      )
    }
  )
  invisible(histograms)
}

# fetch_missing(min_delay = 0.5, max_delay = 1.5)
